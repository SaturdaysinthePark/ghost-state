import AppKit
import GhostCore
import Observation
import ServiceManagement
import UserNotifications

/// Everything the windows and the menu bar show, kept live from the helper's event stream.
@MainActor @Observable
final class AppModel {
    enum Connection: Equatable {
        case connecting
        case connected
        case failed(String)
    }

    var connection: Connection = .connecting
    /// Set by a ghoststate:// link; the main window follows it.
    var linkScreen: SidebarItem?
    /// Set by Help › Welcome Guide: the main window opens the first-run guide again.
    var showWelcomeGuide = false
    /// The first model on its way, while the guide or what it began is at work.
    var setup: FirstRunSetup?
    /// The engine the Engines screen should show when it opens (a link from a model to its missing engine).
    var linkEngine: String?
    func showEngine(_ id: String?) { linkEngine = id; linkScreen = .engines }
    /// The Images screen's work: kept here, so a picture being drawn goes on while another screen is open.
    let images = ImageStudio()
    let transcribe = TranscribeStudio()
    let liked = LikedModels()
    /// The ⌘K command palette is open.
    var showPalette = false
    /// A start waiting on the "Start model?" preview.
    var pendingStart: PendingStart?
    struct PendingStart: Identifiable { let id = UUID(); var model: ModelRecord; var engineID: String; var options: LaunchOptions }

    // What other apps use (see AppModel+Apps.swift).
    var appUsage: [AppUsage] = []
    var appsUpdated: Date?
    /// Other users' processes' memory (root's agents, WindowServer), from `top`, and when it was read.
    var otherUsersMemory: [Int32: UInt64] = [:]
    var otherUsersRead: Date = .distantPast
    /// Shown on Overview when memory is short while a model runs: what quitting would free.
    var pressureNotice: PressureNotice?
    @ObservationIgnored var appLastActive: [String: Date] = [:]
    @ObservationIgnored var pressureNotifiedAt: Date?
    @ObservationIgnored var appWatcher: NSObjectProtocol?
    var discoverRequest: (query: String?, repo: String?)?
    /// A model a link asked to start, waiting for the user to confirm.
    var startRequest: ModelRecord?
    var linkProblem: String?
    /// The report just copied, shown once so the person sees what it says.
    var diagnostics: Doctor?

