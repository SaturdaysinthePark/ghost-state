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
    var state: ServiceState?
    var models: [ModelRecord] = []
    var library: LibrarySummary?
    var benchmarks: [BenchmarkResult] = []
    var loadingModels = false
    /// The latest problem to show the user; cleared when they dismiss it.
    var alert: String?
    /// Available memory over the last few minutes, for the sparkline.
    private(set) var memoryHistory: [Double] = []
    /// Stored history from the helper, for the chart.
    var history: [HistorySample] = []
    var historyHours: Double = 1 { didSet { Task { await refreshHistory() } } }
    /// Minutes without requests before a model is stopped; nil = off.
    var idleMinutes: Int?
    /// The model router's settings (port, context for on-demand starts, default model).
    var router = GhostSettings()

    private var client: GhostClient?
    private var loop: Task<Void, Never>?
    private var previousJobs: [String: JobStatus] = [:]
    private var lastHistoryFetch = Date.distantPast

    /// The helper sits next to the app's executable, in the bundle and in `swift run` builds alike.
    nonisolated static var helperPath: String {
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("ghoststated").path
    }
    nonisolated static var isBundled: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in await self?.run() }
        if Self.isBundled {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    /// Connects (starting the helper if needed), follows live state, and reconnects with backoff.
    private func run() async {
        var delay = 0.5
        while !Task.isCancelled {
            do {
                let c = try await GhostClient.connect(launching: Self.helperPath)
                client = c
                if models.isEmpty { await refreshModels() }
                await refreshHistory()
                if let s = try? await c.settings() { router = s; idleMinutes = s.idleUnloadMinutes }
                Task { await checkForUpdates() }
                for try await s in c.events() {
                    apply(s)
                    connection = .connected
                    delay = 0.5
                }
            } catch {
                connection = .failed(error.localizedDescription)
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 5)
        }
    }

    private func apply(_ s: ServiceState) {
        state = s
        memoryHistory.append(s.system.availableGB)
        // Keep the chart moving: refetch stored history every half minute.
        if Date().timeIntervalSince(lastHistoryFetch) > 30 { lastHistoryFetch = Date(); Task { await refreshHistory() } }
        if memoryHistory.count > 120 { memoryHistory.removeFirst(memoryHistory.count - 120) }

        // Tell the user about operations that finished while they were looking elsewhere.
        for job in s.jobs {
            let before = previousJobs[job.id]
            guard before == .running, job.status != .running else { continue }
            if job.kind == "benchmark" { Task { await refreshBenchmarks() } }
            if ["trash", "start", "install", "join", "download"].contains(job.kind) { Task { await refreshLibrary() } }
            notify(job)
        }
        previousJobs = Dictionary(uniqueKeysWithValues: s.jobs.map { ($0.id, $0.status) })
    }

    // MARK: derived

    var engines: [EngineState] { state?.engines ?? [] }
    var runningEngine: EngineState? { engines.first { $0.run != nil && $0.status != .stopped } }
    var runningJobs: [JobRecord] { state?.jobs.filter { $0.status == .running } ?? [] }
    var isBusy: Bool { !runningJobs.isEmpty }
    func engineName(_ id: String) -> String { engines.first { $0.id == id }?.name ?? id }
    func isRunning(_ model: ModelRecord) -> Bool { engines.contains { $0.run?.modelID == model.id } }
    func latestBenchmark(engineID: String, modelID: String) -> BenchmarkResult? {
        benchmarks.last { $0.engineID == engineID && $0.modelID == modelID }
    }
    var textModels: [ModelRecord] { models.filter { $0.kind == .text && !$0.engines.isEmpty } }

    // MARK: actions

    func refreshModels(force: Bool = false) async {
        guard let client else { return }
        loadingModels = true
        defer { loadingModels = false }
        do {
            models = try await client.models(refresh: force)
            library = try await client.library()
            benchmarks = try await client.benchmarks()
        } catch { report(error) }
    }

    func refreshLibrary() async {
        guard let client else { return }
        if let m = try? await client.models(refresh: true) { models = m }
        if let l = try? await client.library() { library = l }
    }

    func refreshHistory() async {
        guard let client else { return }
        if let h = try? await client.history(hours: historyHours, points: 240) { history = h }
    }

    var routerPort: Int { router.routerPort ?? ModelRouter.defaultPort }

    // MARK: updates

    /// A newer release on GitHub, when there is one.
    var update: UpdateCheck.Release?
    var lastUpdateCheck: String?

    /// Checks GitHub Releases at most once a day unless asked.
    func checkForUpdates(force: Bool = false) async {
        let key = "lastUpdateCheck"
        if !force, let last = UserDefaults.standard.object(forKey: key) as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        UserDefaults.standard.set(Date(), forKey: key)
        do {
            let r = try await UpdateCheck.latest()
            update = r?.isNewer == true ? r : nil
            lastUpdateCheck = r == nil ? "No releases published yet." : r!.isNewer ? "Version \(r!.version) is available." : "Ghost State is up to date."
        } catch {
            lastUpdateCheck = "Could not check: \(error.localizedDescription)"
        }
    }

    // MARK: Hugging Face

    func hubSearch(_ q: String) async -> [HubModel] {
        guard let client else { return [] }
        do { return try await client.hubSearch(q) } catch { report(error); return [] }
    }
    func hubChoices(_ repo: String) async -> [HubChoice] {
        guard let client else { return [] }
        do { return try await client.hubVariants(repo: repo) } catch { report(error); return [] }
    }
    func download(repo: String, variant: String) { perform { try await $0.hubDownload(repo: repo, variant: variant) } }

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
    func fit(_ model: ModelRecord, context: Int, options: LaunchOptions) -> FitEstimate? {
        guard let s = state else { return nil }
        let freed = s.engines.compactMap(\.footprintBytes).reduce(Int64(0)) { $0 + Int64($1) }
        let draft = options.draftModelID.flatMap(model(id:))
        return FitEstimate.estimate(model: model, contextTokens: context, options: options, draft: draft,
                                    memory: s.system, freedByStopping: freed)
    }

    func refreshBenchmarks() async {
        guard let client, let b = try? await client.benchmarks() else { return }
        benchmarks = b
    }

    func start(_ model: ModelRecord, on engineID: String, options: LaunchOptions = LaunchOptions()) {
        perform { try await $0.start(engineID: engineID, modelID: model.id, options: options) }
    }
    func stop(_ engineID: String) { perform { try await $0.stop(engineID: engineID) } }
    func join(_ model: ModelRecord) { perform { try await $0.join(modelID: model.id) } }
    func runningJob(kind: String, about model: ModelRecord) -> JobRecord? {
        runningJobs.first { $0.kind == kind && $0.label.hasSuffix(model.name) }
    }
    /// The engine descriptions, for questions the app can answer locally (which drafts fit, and so on).
    let adapters = EngineManager.standardAdapters()
    func adapter(_ id: String) -> (any EngineAdapter)? { adapters.first { $0.id == id } }
    func model(id: String) -> ModelRecord? { models.first { $0.id == id } }
    func install(_ engineID: String) { perform { try await $0.install(engineID: engineID) } }
    func benchmark(_ engineID: String) { perform { try await $0.benchmark(engineID: engineID) } }

    func stopAll() async {
        guard let client else { return }
        for e in engines where e.run != nil {
            if let job = try? await client.stop(engineID: e.id) { _ = try? await client.job(job.id, wait: true) }
        }
    }

    func trash(_ model: ModelRecord) {
        guard let client else { return }
        Task {
            do {
                _ = try await client.trash(modelID: model.id, confirmName: model.name)
                await refreshLibrary()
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

    func report(_ error: Error) { alert = error.localizedDescription }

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
        let content = UNMutableNotificationContent()
        content.title = job.status == .failed ? "\(job.label) failed" : job.label
        if job.status == .failed {
            content.body = job.error.map { String($0.split(separator: "\n").first ?? "") } ?? ""
        } else if let tps = job.result?["tokens_per_second"]?.numberValue {
            content.body = String(format: "%.1f tokens per second", tps)
        } else {
            content.body = String(format: "Done in %.1f s", job.elapsed())
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: job.id, content: content, trigger: nil))
    }
}