    /// Help › Copy Diagnostics: the same report as `ghoststate doctor`, for a bug report.
    func copyDiagnostics() {
        Task {
            let report = await Doctor.run()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report.text, forType: .string)
            diagnostics = report
        }
    }

    func open(_ url: URL) {
        guard let link = GhostLink(url) else { linkProblem = "Ghost State does not understand the link \(url.absoluteString)."; return }
        switch link {
        case .screen(let s):
            if s == "settings" { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
            else { linkScreen = SidebarItem(rawValue: s) }
        case .discover(let q, let repo):
            discoverRequest = (q, repo)
            linkScreen = .discover
        case .start(let name):
            if let m = textModels.first(where: { $0.name == name || $0.id == name }) ?? textModels.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                startRequest = m
                linkScreen = .overview
            } else {
                linkProblem = "A link asked to start “\(name)”, but there is no such model on this Mac."
            }
        }
        NSApp.activate()
    }
    var state: ServiceState?
    var models: [ModelRecord] = []
    var library: LibrarySummary?
    var benchmarks: [BenchmarkResult] = []
    var loadingModels = false
    /// The latest problem to show the user; cleared when they dismiss it.
    var alert: String?
    /// Stored history from the helper, for the chart.
    var history: [HistorySample] = []
    var historyHours: Double = 1 { didSet { Task { await refreshHistory() } } }
    /// Minutes without requests before a model is stopped; nil = off.
    var idleMinutes: Int?
    /// The model router's settings (port, context for on-demand starts, default model).
    var router = GhostSettings()

    private(set) var client: GhostClient?
    private var loop: Task<Void, Never>?
    private var previousJobs: [String: JobStatus] = [:]
    /// Set once the first job list has been seen, so crashes already in history are not announced again.
    @ObservationIgnored private var jobsPrimed = false
    private var lastHistoryFetch = Date.distantPast

    /// The helper sits next to the app's executable, in the bundle and in `swift run` builds alike.
    nonisolated static var helperPath: String {
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("ghoststated").path
    }
    /// Running to render or check screens (--snapshot, --perf, --check): no permission prompts.
    nonisolated static var isTooling: Bool { CommandLine.arguments.contains { ["--snapshot", "--perf", "--check"].contains($0) } }
    nonisolated static var isBundled: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in await self?.run() }
        if Self.isBundled, !Self.isTooling {
            let center = UNUserNotificationCenter.current()
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
            let stop = UNNotificationAction(identifier: "stop", title: "Stop Model")
            let keep = UNNotificationAction(identifier: "keep", title: "Keep Running")
            center.setNotificationCategories([UNNotificationCategory(identifier: "idle", actions: [stop, keep], intentIdentifiers: [])])
            NotificationHandler.shared.onUpdate = { [weak self] in self?.checkForUpdatesFromMenu() }
            NotificationHandler.shared.onStop = { [weak self] engineID in self?.stop(engineID) }
            center.delegate = NotificationHandler.shared
        }
        watchApps()
    }

    /// Connects (starting the helper if needed), follows live state, and reconnects with backoff.
    private func run() async {
        var delay = 0.5
        while !Task.isCancelled {
            do {
                // An update replaced the helper's program: stop the old one (models keep running) so the new one starts.
                if await HelperInfo.retireOutdated(helper: Self.helperPath) { try? await Task.sleep(for: .milliseconds(300)) }
                let c = try await GhostClient.connect(launching: Self.helperPath)
                client = c
                if models.isEmpty { await refreshModels() }
                await refreshHistory()
                await refreshActivity()
                if let s = try? await c.settings() { router = s; idleMinutes = s.idleUnloadMinutes }
                Task { await checkForUpdates() }
                Task { await refreshVersions() }
                var lastRetireCheck = Date(), lastVersions = Date()
                for try await s in c.events() {
                    apply(s)
                    connection = .connected
                    delay = 0.5
                    // An outdated helper that was busy when the app connected (a download, a start) is left
                    // serving; try again every few minutes, so it does not wait for the next launch (LIFE-02).
                    if Date().timeIntervalSince(lastRetireCheck) > 300 {
                        lastRetireCheck = Date()
                        // People leave the app open for weeks: look for updates while it runs, not only as it opens.
                        Task { await checkForUpdates() }
                        if Date().timeIntervalSince(lastVersions) > 3_600 { lastVersions = Date(); Task { await refreshVersions() } }
                        if await HelperInfo.retireOutdated(helper: Self.helperPath) { break }   // reconnect to the new one
                    }
                }
            } catch {
                connection = .failed(error.localizedDescription)
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 5)
        }
    }

    /// Installed memory, which never changes; read this rather than `state` so a view does not
    /// redraw with every 2-second update.
    private(set) var totalMemoryGB: Double = 36

    /// Live memory figures, replaced with every update (every 2 s). Only the views that show them read this.
    private(set) var memory: MemoryInfo?
    /// Memory as fit estimates use it: replaced only when free memory moves by 256 MB or pressure
    /// changes, so screens that show fit verdicts are not redrawn every 2 seconds.
    private(set) var fitMemory: MemoryInfo?

    private func apply(_ s: ServiceState) {
        memory = s.system
        noteSpeeds(s.engines)
        if let f = fitMemory, f.pressure == s.system.pressure,
           abs(Int64(f.availableBytes) - Int64(s.system.availableBytes)) < 256 << 20 {
        } else {
            fitMemory = s.system
        }
        // The rest only when it changed: assigning `state` redraws every view that reads it.
        if let old = state, old.version == s.version, old.engines == s.engines, old.jobs == s.jobs, old.waiting == s.waiting {
        } else {
            state = s
        }
        if totalMemoryGB != s.system.totalGB.rounded() { totalMemoryGB = s.system.totalGB.rounded() }
        // Keep the chart moving: refetch stored history every half minute.
        if Date().timeIntervalSince(lastHistoryFetch) > 30 { lastHistoryFetch = Date(); Task { await refreshHistory() } }

        // Tell the user about operations that finished while they were looking elsewhere.
        for job in s.jobs {
            let before = previousJobs[job.id]
            // A crash is recorded already finished: announce it when it first appears.
            let newCrash = jobsPrimed && before == nil && job.kind == "crash"
            guard (before == .running && job.status != .running) || newCrash else { continue }
            if job.kind == "benchmark" { Task { await refreshBenchmarks() } }
            if job.kind == "update" || job.kind == "install" { Task { await refreshVersions(force: job.kind == "update") } }
            if ["trash", "start", "install", "join", "download"].contains(job.kind) { Task { await refreshLibrary(); await refreshDuplicates() } }
            if job.kind == "stop" || job.kind == "idle-stop", let client { Task { if let m = try? await client.measurements() { measurements = m } } }
            Task { await refreshActivity() }
            notify(job)
        }
        previousJobs = Dictionary(uniqueKeysWithValues: s.jobs.map { ($0.id, $0.status) })
        jobsPrimed = true
        checkIdle(s)
        checkPressure(s)
    }

    // MARK: idle reminders

    /// Runs already reminded about (engine id + start time), so each run is reminded once.
    private var reminded: Set<String> = []

    /// What an idle reminder would say now, if one is due: shown in the app too, not only as a notification.
    struct IdleNotice: Equatable { var engineID: String; var model: String; var minutes: Int; var gigabytes: Double; var pressure: Bool }
    var idleNotice: IdleNotice?

    /// Minutes after which an idle model earns a reminder (0: never). Sooner under memory pressure.
    static var reminderMinutes: Int { UserDefaults.standard.object(forKey: "idleReminderMinutes") as? Int ?? 30 }

    private func checkIdle(_ s: ServiceState, now: Date = Date()) {
        let minutes = Self.reminderMinutes
        var notice: IdleNotice?
        for e in s.engines {
            guard !e.isTheirs, let run = e.run, e.status == .running, let last = e.lastActive, tuning(run.modelID).keepLoaded != true else { continue }
            let pressure = s.system.pressure == .warning || s.system.pressure == .critical
            let due = Double(pressure ? min(10, minutes) : minutes) * 60
            // Only when Ghost State would not stop it itself before then.
            if let unload = idleMinutes(for: run.modelID), unload <= (pressure ? min(10, minutes) : minutes) { continue }
            let idle = now.timeIntervalSince(last)
            guard minutes > 0, idle >= due else { continue }
            let n = IdleNotice(engineID: e.id, model: run.modelName, minutes: Int(idle / 60),
                               gigabytes: Double(e.footprintBytes ?? 0) / 1_073_741_824, pressure: pressure)
            notice = n
            let key = e.id + "@" + String(run.startedAt.timeIntervalSince1970) + "@" + String(Int(last.timeIntervalSince1970))
            if !reminded.contains(key) { reminded.insert(key); remind(n) }
        }
        if idleNotice != notice { idleNotice = notice }
    }

    private func remind(_ n: IdleNotice) {
        guard Self.isBundled else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(n.model) has been idle for \(n.minutes) minutes"
        content.body = "It is holding \(Fmt.memory(Int64(n.gigabytes * 1_073_741_824))) of memory\(n.pressure ? " while your Mac is short of memory" : ""). "
            + "Stop it to free that up; the router starts it again on the next request."
        content.categoryIdentifier = "idle"
        content.userInfo = ["engine": n.engineID]
        if !AppModel.isTooling { UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "idle-" + n.engineID, content: content, trigger: nil)) }
    }

    // MARK: derived

    var engines: [EngineState] { state?.engines ?? [] }
    /// Every model in memory: language models first, then speech and embeddings beside them. Apple's
    /// takes no memory of its own, so it counts only when nothing else runs.
    var runningEngines: [EngineState] {
        let live = engines.filter { $0.run != nil && $0.status != .stopped }
        let own = live.filter { $0.id != "apple" }
        return own.isEmpty ? live : own.filter { !runsAlongside($0.id) } + own.filter { runsAlongside($0.id) }
    }
    /// The one to show where there is room for one: the language model used last.
    var runningEngine: EngineState? {
        let all = runningEngines, main = all.filter { !runsAlongside($0.id) }
        return (main.isEmpty ? all : main).max { ($0.lastActive ?? $0.run?.startedAt ?? .distantPast) < ($1.lastActive ?? $1.run?.startedAt ?? .distantPast) }
    }
    func runsAlongside(_ engineID: String) -> Bool { adapter(EngineCopy.base(engineID))?.runsAlongside == true }

    // MARK: several models at once

    var keepSeveral: Bool { router.keepSeveral != false }
    func tuning(_ modelID: String) -> ModelTuning { router.modelTuning?[modelID] ?? ModelTuning() }
    func setTuning(_ modelID: String, _ change: (inout ModelTuning) -> Void) {
        var t = tuning(modelID); change(&t)
        var s = GhostSettings(); s.modelTuning = [modelID: t]
        updateRouter(s)
    }
    /// Minutes without requests before this model is stopped; nil never.
    func idleMinutes(for modelID: String) -> Int? {
        let t = tuning(modelID)
        return t.keepLoaded == true ? nil : (t.idleMinutes ?? idleMinutes).flatMap { $0 > 0 ? $0 : nil }
    }
    /// The models that would be stopped to start this one, by the helper's own rule.
    func modelsToStop(for model: ModelRecord, on engineID: String, needs: Int64) -> [RunPlan.Running] {
        guard let s = state, !runsAlongside(engineID) else { return [] }
        let running = RunPlan.running(s.engines, tuning: router.modelTuning, alongside: runsAlongside)
        return RunPlan.stops(starting: model.id, on: engineID, copies: adapter(engineID)?.runsSeveral == true ? EngineCopy.most : 1, needs: needs,
                             available: (fitMemory ?? s.system).room(beside: running), running: running, keepSeveral: keepSeveral)
            .filter { $0.modelID != model.id }
    }
    /// What starting a model does to the ones running; nil when none is. `short` is for small cards, where a
    /// model's name would be cut to nothing; `text` names them.
    func startEffect(_ model: ModelRecord) -> (short: String, text: String, stops: Bool)? {
        let others = runningEngines.filter { $0.run?.modelID != model.id && !runsAlongside($0.id) }
        guard !others.isEmpty, let engine = preferredEngine(model) else { return nil }
        let ctx = router.routerModelContext?[model.id] ?? router.routerContextTokens ?? 32768
        guard let fit = fit(model, context: ctx, options: LaunchOptions(contextTokens: ctx)) else { return nil }
        let stops = modelsToStop(for: model, on: engine, needs: fit.totalBytes)
        if stops.isEmpty { return ("Fits", others.count == 1 ? "\(ModelNames.title(name: others[0].run?.modelName ?? "")) keeps running" : "The \(others.count) running models keep running", false) }
        return (stops.count == 1 ? "Stops 1 model" : "Stops \(stops.count) models", "Stops " + ListFormatter.localizedString(byJoining: stops.map { ModelNames.title(name: $0.modelName) }), true)
    }
    var runningJobs: [JobRecord] { state?.jobs.filter { $0.status == .running } ?? [] }
    var isBusy: Bool { !runningJobs.isEmpty }
    /// True while a model is starting or stopping: the only jobs that conflict with starting another.
    /// A download, install or benchmark running in the background does not.
    var isEngineBusy: Bool { runningJobs.contains { ["start", "stop", "idle-stop"].contains($0.kind) } }
    /// Why Start is unavailable right now, said under a disabled Start button (UIB-02).
    var engineBusyNote: String? {
        guard let job = runningJobs.first(where: { ["start", "stop", "idle-stop"].contains($0.kind) }) else { return nil }
        switch job.kind {
        case "start":
            // "Start Qwen3 on llama.cpp" / "Start Qwen3 for an API request" → "Qwen3"
            var name = job.label.hasPrefix("Start ") ? String(job.label.dropFirst(6)) : job.label
            for tail in [" for an API request", " on "] { if let r = name.range(of: tail) { name = String(name[..<r.lowerBound]) } }
            return "Waiting for \(name) to finish starting."
        default:
            return "Waiting for the running model to stop."
        }
    }
    /// True while an engine is changing: started, stopped, installed, updated or benchmarked.
    /// Downloads and joins never block these.
    var isEngineWorkBusy: Bool { runningJobs.contains { ["start", "stop", "idle-stop", "install", "update", "benchmark"].contains($0.kind) } }
    func engineName(_ id: String) -> String { let base = EngineCopy.base(id); return engines.first { $0.id == base }?.name ?? id }
    func isRunning(_ model: ModelRecord) -> Bool { engines.contains { $0.run?.modelID == model.id } }
    /// The engine a model starts on unless one is picked (the same rule the router uses).
    func preferredEngine(_ model: ModelRecord) -> String? {
        EngineChoice.preferred(for: model, saved: router.routerEngines, benchmarks: benchmarks)
    }

    func latestBenchmark(engineID: String, modelID: String) -> BenchmarkResult? {
        benchmarks.last { $0.engineID == engineID && $0.modelID == modelID }
    }
    var textModels: [ModelRecord] { models.filter { $0.kind == .text && !$0.engines.isEmpty } }

    /// Models the person starred. Kept across launches.
    var favoriteIDs: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "favoriteModels") ?? []) {
        didSet { UserDefaults.standard.set(Array(favoriteIDs).sorted(), forKey: "favoriteModels") }
    }
    func isFavorite(_ model: ModelRecord) -> Bool { favoriteIDs.contains(model.id) }
    func toggleFavorite(_ model: ModelRecord) {
        if favoriteIDs.contains(model.id) { favoriteIDs.remove(model.id) } else { favoriteIDs.insert(model.id) }
    }
    /// When each runnable text model last started successfully.
    /// Whether a model has ever been started here (kept, so the first-run steps stay done).
    var everStarted: Bool {
        if UserDefaults.standard.bool(forKey: "everStarted") { return true }
        let yes = runningEngine != nil || activity.contains { $0.kind == "start" && $0.status == .done }
        if yes { UserDefaults.standard.set(true, forKey: "everStarted") }
        return yes
    }
    /// Whether any tool other than Ghost State's own Chat and Compare has used the router.
    var everConnected: Bool {
        if UserDefaults.standard.bool(forKey: "everConnected") { return true }
        let yes = requests.contains { $0.error == nil && !$0.tool.hasPrefix("Ghost State") }
        if yes { UserDefaults.standard.set(true, forKey: "everConnected") }
        return yes
    }
    private var lastStarts: [String: Date] {
        var out: [String: Date] = [:]
        for j in activity where j.kind == "start" && j.status == .done {
            for m in textModels where j.label.hasPrefix("Start \(m.name) ") {
                out[m.id] = max(out[m.id] ?? .distantPast, j.started)
            }
        }
        return out
    }
    /// Starred models, smallest first.
    var favoriteModels: [ModelRecord] { textModels.filter(isFavorite).sorted { $0.sizeBytes < $1.sizeBytes } }
    /// Models started before that are not starred, most recent first.
    func recentModels(limit: Int = 5) -> [ModelRecord] {
        let starts = lastStarts
        return textModels.filter { !isFavorite($0) && starts[$0.id] != nil }
            .sorted { starts[$0.id]! > starts[$1.id]! }.prefix(limit).map { $0 }
    }
    /// Runnable text models in the order a quick-start list shows them: favorites, then the ones
    /// started most recently, then the rest from smallest to largest.
    var quickStartModels: [ModelRecord] {
        let first = favoriteModels + recentModels(limit: .max)
        let ids = Set(first.map(\.id))
        return first + textModels.filter { !ids.contains($0.id) }.sorted { $0.sizeBytes < $1.sizeBytes }
    }

    /// How a text model fits right now at the context it would start with.
    func fitVerdict(_ m: ModelRecord) -> FitEstimate.Verdict? {
        if isRunning(m) || m.hasNoFile { return .fits }
        let ctx = router.routerModelContext?[m.id] ?? router.routerContextTokens ?? 32768
        return fit(m, context: ctx, options: LaunchOptions(contextTokens: ctx))?.verdict
    }

    /// Text models for a picker, keyed by name: what fits first (favorites and recent first within
    /// each group), each with its fit mark and size, so nothing too big is offered without a sign (UX C2, K3).
    func modelPickerOptions(showFormat: Bool = false) -> [Dropdown<String>.Option] {
        let rank: (FitEstimate.Verdict?) -> Int = { v in
            switch v { case .fits?: return 0; case .tight?: return 1; case nil: return 2; case .tooBig?: return 3 }
        }
        let order = quickStartModels.enumerated().map { ($0.element, $0.offset) }
        let sorted = order.map { ($0.0, $0.1, fitVerdict($0.0)) }.sorted { (rank($0.2), $0.1) < (rank($1.2), $1.1) }
        return sorted.map { m, _, v in
            let symbol: String, tint: NSColor
            switch v {
            case .fits?: symbol = "checkmark.circle.fill"; tint = .systemGreen
            case .tight?: symbol = "exclamationmark.triangle.fill"; tint = .systemOrange
            case .tooBig?: symbol = "xmark.circle.fill"; tint = .systemRed
            case nil: symbol = "circle"; tint = .tertiaryLabelColor
            }
            let format = !showFormat ? "" : m.format == .gguf ? "  ·  GGUF" : m.format == .safetensors ? "  ·  MLX" : ""
            return .init(value: m.name, title: ModelNames.line(m) + (m.sizeBytes > 0 ? "  ·  \(ModelNames.size(m))" : "") + format, symbol: symbol, tint: tint)
        }
    }

    /// The model a chat starts with: the running one, else the first favorite or recent that fits,
    /// else the smallest that fits; never one that is too big when anything else fits (UX C2).
    var defaultChatModel: String {
        if let running = runningEngine?.run?.modelName { return running }
        let candidates = quickStartModels
        if let m = candidates.first(where: { fitVerdict($0) == .fits }) { return m.name }
        if let m = candidates.first(where: { fitVerdict($0) == .tight }) { return m.name }
        return candidates.first?.name ?? ""
    }

    // MARK: actions

    /// Memory models really used when they ran (fit estimates prefer these).
    var measurements: [MemoryMeasurement] = []
    /// Identical model files kept in more than one place.
    var duplicates: [DuplicateGroup] = []

    func refreshDuplicates() async {
        guard let client, let d = try? await client.duplicates() else { return }
        duplicates = d
    }

    func refreshModels(force: Bool = false) async {
        guard let client else { return }
        loadingModels = true
        defer { loadingModels = false }
        if let m = try? await client.measurements() { measurements = m }
        do {
            models = try await client.models(refresh: force)
            library = try await client.library()
            benchmarks = try await client.benchmarks()
        } catch { report(error) }
        syncOpenCode()
    }

    // MARK: apps that use Ghost State

    /// After "Add to OpenCode", keep OpenCode's list of Ghost State models current as models come and go.
    func syncOpenCode() {
        guard UserDefaults.standard.bool(forKey: "openCodeSync") else { return }
        let names = textModels.map(\.name).sorted()
        let oc = OpenCodeConfig()
        guard !names.isEmpty, case .added(let listed) = oc.status(), listed != names else { return }
        try? oc.add(models: names, port: routerPort, contextTokens: router.routerContextTokens ?? 32768)
    }

    func addToOpenCode() {
        do {
            try OpenCodeConfig().add(models: textModels.map(\.name), port: routerPort, contextTokens: router.routerContextTokens ?? 32768)
            UserDefaults.standard.set(true, forKey: "openCodeSync")
        } catch { report(error) }
    }

    func removeFromOpenCode() {
        do { try OpenCodeConfig().remove(); UserDefaults.standard.set(false, forKey: "openCodeSync") } catch { report(error) }
    }

    func refreshLibrary() async {
        guard let client else { return }
        if let m = try? await client.models(refresh: true) { models = m }
        if let l = try? await client.library() { library = l }
        syncOpenCode()   // a finished download, or a model moved to the Trash
    }

    // MARK: activity

    /// Stored activity (30 days) and routed requests, for the Activity screen.
    var activity: [JobRecord] = []
    var requests: [RequestRecord] = []
    var requestHours: Double = 24

    func refreshActivity() async {
        guard let client else { return }
        if let a = try? await client.activity(days: 30) { activity = a }
        // The first time, 30 days; after that only what is new (this runs after every job and while
        // Connect is open, so it must stay cheap however long the history grows).
        if let newest = requests.first?.time {
            if let r = try? await client.requests(after: newest), !r.isEmpty {
                let cutoff = Date().addingTimeInterval(-max(requestHours, 24 * 30) * 3600)
                let known = Set(requests.prefix(50))
                requests = (r.filter { !known.contains($0) } + requests).filter { $0.time >= cutoff }
            }
        } else if let r = try? await client.requests(hours: max(requestHours, 24 * 30)) {
            requests = r
        }
    }

    func usage(since: Date, until: Date, buckets: Int, models: Set<String>?, tools: Set<String>?) async -> UsageReport? {
        guard let client else { return nil }
        return try? await client.usage(hours: 24, buckets: buckets, models: models, tools: tools, since: since, until: until)
    }

    /// How fast each model has been and when it was last used, by model id.
    func modelUses(_ models: [ModelRecord]) -> [String: ModelUse] {
        ModelUse.of(models, benchmarks: benchmarks, requests: requests, jobs: activity)
    }

    func refreshHistory() async {
        guard let client else { return }
        if let h = try? await client.history(hours: historyHours, points: 240) { history = h }
    }

    /// Memory samples for the last `minutes`, about one for every column the Memory card draws.
    func memoryHistory(minutes: Double) async -> [HistorySample] {
        guard let client else { return [] }
        return (try? await client.history(hours: minutes / 60 * 1.02, points: 300)) ?? []
    }

    /// Each running engine's speed at the last updates (every 2 s, two minutes' worth), for the line on its card.
    private(set) var speedTrail: [String: [Double]] = [:]
    private func noteSpeeds(_ engines: [EngineState]) {
        var trail: [String: [Double]] = [:]
        for e in engines where e.run != nil && e.reportsActivity == true { trail[e.id] = ((speedTrail[e.id] ?? []) + [e.liveTokensPerSecond ?? 0]).suffix(60) }
        if trail != speedTrail { speedTrail = trail }
    }

    var routerPort: Int { router.routerPort ?? ModelRouter.defaultPort }

    // MARK: updates

    /// A newer release on GitHub, when there is one.
    var update: UpdateCheck.Release?
    /// Settings › Updates: check GitHub (Ghost State) and each engine's source (engines) without being
    /// asked. Off, nothing is checked until Check Now or an engine's refresh button.
    /// Set while an update is being downloaded and checked.
    var installingUpdate = false
    /// The page Settings is on, so buttons elsewhere can open it where they mean.
    var settingsPane = SettingsPane.general
    /// Set while Check for Updates… waits for GitHub.
    var checkingForUpdates = false

    /// Downloads and checks the update, swaps it in and reopens Ghost State. Models keep running.
    func installUpdate(_ release: UpdateCheck.Release) {
        guard !installingUpdate, let link = release.downloadURL.flatMap(URL.init(string:)), let updater = SelfUpdate.updater(for: Bundle.main.bundleURL) else { return }
        installingUpdate = true
        Task {
            defer { installingUpdate = false }
            do {
                let new = try await updater.prepare(from: link)
                try updater.install(new)
                try updater.reopenAfterExit()
                NSApp.terminate(nil)
            } catch { alert = error.localizedDescription }
        }
    }

    var autoCheckUpdates: Bool { UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true }
    /// Previews are for whoever chose them, or first installed one: a tester stays one after a main release.
    static let previewKey = "previewUpdates"
    var previewUpdates: Bool {
        let store = UserDefaults.standard
        if let chosen = store.object(forKey: Self.previewKey) as? Bool { return chosen }
        guard UpdateCheck.isPreview(ghostStateVersion) else { return false }
        store.set(true, forKey: Self.previewKey)
        return true
    }
    var lastUpdateCheck: String?

    /// Checks GitHub Releases at most once a day unless asked; called every few minutes while the app is open.
    /// Returns the latest published release, or why GitHub couldn't be asked.
    @discardableResult
    func checkForUpdates(force: Bool = false) async -> Result<UpdateCheck.Release?, any Error> {
        let key = "updateMemory", store = UserDefaults.standard
        var memory = store.data(forKey: key).flatMap { try? JSONDecoder().decode(UpdateCheck.Memory.self, from: $0) } ?? UpdateCheck.Memory()
        func keep() { if let data = try? JSONEncoder().encode(memory) { store.set(data, forKey: key) } }
        let previews = previewUpdates
        let known = memory.offer(previews: previews)
        if update != known { update = known }
        // Found while Ghost State was in front: said once it isn't.
        func tell() { if let r = memory.news(previews: previews), force || notifyUpdate(r) { memory.told = r.version; keep() } }
        if !force { tell() }
        guard force || (autoCheckUpdates && memory.isDue()) else { return .success(memory.release) }
        memory.asked = Date()
        keep()
        do {
            let r = try await UpdateCheck.latest(previews: previews)
            memory.answered = Date()
            memory.release = r
            keep()
            update = memory.offer(previews: previews)
            tell()
            lastUpdateCheck = r == nil ? "No releases published yet." : r!.isNewer ? "Version \(r!.version) is available." : "Ghost State is up to date."
            return .success(r)
        } catch {
            lastUpdateCheck = "Could not check: \(error.localizedDescription)"
            return .failure(error)
        }
    }

    // MARK: Hugging Face

    func hubSearch(_ q: String, sort: HubSort = .downloads, limit: Int = 30, anyFormat: Bool = false, mlx: Bool = false, muse: Bool = false, mflux: Bool = false, task: String? = nil) async -> [HubModel] {
        guard let client else { return [] }
        do { return try await client.hubSearch(q, sort: sort, limit: limit, anyFormat: anyFormat, mlx: mlx, muse: muse, mflux: mflux, task: task) } catch { report(error); return [] }
    }
    /// A repository's files with their sizes (quietly empty when Hugging Face can't be reached).
    func hubFiles(_ repo: String) async -> [HubFile] {
        guard let client else { return [] }
        return (try? await client.hubFiles(repo: repo)) ?? []
    }

    /// One repository's facts, for a pasted link; nil (and an alert) when Hugging Face has no such model.
    func hubModel(_ repo: String) async -> HubModel? {
        guard let client else { return nil }
        do { return try await client.hubModel(repo: repo) } catch { report(error); return nil }
    }
    /// Copies of a repository that Ghost State can run (quietly none when Hugging Face can't be reached).
    func hubCopies(_ repo: String) async -> [HubModel] {
        guard let client else { return [] }
        return (try? await client.hubCopies(repo: repo)) ?? []
    }
    func hubReadme(_ repo: String) async -> String {
        guard let client else { return "" }
        return (try? await client.hubReadme(repo: repo)) ?? ""
    }
    func cancel(_ job: JobRecord) {
        guard let client else { return }
        Task { do { try await client.cancel(jobID: job.id) } catch { report(error) } }
    }
    func setPaused(_ job: JobRecord, _ paused: Bool) {
        guard let client else { return }
        Task { do { paused ? try await client.pauseDownload(job.id) : try await client.resumeDownload(job.id) } catch { report(error) } }
    }
    func moveDownload(_ job: JobRecord, to position: Int) {
        guard let client else { return }
        Task { do { try await client.moveDownload(job.id, to: position) } catch { report(error) } }
    }
    /// Downloads in queue order: the one downloading now first.
    var downloadQueue: [JobRecord] {
        runningJobs.filter { $0.kind == "download" }.sorted { ($0.position ?? .max, $0.started) < ($1.position ?? .max, $1.started) }
    }
    /// A repository's download choices. `check: false` is the quick list; the full one also reads each
    /// file's header to learn whether it will run, and quietly gives up (no alert) when that is slow or fails.
    func hubChoices(_ repo: String, check: Bool = false) async -> [HubChoice] {
        guard let client else { return [] }
        do {
            let choices = try await client.hubVariants(repo: repo, check: check)
            if !choices.isEmpty {
                if let s = HubSize(choices), knownSizes[repo] != s { knownSizes[repo] = s }
                let fits = choices.contains { $0.fit.verdict != .tooBig && $0.unsupported == nil }
                if knownFits[repo] != fits { knownFits[repo] = fits }
                let now = choices.contains { $0.fit.verdict == .fits && $0.unsupported == nil }
                if knownFitsNow[repo] != now { knownFitsNow[repo] = now }
                if check {
                    if let s = HubSize(choices) { knownEngines[repo] = KnownEngines(only: s.only, ordinary: s.ordinary) }
                }
            }
            return choices
        } catch { if !check { report(error) }; return [] }
    }

    /// What repositories' downloads take, from their real file sizes.
    private(set) var knownSizes: [String: HubSize] = [:]
    /// A model's download: the real size once looked up, else the best guess (HubFacts.typicalBytes).
    func downloadBytes(_ m: HubModel) -> Int64? { knownSizes[m.id]?.bytes ?? m.facts.typicalBytes }
    /// Looks up the real sizes of the models Discover lists, a screenful at a time from the top.
    func readSizes(of models: [HubModel]) async {
        guard let client else { return }
        // An original's own size says little about the copies a Mac would run, so those keep the estimate.
        let wanted = models.filter { !$0.isOriginal && knownSizes[$0.id] == nil }.map(\.id)
        for start in stride(from: 0, to: wanted.count, by: 40) {
            guard !Task.isCancelled, let found = try? await client.hubSizes(repos: Array(wanted[start..<min(start + 40, wanted.count)])) else { return }
            // One opened in the meantime has the fuller answer already.
            for (repo, s) in found where knownSizes[repo] == nil { knownSizes[repo] = s; knownFits[repo] = s.fits; knownFitsNow[repo] = s.fitsNow; if !s.runs || !s.only.isEmpty { knownEngines[repo] = KnownEngines(only: s.only, ordinary: s.ordinary) } }
        }
        // Copies of Loyal 6GB come in two kinds that need different engines; only their headers tell which.
        for m in models where LoyalAdapter.isLoyal(m) && m.hubFormat == .gguf && !headerRead.contains(m.id) {
            guard !Task.isCancelled else { return }
            headerRead.insert(m.id)
            _ = await hubChoices(m.id, check: true)
        }
    }

    /// Whether any download of a repository fits this Mac, once its real downloads have been looked up.
    /// Discover's list guesses from the parameter count in the name; this replaces the guess (DISC-02).
    private(set) var knownFits: [String: Bool] = [:]
    /// What a repository's files turned out to need, in place of the list's guess: engines that alone read some
    /// of them, and whether any are ordinary files. Neither: nothing here runs it.
    private struct KnownEngines: Equatable { var only: [String]; var ordinary: Bool }
    private var knownEngines: [String: KnownEngines] = [:]
    private var headerRead: Set<String> = []
    func runs(_ a: any EngineAdapter, _ m: HubModel) -> Bool {
        guard let known = knownEngines[m.id] else { return a.runsHubRepo(m) }
        return known.only.contains(a.id) || known.ordinary && a.runsHubRepo(LoyalAdapter.isLoyal(m) ? LoyalAdapter.asOrdinary(m) : m)
    }
    /// Whether any of its downloads fits in what is free right now (green), once known.
    private(set) var knownFitsNow: [String: Bool] = [:]
    /// Green (true) or amber (false) for a model the Mac can hold: the same answer its card gives.
    func fitsNow(_ m: HubModel) -> Bool {
        if let known = knownFitsNow[m.id] { return known }
        guard let b = m.facts.typicalBytes, let free = state?.system.availableBytes else { return false }
        return FitEstimate.fitsNow(fileBytes: b, availableBytes: Int64(free))
    }
    /// Fits, too big, or unknown (nil): the real answer when known, else the guess from the name.
    func likelyFits(_ m: HubModel, memoryBytes: UInt64) -> Bool? {
        knownFits[m.id] ?? m.facts.likelyFits(state?.system ?? MemoryInfo(totalBytes: memoryBytes, availableBytes: 0))
    }
    /// Named files of a repository (an app recipe's checkpoint), through the download queue.
    func downloadFiles(repo: String, files: [String]) {
        perform { try await $0.hubDownload(repo: repo, files: files) }
    }

    /// Why the last download of this variant failed, if it failed in the past day and has not been
    /// downloaded or retried since: shown on its Discover card, which otherwise falls back to a plain
    /// Download button with no word of what happened (UIB-03).
    func lastFailedDownload(_ variant: String) -> String? {
        let label = "Download \(variant)"
        let live = state?.jobs ?? []
        let ids = Set(live.map(\.id))
        let all = (live + activity.filter { !ids.contains($0.id) }).filter { $0.kind == "download" && $0.label == label }
        guard let last = all.max(by: { $0.started < $1.started }), last.status == .failed,
              let error = last.error, error != "Cancelled",
              Date().timeIntervalSince(last.finished ?? last.started) < 24 * 3600 else { return nil }
        return error.split(separator: "\n").first.map(String.init)
    }

    func download(repo: String, variant: String, startWhenDone: Bool = false) {
        perform { try await $0.hubDownload(repo: repo, variant: variant, startWhenDone: startWhenDone) }
    }

    /// Changes any router setting (port, sharing, per-tool and per-model choices); reports failures.
    func updateRouter(_ s: GhostSettings) {
        guard let client else { return }
        Task {
            do { router = try await client.update(s) } catch { report(error) }
        }
    }

    func updateRouter(context: Int? = nil, defaultModelID: String? = nil) {
        guard let client else { return }
        Task {
            do { router = try await client.update(GhostSettings(routerContextTokens: context, routerDefaultModelID: defaultModelID)) }
            catch { report(error) }
        }
    }

    func setIdle(_ minutes: Int?) {
        guard let client else { return }
        Task {
            do { idleMinutes = try await client.update(GhostSettings(idleUnloadMinutes: minutes ?? 0)).idleUnloadMinutes }
            catch { report(error) }
        }
    }

    /// Whether `model` fits right now with these options, counting what stopping the running model frees.
    /// `engineID`: the engine it would start on (by default, the one Ghost State would choose).
    func fit(_ model: ModelRecord, context: Int, options: LaunchOptions, engineID: String? = nil) -> FitEstimate? {
        guard let s = state, !model.hasNoFile else { return nil }   // Apple's model, or one on a server: nothing to load
        let freed = s.engines.compactMap(\.footprintBytes).reduce(Int64(0)) { $0 + Int64($1) }
        let draft = options.draftModelID.flatMap(model(id:))
        // Audio models keep no conversation in memory: no context to count.
        let context = model.kind == .speech || model.kind == .voice ? 0 : context
        let engine = engineID ?? preferredEngine(model)
        return FitEstimate.estimate(model: model, contextTokens: context, options: options, draft: draft,
                                    memory: fitMemory ?? s.system, freedByStopping: freed, measured: measurements,
                                    engineID: engine, streamsWeights: engine == "splash")
    }

    func refreshBenchmarks() async {
        guard let client, let b = try? await client.benchmarks() else { return }
        benchmarks = b
    }

    /// Starts from a button: shows what starting will do first (memory, speed, load time), unless the
    /// person chose to skip that for models that fit easily. Returns true when the preview is shown.
    @discardableResult
    func requestStart(_ model: ModelRecord, on engineID: String, options: LaunchOptions = LaunchOptions()) -> Bool {
        // Someone else's server loads nothing here: connect to it, or say why it can't be reached.
        if model.isServed { start(model, on: engineID); return false }
        var opts = options
        if opts.contextTokens == nil { opts.contextTokens = router.routerModelContext?[model.id] ?? router.routerContextTokens ?? 32768 }
        let skip = UserDefaults.standard.bool(forKey: "skipStartPreview")
        if skip, fit(model, context: opts.contextTokens ?? 32768, options: opts)?.verdict == .fits {
            start(model, on: engineID, options: opts)
            return false
        }
        pendingStart = PendingStart(model: model, engineID: engineID, options: opts)
        return true
    }

    /// What starting `model` would do now.
    func impact(_ model: ModelRecord, engineID: String, options: LaunchOptions) -> StartImpact? {
        guard var fit = fit(model, context: options.contextTokens ?? 32768, options: options, engineID: engineID) else { return nil }
        let stops = modelsToStop(for: model, on: engineID, needs: fit.totalBytes)
        let other: (name: String, bytes: Int64)? = stops.isEmpty ? nil
            : (ListFormatter.localizedString(byJoining: stops.map { ModelNames.title(name: $0.modelName) }), stops.reduce(0) { $0 + $1.bytes })
        // Room is what is free now plus what those free, not everything that runs.
        if let s = state {
            let same = s.engines.filter { $0.run?.modelID == model.id }.compactMap(\.footprintBytes).reduce(Int64(0)) { $0 + Int64($1) }
            fit.budgetBytes = min(Int64((fitMemory ?? s.system).availableBytes) + (other?.bytes ?? 0) + same, Int64(s.system.totalBytes))
        }
        let speed = SpeedEstimate.estimate(model: model, engineID: engineID, models: models, benchmarks: benchmarks, requests: requests)
        // The last time this model started, how long it took.
        let last = activity.filter { $0.kind == "start" && $0.status == .done && $0.label.hasPrefix("Start \(model.name) ") }
            .max { $0.started < $1.started }.map { $0.elapsed() }
        return StartImpact.make(fit: fit, model: model, stopping: other, speed: speed, lastStart: last)
    }

    /// An engine's memory right now, read from the helper (not the last pushed state).
    func engineMemory(_ engineID: String) async -> UInt64? {
        guard let client, let state = try? await client.state() else { return nil }
        return state.engines.first { $0.id == engineID }?.footprintBytes
    }

    /// Starts a model and waits until it runs or fails, for Compare: returns how long loading took.
    /// Throws the start's own error when it fails.
    func startAndWait(_ model: ModelRecord, on engineID: String, options: LaunchOptions) async throws -> Double {
        guard let client else { throw EngineError.requestFailed("The helper is not connected.") }
        let t0 = Date()
        var job = try await client.start(engineID: engineID, modelID: model.id, options: options)
        while job.status == .running {
            try Task.checkCancellation()
            job = try await client.job(job.id, wait: true)
        }
        if job.status == .failed { throw EngineError.requestFailed(job.error ?? "Could not start \(model.name).") }
        return Date().timeIntervalSince(t0)
    }

    func start(_ model: ModelRecord, on engineID: String, options: LaunchOptions = LaunchOptions()) {
        perform { try await $0.start(engineID: engineID, modelID: model.id, options: options) }
    }
    func stopAndWait(_ engineID: String) async {
        guard let client else { return }
        do {
            var job = try await client.stop(engineID: engineID)
            while job.status == .running { job = try await client.job(job.id, wait: true) }
        } catch { report(error) }
    }
    func stop(_ engineID: String) { perform { try await $0.stop(engineID: engineID) } }
    func join(_ model: ModelRecord) { perform { try await $0.join(modelID: model.id) } }
    func runningJob(kind: String, about model: ModelRecord) -> JobRecord? {
        runningJobs.first { $0.kind == kind && $0.label.hasSuffix(model.name) }
    }
    /// The engine descriptions, for questions the app can answer locally (which drafts fit, and so on).
    private let ownAdapters = EngineManager.standardAdapters()
    var adapters: [any EngineAdapter] { ownAdapters + engines.compactMap(\.custom).map { CustomAdapter($0) } }
    func adapter(_ id: String) -> (any EngineAdapter)? { adapters.first { $0.id == id } }
    func model(id: String) -> ModelRecord? { models.first { $0.id == id } }
    func install(_ engineID: String) { perform { try await $0.install(engineID: engineID) } }

    // MARK: engine versions

    /// Each engine's installed and latest version (checked at most every 6 hours unless asked).
    var versions: [EngineVersion] = []
    var checkingVersions = false
    func refreshVersions(force: Bool = false) async {
        guard let client, force || autoCheckUpdates else { return }
        checkingVersions = true
        defer { checkingVersions = false }
        if let v = try? await client.engineVersions(refresh: force) { versions = v }
    }
    func version(_ engineID: String) -> EngineVersion? { versions.first { $0.engineID == engineID } }
    var updatesAvailable: Int {
        versions.filter { v in v.updateAvailable && engines.first(where: { $0.id == v.engineID })?.installed == true }.count
    }
    /// The command an update runs, to show before running it.
    func engineUpdateCommand(_ engineID: String) -> String {
        guard let a = adapter(engineID) else { return "" }
        return EngineUpdates.command(for: a)?.joined(separator: " ") ?? ""
    }
    // MARK: engines of the person's own

    /// The Add Engine form, while it is open (no id yet for a new one).
    var engineDraft: CustomEngine?
    /// The last try of one, step by step.
    private(set) var engineTest: EngineTest?

    func testEngine(_ e: CustomEngine, modelID: String) {
        guard let client else { alert = "Not connected to the Ghost State helper yet."; return }
        Task {
            do {
                engineTest = try await client.testEngine(e, modelID: modelID)
                while engineTest?.finished == false {
                    try await Task.sleep(for: .milliseconds(250))
                    engineTest = try await client.engineTest()
                }
            } catch { engineTest = nil; report(error) }
        }
    }
    func findEngine(_ link: String) async throws -> EngineLink {
        guard let client else { throw EngineError.requestFailed("Not connected to the Ghost State helper yet.") }
        return try await client.findEngine(link)
    }
    func fetchEngine(_ link: String, file: String) async throws -> CustomEngine {
        guard let client else { throw EngineError.requestFailed("Not connected to the Ghost State helper yet.") }
        return try await client.fetchEngine(link, file: file)
    }
    func stopEngineTest() {
        guard let client, engineTest?.finished == false else { return }
        Task { try? await client.stopEngineTest() }
    }
    /// Its id once saved; nil when it couldn't be.
    func saveEngine(_ e: CustomEngine) async -> String? {
        guard let client else { alert = "Not connected to the Ghost State helper yet."; return nil }
        do {
            let id = try await client.saveEngine(e).id
            state = try await client.state()
            await refreshModels()
            return id
        } catch { report(error); return nil }
    }
    func removeEngine(_ id: String) {
        guard let client else { return }
        Task {
            do { try await client.removeEngine(id); state = try await client.state(); await refreshModels() } catch { report(error) }
        }
    }

    func updateEngine(_ engineID: String) {
        perform { try await $0.updateEngine(engineID) }
    }
    /// "Update all" is working through its list.
    private(set) var updatingEngines = false
    /// Updates engines one after another (the helper takes one install at a time). One that has started a model by its
    /// turn is left alone, and one that fails does not stop the rest; both are named at the end.
    func updateEngines(_ ids: [String]) {
        guard let client, !updatingEngines else { return }
        updatingEngines = true
        Task {
            defer { updatingEngines = false }
            var problems: [String] = []
            for id in ids {
                guard engines.first(where: { $0.id == id })?.run == nil else { problems.append("\(engineName(id)) was not updated: it is running a model."); continue }
                do {
                    var job = try await client.updateEngine(id)
                    while job.status == .running { job = try await client.job(job.id, wait: true) }
                    if job.status == .failed { problems.append("\(engineName(id)): \(job.error ?? "the update failed").") }
                } catch { problems.append("\(engineName(id)): \(error.localizedDescription)") }
            }
            if !problems.isEmpty { alert = problems.joined(separator: "\n\n") }
        }
    }
    func benchmark(_ engineID: String) { perform { try await $0.benchmark(engineID: engineID) } }

    func stopAll() async {
        guard let client else { return }
        for e in engines where e.run != nil && !e.isTheirs {
            if let job = try? await client.stop(engineID: e.id) { _ = try? await client.job(job.id, wait: true) }
        }
    }

    /// Language models nobody has started or asked for in the 30 days Ghost State remembers, and that
    /// have been on disk longer than that (so a model downloaded last week is not offered). Biggest first.
    var unusedModels: [ModelRecord] {
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        let asked = Set(requests.filter { $0.time > cutoff }.map(\.model))
        let started = activity.filter { $0.started > cutoff && ["start", "benchmark"].contains($0.kind) }.map(\.label)
        return textModels.filter { m in
            guard !isRunning(m), !asked.contains(m.name), !started.contains(where: { $0.contains(m.name) }) else { return false }
            let added = (try? FileManager.default.attributesOfItem(atPath: m.path)[.creationDate] as? Date) ?? Date()
            return added < cutoff
        }
        .sorted { $0.sizeBytes > $1.sizeBytes }
    }

    func trash(_ model: ModelRecord) {
        guard let client else { return }
        Task {
            do {
                _ = try await client.trash(modelID: model.id, confirmName: model.name)
                await refreshLibrary()
                await refreshDuplicates()
            } catch { report(error) }
        }
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func logs(_ engineID: String, lines: Int = 400) async -> String {
        guard let client else { return "" }
        return (try? await client.logs(engineID: engineID, lines: lines)) ?? ""
    }

    private func perform(_ action: @escaping @Sendable (GhostClient) async throws -> JobRecord) {
        guard let client else { alert = "Not connected to the Ghost State helper yet."; return }
        Task {
            do { _ = try await action(client) } catch { report(error) }
        }
    }

    /// Shows a failure. A request that was cancelled (the person moved on, or a newer search replaced
    /// it) is not a failure, so it says nothing.
    func report(_ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled
            || (error as? HubError) == .cancelled || (error as NSError).code == NSURLErrorCancelled { return }
        alert = error.localizedDescription
    }

    // MARK: folders and login

    var config: GhostConfig { GhostConfig.load(from: GhostPaths.defaultStateDirectory) }

    func addFolder(_ url: URL) {
        var c = config
        let path = url.standardizedFileURL.path
        guard !c.modelDirectories.contains(path) else { return }
        c.modelDirectories.append(path)
        save(c)
    }

    func removeFolder(_ path: String) {
        var c = config
        c.modelDirectories.removeAll { $0 == path }
        save(c)
    }

    private func save(_ c: GhostConfig) {
        do {
            try c.save(to: GhostPaths.defaultStateDirectory)
            Task { await refreshModels(force: true) }
        } catch { report(error) }
    }

    var opensAtLogin: Bool {
        get { Self.isBundled && SMAppService.mainApp.status == .enabled }
        set {
            guard Self.isBundled else { alert = "Open at login works from the installed app, not a development build."; return }
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch { report(error) }
        }
    }

    // MARK: notifications

    private func notify(_ job: JobRecord) {
        guard Self.isBundled, !NSApp.isActive else { return }
        let defaults = UserDefaults.standard
        if job.kind == "download", defaults.object(forKey: "notifyDownloads") as? Bool == false { return }
        if job.kind != "download", job.status != .failed, defaults.object(forKey: "notifyFinished") as? Bool == false { return }
        let content = UNMutableNotificationContent()
        content.title = job.status == .failed && job.kind != "crash" ? "\(job.label) failed" : job.label
        if job.status == .failed {
            content.body = job.error.map { String($0.split(separator: "\n").first ?? "") } ?? ""
        } else if let tps = job.result?["tokens_per_second"]?.numberValue {
            content.body = String(format: "%.1f tokens per second", tps)
        } else {
            content.body = String(format: "Done in %.1f s", job.elapsed())
        }
        if !AppModel.isTooling { UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: job.id, content: content, trigger: nil)) }
    }
}

/// Handles clicks on Ghost State's notifications, and their buttons.
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationHandler()
    static let updateID = "update"
    @MainActor var onStop: ((String) -> Void)?
    @MainActor var onUpdate: (() -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let engine = response.notification.request.content.userInfo["engine"] as? String
        let action = response.actionIdentifier, id = response.notification.request.identifier
        done()
        if id == Self.updateID, action == UNNotificationDefaultActionIdentifier {
            Task { @MainActor in self.onUpdate?() }
            return
        }
        guard action == "stop", let engine else { return }
        Task { @MainActor in self.onStop?(engine) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}
