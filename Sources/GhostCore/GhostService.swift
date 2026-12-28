import Foundation
import Security

public let ghostStateVersion = "0.3.5-beta.1"

/// User settings, stored as config.json in the state directory.
public struct GhostConfig: Codable, Sendable, Hashable {
    public var modelDirectories: [String]
    public var port: Int
    public var overrides: [String: ModelOverride]
    /// Stop a model after this many minutes without requests. Nil: never.
    public var idleUnloadMinutes: Int?
    /// The model router (one OpenAI- and Anthropic-compatible address for every model).
    public var routerPort: Int?
    /// Context size used when the router starts a model on demand.
    public var routerContextTokens: Int?
    /// Model id used for requests that name no known model (such as a tool's own default name).
    public var routerDefaultModelID: String?
    /// Short names clients may use, mapped to model ids ("coder" → a model id).
    public var routerAliases: [String: String]?
    /// Engine to use per model id when the router starts it (otherwise the first compatible one).
    public var routerEngines: [String: String]?
    /// Context per model id when the router starts it (otherwise `routerContextTokens`).
    public var routerModelContext: [String: Int]?
    /// The model a tool gets when it asks for one Ghost State does not have (tool name → model id).
    public var routerToolModels: [String: String]?
    /// Let other devices on the network use the router. Off by default; they must send the key.
    public var routerShareOnNetwork: Bool?
    /// The key other devices send (Authorization: Bearer … or x-api-key). Made when sharing is first turned on.
    public var routerNetworkKey: String?
    /// What the person chose for a model, by model id.
    public var modelTuning: [String: ModelTuning]?
    /// False: starting a model stops the others. Nil or true: they stay when all fit in memory.
    public var keepSeveral: Bool?
    /// Engines the person added.
    public var customEngines: [CustomEngine]?

    public init(modelDirectories: [String] = [], port: Int = 47820, overrides: [String: ModelOverride] = [:],
                idleUnloadMinutes: Int? = nil) {
        self.modelDirectories = modelDirectories; self.port = port; self.overrides = overrides
        self.idleUnloadMinutes = idleUnloadMinutes
    }

    enum CodingKeys: String, CodingKey {
        case modelDirectories, port, overrides, idleUnloadMinutes, routerPort, routerContextTokens
        case routerDefaultModelID = "routerDefaultModelId"   // what the snake_case key comes back as
        case routerAliases, routerEngines, routerModelContext, routerToolModels, routerShareOnNetwork, routerNetworkKey, modelTuning, keepSeveral, customEngines
    }

    /// Field by field: one that is missing or damaged takes its default, and the rest are kept.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
        self.init(modelDirectories: read(.modelDirectories) ?? [], port: read(.port) ?? 47820, overrides: read(.overrides) ?? [:],
                  idleUnloadMinutes: read(.idleUnloadMinutes))
        routerPort = read(.routerPort); routerContextTokens = read(.routerContextTokens)
        routerDefaultModelID = read(.routerDefaultModelID); routerAliases = read(.routerAliases)
        routerEngines = read(.routerEngines); routerModelContext = read(.routerModelContext)
        routerToolModels = read(.routerToolModels); routerShareOnNetwork = read(.routerShareOnNetwork)
        routerNetworkKey = read(.routerNetworkKey); modelTuning = read(.modelTuning); keepSeveral = read(.keepSeveral)
        customEngines = read(.customEngines)
    }

    public static func load(from dir: URL) -> GhostConfig {
        let file = dir.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: file) else { return GhostConfig() }
        if let c = try? GhostJSON.decoder().decode(GhostConfig.self, from: data) { return c }
        // Not JSON at all: the next save would overwrite it, so a copy is kept beside it.
        let copy = dir.appendingPathComponent("config.damaged.json")
        if (try? Data(contentsOf: copy)) != data { try? Files.writeAtomically(data, to: copy) }
        return GhostConfig()
    }

    public func save(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Files.writeAtomically(try GhostJSON.encoder(pretty: true).encode(self), to: dir.appendingPathComponent("config.json"))
    }
}

/// Where the helper keeps its state, token and logs.
public enum GhostPaths {
    public static var defaultStateDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["GHOSTSTATE_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("GhostState")
    }

    /// Ghost State's own model folder: one-file copies it makes and (later) models it downloads.
    /// Next to ~/.ollama and ~/.lmstudio; $GHOSTSTATE_MODELS overrides it.
    /// The folder app recipes install under (…/apps/<id>): ~/.ghoststate, a path without spaces.
    public static var appsRoot: String { NSHomeDirectory() + "/.ghoststate" }

    public static var modelsDirectory: String {
        if let override = ProcessInfo.processInfo.environment["GHOSTSTATE_MODELS"], !override.isEmpty {
            return (override as NSString).expandingTildeInPath
        }
        return NSHomeDirectory() + "/.ghoststate/models"
    }
}

/// What a client needs to find and talk to the running helper (written to helper.json).
public struct HelperInfo: Codable, Sendable, Hashable {
    public var port: Int
    public var pid: Int32
    public var version: String
    /// Port of the model router, when it is listening.
    public var routerPort: Int?
    /// The helper program's path and its modification time when it started: if the file on disk
    /// changes (an updated app), this helper is outdated.
    public var executable: String?
    public var executableModified: Double?
    public init(port: Int, pid: Int32, version: String, routerPort: Int? = nil, executable: String? = nil, executableModified: Double? = nil) {
        self.port = port; self.pid = pid; self.version = version; self.routerPort = routerPort
        self.executable = executable; self.executableModified = executableModified
    }

    /// True when a caller whose own helper program is `path`, at `version`, should replace this
    /// helper: its program is gone (the app moved or was deleted); it is the same file, changed
    /// since it started (rebuilt or updated in place); or it is another copy (the app moved from
    /// Downloads, or run from a translocated path) that is a newer version, or the same version
    /// built later. An older copy never replaces a newer helper.
    public func isOutdated(comparedWith path: String, version callerVersion: String = ghostStateVersion) -> Bool {
        guard let exe = executable, let started = executableModified else { return false }
        if !Files.isFile(atPath: exe) { return true }
        let theirs = Files.modificationTime(atPath: path)
        if Files.realPath(exe) == Files.realPath(path) { return abs(theirs - started) > 0.5 }
        // Another copy replaces it only with a helper that is really there.
        guard Files.isFile(atPath: path) else { return false }
        if UpdateCheck.isNewer(callerVersion, than: version) { return true }
        if UpdateCheck.isNewer(version, than: callerVersion) { return false }
        return theirs > started + 1
    }

    /// Asks an outdated helper to stop (models keep running; the next helper takes them back) and
    /// waits for it to go. Returns true if it went.
    public static func retireOutdated(stateDirectory: URL = GhostPaths.defaultStateDirectory, helper path: String) async -> Bool {
        guard let data = try? Data(contentsOf: stateDirectory.appendingPathComponent("helper.json")),
              let info = try? GhostJSON.decoder().decode(HelperInfo.self, from: data),
              Processes.isAlive(info.pid), info.isOutdated(comparedWith: path, version: ghostStateVersion) else { return false }
        // Not in the middle of a start, download or install: that would leave an engine loading with
        // nobody watching it, or cut a download. The old helper keeps serving; it is replaced next time.
        let busyKinds: Set<String> = ["start", "download", "join", "install", "update"]
        if let c = await GhostClient.existing(stateDirectory), let s = try? await c.state(),
           s.jobs.contains(where: { $0.status == .running && busyKinds.contains($0.kind) }) { return false }
        kill(info.pid, SIGTERM)
        // The old helper gives up its place (closes its ports, removes helper.json) at once, then may stay
        // a few seconds to let answers it is streaming finish: the new one need not wait for that.
        func released() -> Bool {
            guard Processes.isAlive(info.pid) else { return true }
            guard let d = try? Data(contentsOf: stateDirectory.appendingPathComponent("helper.json")),
                  let now = try? GhostJSON.decoder().decode(HelperInfo.self, from: d) else { return true }
            return now.pid != info.pid
        }
        for _ in 0..<50 where !released() { try? await Task.sleep(nanoseconds: 100_000_000) }
        return released()
    }
}

/// A download choice with whether it fits and whether it is already here.
public struct HubChoice: Codable, Sendable, Hashable {
    public var variant: HubVariant
    public var fit: FitEstimate
    public var downloaded: Bool
    /// Why no engine here can run this download (read from the file's own header before downloading), or nil.
    public var unsupported: String?
    /// An engine that is not installed yet but runs this download (its id), when the file is in its own format.
    public var needsEngine: String?
    /// The one engine that runs this download, installed or not, when it is in that engine's own format.
    public var onlyEngine: String?
    /// For an image model in separate files: the others it needs, which download with it.
    public var alsoNeeds: [Extra]?
    public struct Extra: Codable, Sendable, Hashable { public var role: String; public var repo: String; public var path: String; public var bytes: Int64 }
    public init(variant: HubVariant, fit: FitEstimate, downloaded: Bool, unsupported: String? = nil, needsEngine: String? = nil, onlyEngine: String? = nil) {
        self.variant = variant; self.fit = fit; self.downloaded = downloaded; self.unsupported = unsupported; self.needsEngine = needsEngine; self.onlyEngine = onlyEngine
    }

    /// Whether `variant` suits this Mac, as Discover shows it. A download outlasts what is open
    /// this second, so the yardstick is the Mac: green when it fits now, amber when it fits once
    /// other apps are closed, red only when this Mac cannot hold it at all.
    public static func judge(_ v: HubVariant, memory: MemoryInfo, freedByStopping: Int64, kind: ModelKind = .text, extraBytes: Int64 = 0) -> FitEstimate {
        let model = ModelRecord(id: "hub", name: v.name, path: "", sizeBytes: v.totalBytes + extraBytes, format: ["mlx", "mflux"].contains(v.format ?? "") ? .safetensors : .gguf, quant: v.quant,
                                source: "", sourceKind: .local, engines: [], notes: "", kind: kind)
        var fit = FitEstimate.estimate(model: model, contextTokens: FitEstimate.discoverContext, memory: memory, freedByStopping: freedByStopping)
        let ram = Int64(memory.totalBytes)
        let gb = { (b: Int64) in ByteFormat.memory(b) }
        switch fit.verdict {
        case .fits:
            fit.message = "Fits this Mac: " + fit.message.prefix(1).lowercased() + fit.message.dropFirst()
        case .tight, .tooBig:
            // Red only when this Mac cannot hold it at all (an estimate's "tight" always can).
            guard FitEstimate.macCanHold(fit.totalBytes, memory) else { break }
            fit.verdict = .tight
            fit.message = "Fits this Mac if you close apps: it needs about \(gb(fit.totalBytes)) of the Mac's \(ByteFormat.macMemory(UInt64(ram))), "
                + "and \(gb(fit.budgetBytes)) is free right now. Close other apps"
                + (freedByStopping > 0 ? " or stop the running model" : "") + " before you start it."
        }
        return fit
    }
}

/// Settings the app and CLI change through the API.
/// Fields left nil are not changed by an update.
public struct GhostSettings: Codable, Sendable, Hashable {
    /// Minutes without requests before a model is stopped; 0 turns it off.
    public var idleUnloadMinutes: Int?
    /// Context for models the router starts on demand.
    public var routerContextTokens: Int?
    /// Model id for requests that name no known model; "" clears it.
    public var routerDefaultModelID: String?
    /// The router's port (1024–65535). Changing it restarts the router.
    public var routerPort: Int?
    /// Let other devices on the network use the router, with a key.
    public var routerShareOnNetwork: Bool?
    /// The key other devices must send. Read only, except "" which makes a new one.
    public var routerNetworkKey: String?
    /// This Mac's addresses on the network, for showing what other devices should use. Read only.
    public var networkAddresses: [String]?
    /// Tool name → model id, for requests naming a model Ghost State does not have. A "" value removes one.
    public var routerToolModels: [String: String]?
    /// Model id → context when the router starts it. A 0 value removes one.
    public var routerModelContext: [String: Int]?
    /// Model id → engine id when the router starts it. A "" value removes one.
    public var routerEngines: [String: String]?
    /// Model id → what the person chose for it. An empty one removes it.
    public var modelTuning: [String: ModelTuning]?
    /// Keep other models loaded when a new one fits beside them.
    public var keepSeveral: Bool?
    /// Set when the router could not listen on the chosen port. Read only.
    public var routerError: String?

    enum CodingKeys: String, CodingKey {
        case idleUnloadMinutes, routerContextTokens, routerDefaultModelID = "routerDefaultModelId", routerPort
        case routerShareOnNetwork, routerNetworkKey, networkAddresses, routerToolModels, routerModelContext, routerEngines, routerError, modelTuning, keepSeveral
    }
    public init(idleUnloadMinutes: Int? = nil, routerContextTokens: Int? = nil, routerDefaultModelID: String? = nil, routerPort: Int? = nil) {
        self.idleUnloadMinutes = idleUnloadMinutes; self.routerContextTokens = routerContextTokens
        self.routerDefaultModelID = routerDefaultModelID; self.routerPort = routerPort
    }
}

public struct ServiceState: Codable, Sendable {
    public var version: String
    public var system: MemoryInfo
    public var engines: [EngineState]
    public var jobs: [JobRecord]
    /// Requests waiting for another model's answers to finish before Ghost State switches models.
    public var waiting: [WaitingRequest]?
}

/// A tool's request for a model that is not loaded, waiting while another model finishes answering.
public struct WaitingRequest: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var model: String
    public var tool: String
    public var since: Date
    /// The model in use, and how many answers it is still giving.
    public var busyModel: String
    public var busyRequests: Int
}

/// The helper's brain: owns the engines, jobs and model list, and answers the local API.
/// Everything a client can do goes through `handle`, so the app, the CLI and scripts behave the same.
public actor GhostService {
    public let stateDirectory: URL
    public let engines: EngineManager
    let tester: EngineTester
    let engineFolder: EngineFolder
    let gitHub: URL
    public let jobs = JobManager(keep: 30)
    private var config: GhostConfig
    private var models: [ModelRecord] = []
    private var modelsScannedAt: Date = .distantPast
    private var benchmarks: [BenchmarkResult] = []
    private let token: String
    private var port: Int

    /// The Mac's memory when deciding what can stay loaded; checks give a fixed amount.
    private let memoryNow: @Sendable () -> MemoryInfo

    public init(stateDirectory: URL, adapters: [any EngineAdapter] = EngineManager.standardAdapters(),
                roots: ScanRoots? = nil, healthInterval: Double = 0.5,
                trash: @escaping @Sendable (URL) throws -> URL? = Library.systemTrash,
                hubBase: URL = Hub.defaultBase, memory: @escaping @Sendable () -> MemoryInfo = { SystemStats.memory() },
                engineFolder: EngineFolder = EngineFolder(), gitHub: URL = EngineLink.gitHub) throws {
        self.gitHub = gitHub
        self.engineFolder = engineFolder
        memoryNow = memory
        self.hubBase = hubBase
        self.likes = HubLikesReader(base: hubBase)
        sizes = HubSizesReader(base: hubBase)
        self.stateDirectory = stateDirectory
        self.trashMover = trash
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // The folder holds the access token and engine logs: owner only, even if it already existed.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDirectory.path)
        self.config = GhostConfig.load(from: stateDirectory)
        self.port = config.port
        self.token = try Self.loadOrCreateToken(in: stateDirectory)
        self.tester = EngineTester(stateDirectory: stateDirectory)
        self.engines = EngineManager(adapters: adapters + (config.customEngines ?? []).map { CustomAdapter($0) }, supervisor: Supervisor(stateDirectory: stateDirectory),
                                     stateDirectory: stateDirectory, healthInterval: healthInterval)
        self.rootsOverride = roots
        self.history = try? HistoryStore(path: stateDirectory.appendingPathComponent("history.sqlite"))
        if let data = try? Data(contentsOf: stateDirectory.appendingPathComponent("benchmarks.json")),
           let saved = try? GhostJSON.decoder().decode([BenchmarkResult].self, from: data) { benchmarks = saved }
        if let data = try? Data(contentsOf: stateDirectory.appendingPathComponent("measurements.json")),
           let saved = try? GhostJSON.decoder().decode([MemoryMeasurement].self, from: data) {
            // Figures saved from a miscounted running figure (more than this Mac has) are dropped.
            let total = SystemStats.memory().totalBytes
            measurements = saved.filter { MemoryMeasurement.plausible($0, totalBytes: total) }
        }
    }

    private let rootsOverride: ScanRoots?
    /// Memory each model really used, by context size (see `MemoryMeasurement`).
    private var measurements: [MemoryMeasurement] = []

    public func memoryMeasurements() -> [MemoryMeasurement] { measurements }

    /// Records what running models use, once they have settled (a minute after starting). Keeps the
    /// largest seen during a run, one entry per model, engine and context size.
    func measureRunning(_ states: [EngineState], now: Date = Date()) {
        var changed = false
        for e in states {
            guard let run = e.run, e.status == .running, let bytes = e.footprintBytes, bytes > 0,
                  now.timeIntervalSince(run.startedAt) > 60 else { continue }
            let ctx = run.options.contextTokens ?? 0
            guard ctx > 0 else { continue }
            // The engine's own memory and the weights' share, kept apart (see MemoryMeasurement).
            let weights = e.weightsBytes.map { min(Int64($0), Int64(bytes)) }
            let working = weights.map { Int64(bytes) - $0 }
            if let i = measurements.firstIndex(where: { $0.modelID == run.modelID && $0.engineID == EngineCopy.base(e.id) && $0.contextTokens == ctx }) {
                let fresh = measurements[i].date < run.startedAt   // a new run replaces an older one's figure
                if fresh || Int64(bytes) > measurements[i].bytes {
                    measurements[i].bytes = Int64(bytes); measurements[i].date = now
                    measurements[i].workingBytes = working; measurements[i].weightsBytes = weights
                    changed = true
                }
            } else {
                measurements.append(MemoryMeasurement(modelID: run.modelID, engineID: EngineCopy.base(e.id), contextTokens: ctx, bytes: Int64(bytes), date: now,
                                                      workingBytes: working, weightsBytes: weights))
                changed = true
            }
        }
        if changed, let data = try? GhostJSON.encoder(pretty: true).encode(measurements) {
            try? Files.writeAtomically(data, to: stateDirectory.appendingPathComponent("measurements.json"))
        }
    }

    /// Identical model files kept in more than one place.
    public func duplicates() async -> [DuplicateGroup] {
        let models = await modelList()
        let inUse = Set(await engines.currentRuns().map(\.modelID))
        return Duplicates.find(models, inUse: inUse, ownFolder: scanRoots().ghostStateModels ?? GhostPaths.modelsDirectory)
    }
    /// Memory and speed history; nil if the database could not be opened (history is optional).
    public let history: HistoryStore?
    private var background: Task<Void, Never>?
    private let trashMover: @Sendable (URL) throws -> URL?
    /// Hugging Face (or a stand-in, in checks).
    public let hubBase: URL
    private let likes: HubLikesReader
    private let sizes: HubSizesReader

    public func configuredPort() -> Int { config.port }
    public func setBoundPort(_ p: Int) { port = p }

    /// Waits, at most `timeout` seconds, for answers the router is streaming to finish: the helper calls
    /// this when told to stop (an update, a restart), after it stops taking new requests, so a tool
    /// mid-answer is not cut off (LIFE-02). Returns how many were still running when it gave up.
    @discardableResult
    public func drain(timeout: Double) async -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await engines.totalInFlight() == 0 { return 0 }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return await engines.totalInFlight()
    }
    public func authToken() -> String { token }

    public func restore() async {
        if let history {
            await jobs.setOnFinish { job in Task { try? await history.record(job: job) } }
        }
        await tester.clearLeftovers()
        engineFolder.clearWaiting()
        engineFolder.clearDownloads()
        await engines.restore()
        Task { await self.resumeSavedDownloads() }
    }

    // MARK: activity and usage

    /// Stores one routed request (the router calls this as each request ends).
    public func recordRequest(_ r: RequestRecord) async {
        try? await history?.record(request: r)
    }

    /// Activity for the last `days`: jobs still in memory (running ones included) merged with stored ones.
    public func activity(days: Double) async -> [JobRecord] {
        let live = await jobs.snapshot()
        let stored = (try? await history?.jobs(since: Date().addingTimeInterval(-days * 86_400))) ?? []
        let liveIDs = Set(live.map(\.id))
        return (live + stored.filter { !liveIDs.contains($0.id) }).sorted { $0.started > $1.started }
    }

    public func requests(hours: Double) async -> [RequestRecord] {
        (try? await history?.requests(since: Date().addingTimeInterval(-hours * 3600))) ?? []
    }

    public func usage(hours: Double, buckets: Int, models: Set<String>?, tools: Set<String>?, since from: Date? = nil, until to: Date? = nil) async -> UsageReport {
        let until = to ?? Date(), since = min(from ?? until.addingTimeInterval(-hours * 3600), until.addingTimeInterval(-1))
        return UsageReport.make(await requests(hours: max(0.05, Date().timeIntervalSince(since) / 3600)), since: since, until: until, count: buckets, models: models, tools: tools)
    }

    /// Starts the helper's background work: sampling activity and memory every `interval`
    /// seconds into the history, and unloading models idle longer than the configured time.
    public func startBackgroundWork(interval: Double = 5) {
        guard background == nil else { return }
        background = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                await self?.backgroundTick(tick: tick, interval: interval)
                tick += 1
                try? await Task.sleep(nanoseconds: UInt64(interval * 1e9))
            }
        }
    }

    public func stopBackgroundWork() { background?.cancel(); background = nil }

    public func backgroundTick(tick: Int, interval: Double) async {
        await engines.sampleActivity()
        let states = await engines.states()
        // An engine that died after starting goes into Activity, with why: it is kept, notified and shown.
        for crash in await engines.takeCrashes() {
            noteRouterSetback(modelID: crash.modelID, reason: crash.summary, crash: true)
            _ = try? await jobs.submit(kind: "crash", label: "\(crash.modelName) stopped unexpectedly on \(crash.engineName)") { throw crash }
        }
        let mem = SystemStats.memory()
        let live = states.filter { $0.run != nil }
        let running = live.max { ($0.footprintBytes ?? 0) < ($1.footprintBytes ?? 0) }   // the biggest names the sample
        let engineBytes = live.compactMap(\.footprintBytes), speeds = live.compactMap(\.liveTokensPerSecond)
        let pressure: Int = switch mem.pressure { case .normal: 1; case .warning: 2; case .critical: 4; case .unknown: 0 }
        try? await history?.record(HistorySample(time: Date(), availableBytes: mem.availableBytes, swapUsedBytes: mem.swapUsedBytes,
                                                 compressedBytes: mem.compressedBytes, pressure: pressure,
                                                 engineBytes: engineBytes.isEmpty ? nil : engineBytes.reduce(0, +),
                                                 tokensPerSecond: speeds.isEmpty ? nil : speeds.reduce(0, +), engineID: running.map { EngineCopy.base($0.id) },
                                                 macOSBytes: MemoryParts(memory: mem, engines: live).macOS))
        let perMinute = max(1, Int(60 / interval))
        if tick % (perMinute * 60) == 0 { try? await history?.prune() }
        if tick % max(1, perMinute / 2) == 0 { await unloadIdle() }
        if tick % perMinute == 0 { measureRunning(states) }
    }

    /// Stops models that have had no requests for the configured number of minutes.
    func unloadIdle() async {
        config = GhostConfig.load(from: stateDirectory)
        let engines = self.engines, runs = await engines.currentRuns()
        for idle in await engines.idleEngines(minutes: 1) {
            let run = runs.first { $0.engineID == idle.engineID }
            if let run, config.modelTuning?[run.modelID]?.keepLoaded == true { continue }
            // The model's own setting, else the general one.
            guard let minutes = run.flatMap({ config.modelTuning?[$0.modelID]?.idleMinutes }) ?? config.idleUnloadMinutes,
                  minutes > 0, idle.idleSeconds >= Double(minutes) * 60 else { continue }
            let name = run?.modelName ?? idle.engineID
            _ = try? await jobs.submit(kind: "idle-stop", label: "Unloaded \(name) after \(minutes) min idle", group: "engine-control") {
                try JSONValue.from(try await engines.stop(engineID: idle.engineID), ok: true)
            }
        }
    }

    public func currentConfig() -> GhostConfig {
        config = GhostConfig.load(from: stateDirectory)
        return config
    }

    /// Requests waiting to switch models (see `ensureRunning`).
    private var waiting: [String: WaitingRequest] = [:]
    /// The longest a request waits for another model's answers before Ghost State switches anyway.
    var switchPatience: TimeInterval = 120

    /// Makes sure `model` is being served, starting it (as a normal job, visible in Activity) if not.
    /// Waits for another start or stop in progress rather than failing. When another model is in the
    /// middle of answering (a different tool's request), waits for those answers to finish (up to
    /// `switchPatience`) instead of cutting them off, and shows the wait in the app.
    /// Failed starts and crashes of models the router started, so a tool retrying its request does not
    /// start a broken model again every time (ACT-02). A start by hand clears it.
    public struct RouterSetback: Sendable {
        public var count: Int, last: Date, reason: String, crash: Bool
        public init(count: Int, last: Date, reason: String, crash: Bool) { self.count = count; self.last = last; self.reason = reason; self.crash = crash }
    }
    private var routerSetbacks: [String: RouterSetback] = [:]

    /// How long the router waits before starting a model again after `count` setbacks: 30 s, doubling, at most 10 min.
    public static func routerBackoff(_ count: Int) -> TimeInterval { min(600, 30 * pow(2, Double(max(0, count - 1)))) }

    func noteRouterSetback(modelID: String, reason: String, crash: Bool, now: Date = Date()) {
        var s = routerSetbacks[modelID] ?? RouterSetback(count: 0, last: now, reason: reason, crash: crash)
        // An old setback is forgotten: half an hour later the model gets a fresh start.
        if now.timeIntervalSince(s.last) > 1800 { s.count = 0 }
        s.count += 1; s.last = now; s.reason = reason; s.crash = crash
        routerSetbacks[modelID] = s
    }

    /// Why the router will not start this model now, or nil. One crash is let go (it may have been a one-off);
    /// a failed start, or a second crash, waits.
    func routerHoldOff(_ model: ModelRecord, now: Date = Date()) -> String? {
        Self.routerHoldOff(routerSetbacks[model.id], modelName: model.name, now: now)
    }

    public static func routerHoldOff(_ setback: RouterSetback?, modelName: String, now: Date = Date()) -> String? {
        guard let s = setback, !(s.crash && s.count < 2) else { return nil }
        let wait = routerBackoff(s.crash ? s.count - 1 : s.count) - now.timeIntervalSince(s.last)
        guard wait > 0 else { return nil }
        let again = wait < 90 ? "\(Int(wait.rounded(.up))) s" : "\(Int((wait / 60).rounded(.up))) min"
        let what = s.crash ? "\(modelName) has stopped unexpectedly \(s.count) times recently. The last time: \(s.reason)" : s.reason
        return what + "\nGhost State will try to start it again in \(again); starting it from Ghost State tries now."
    }

    public func ensureRunning(_ model: ModelRecord, tool: String = "Ghost State") async throws -> EngineRun {
        if model.isServed, let id = model.engines.first { return try await engines.start(engineID: id, model: model).run }
        for _ in 0..<3 {
            if let run = await engines.currentRuns().first(where: { $0.modelID == model.id }) {
                if Ports.isOpen(run.port) { return run }
                // It died and the periodic look hasn't noticed yet: look now, and start it again
                // rather than send the request to an engine that is gone.
                _ = await engines.states()
                if await engines.currentRuns().contains(where: { $0.modelID == model.id }) { return run }
            }
            if let why = routerHoldOff(model) { throw EngineError.requestFailed(why) }
            let launch = LaunchDefaults.choose(for: model, config: currentConfig(), benchmarks: benchmarks)
            guard let engineID = launch.engineID else {
                throw EngineError.incompatible("No installed engine can run \(model.name).")
            }
            // A server that answers for any of its models (mlx-audio) is used as it is.
            if await engines.adapter(engineID)?.servesAnyModel == true,
               let run = await engines.currentRuns().first(where: { $0.engineID == engineID }) { return run }
            let options = LaunchOptions(contextTokens: launch.contextTokens)
            if await engines.adapter(engineID)?.runsAlongside != true { try await waitForAnswers(model: model, engineID: engineID, options: options, tool: tool) }
            let job: JobRecord
            do {
                job = try await jobs.submit(kind: "start", label: "Start \(model.name) for an API request", group: "engine-control") { [weak self] in
                    guard let self else { throw CancellationError() }
                    do { return try JSONValue.from(try await self.startForRequest(engineID: engineID, model: model, options: options), ok: true) }
                    catch let e as EngineError { throw StartFailure(underlying: e, engineID: engineID, modelID: model.id) }
                }
            } catch is JobGroupBusy {
                await jobs.waitForGroup("engine-control")
                continue
            }
            let done = await jobs.wait(for: job.id)
            if done?.status == .failed {
                let reason = done?.error ?? "Could not start \(model.name)."
                if reason != "Cancelled" { noteRouterSetback(modelID: model.id, reason: reason, crash: false) }
                throw EngineError.requestFailed(reason)
            }
        }
        if let run = await engines.currentRuns().first(where: { $0.modelID == model.id }) { return run }
        throw EngineError.requestFailed("\(model.name) could not be started: other starts kept getting in the way.")
    }

    public func historySamples(hours: Double, points: Int) async -> [HistorySample] {
        (try? await history?.samples(since: Date().addingTimeInterval(-hours * 3600), points: points)) ?? []
    }

    public func settings() -> GhostSettings {
        config = GhostConfig.load(from: stateDirectory)
        var s = GhostSettings(idleUnloadMinutes: config.idleUnloadMinutes, routerContextTokens: config.routerContextTokens ?? 32768,
                              routerDefaultModelID: config.routerDefaultModelID, routerPort: routerListening ?? config.routerPort ?? ModelRouter.defaultPort)
        s.routerShareOnNetwork = config.routerShareOnNetwork ?? false
        s.routerNetworkKey = config.routerShareOnNetwork == true ? config.routerNetworkKey : nil
        s.networkAddresses = config.routerShareOnNetwork == true ? NetworkAddresses.current() : nil
        s.routerToolModels = config.routerToolModels ?? [:]
        s.routerModelContext = config.routerModelContext ?? [:]
        s.modelTuning = config.modelTuning ?? [:]; s.keepSeveral = config.keepSeveral ?? true
        s.routerEngines = config.routerEngines ?? [:]
        s.routerError = routerError
        return s
    }

    // MARK: router listener

    /// Restarts the router's listener on (port, share on network); returns why it could not, if it could not.
    public typealias RouterRestarter = @Sendable (_ port: Int, _ shareOnNetwork: Bool) async -> String?
    private var routerRestarter: RouterRestarter?
    private var routerListening: Int?
    private var routerError: String?
    public func setRouterRestarter(_ f: @escaping RouterRestarter) { routerRestarter = f }
    public func setRouterListening(port: Int?, error: String?) { routerListening = port; routerError = error }

    public func update(_ s: GhostSettings) async throws -> GhostSettings {
        config = GhostConfig.load(from: stateDirectory)
        let before = config
        if let m = s.idleUnloadMinutes, m < 0 || m > 24 * 60 { throw EngineError.requestFailed("Idle time must be between 0 and 1440 minutes.") }
        if let m = s.idleUnloadMinutes { config.idleUnloadMinutes = m > 0 ? m : nil }
        if let c = s.routerContextTokens {
            guard (2048...1_048_576).contains(c) else { throw EngineError.requestFailed("Context must be between 2K and 1M tokens.") }
            config.routerContextTokens = c
        }
        if let d = s.routerDefaultModelID { config.routerDefaultModelID = d.isEmpty ? nil : d }
        if let p = s.routerPort, p != (config.routerPort ?? ModelRouter.defaultPort) {
            guard (1024...65535).contains(p), p != config.port else { throw EngineError.requestFailed("Choose a port from 1024 to 65535 that Ghost State's helper is not using.") }
            config.routerPort = p
        }
        if let share = s.routerShareOnNetwork {
            config.routerShareOnNetwork = share ? true : nil
            if share, (config.routerNetworkKey ?? "").isEmpty { config.routerNetworkKey = Self.newNetworkKey() }
        }
        if s.routerNetworkKey == "" { config.routerNetworkKey = Self.newNetworkKey() }   // "" asks for a new key
        for (tool, id) in s.routerToolModels ?? [:] {
            var m = config.routerToolModels ?? [:]; m[tool] = id.isEmpty ? nil : id; config.routerToolModels = m.isEmpty ? nil : m
        }
        for (id, ctx) in s.routerModelContext ?? [:] {
            guard ctx == 0 || (2048...1_048_576).contains(ctx) else { throw EngineError.requestFailed("Context must be between 2K and 1M tokens.") }
            var m = config.routerModelContext ?? [:]; m[id] = ctx == 0 ? nil : ctx; config.routerModelContext = m.isEmpty ? nil : m
        }
        if let k = s.keepSeveral { config.keepSeveral = k ? nil : false }
        for (id, tuning) in s.modelTuning ?? [:] {
            if let why = tuning.problem { throw EngineError.requestFailed(why) }
            var m = config.modelTuning ?? [:]; m[id] = tuning.isEmpty ? nil : tuning; config.modelTuning = m.isEmpty ? nil : m
        }
        for (id, engine) in s.routerEngines ?? [:] {
            var m = config.routerEngines ?? [:]; m[id] = engine.isEmpty ? nil : engine; config.routerEngines = m.isEmpty ? nil : m
        }
        try config.save(to: stateDirectory)
        // A new port or sharing setting means listening again. If that fails, go back to what worked.
        let port = config.routerPort ?? ModelRouter.defaultPort, share = config.routerShareOnNetwork == true
        if port != (before.routerPort ?? ModelRouter.defaultPort) || share != (before.routerShareOnNetwork == true), let restart = routerRestarter {
            if let why = await restart(port, share) {
                config.routerPort = before.routerPort; config.routerShareOnNetwork = before.routerShareOnNetwork
                try config.save(to: stateDirectory)
                _ = await restart(before.routerPort ?? ModelRouter.defaultPort, before.routerShareOnNetwork == true)
                throw EngineError.requestFailed(why)
            }
        }
        return settings()
    }

    static func newNetworkKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return "gs-" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - token

    public static func loadOrCreateToken(in dir: URL) throws -> String {
        let url = dir.appendingPathComponent("token")
        if let t = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), t.count >= 32 {
            return t
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw EngineError.requestFailed("Could not create an access token")
        }
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        // Two helpers starting at once on a new Mac: the first to put its token there wins, and the other uses that
        // one. Replacing it would lock out whoever had read the first.
        let own = dir.appendingPathComponent("token.\(getpid()).\(UInt32.random(in: 0 ... .max))")
        try Files.writeAtomically(Data(t.utf8), to: own)
        defer { try? FileManager.default.removeItem(at: own) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: own.path)
        if link(own.path, url.path) == 0 { return t }
        if let theirs = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), theirs.count >= 32 { return theirs }
        guard rename(own.path, url.path) == 0 else { throw EngineError.requestFailed("Could not save the access token in \(dir.path)") }   // a damaged one
        return t
    }

    /// Constant-time comparison so the token cannot be guessed byte by byte from response timings.
    static func tokensMatch(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    // MARK: - models

    /// The models in these folders, each with the engines that can run it. The command line uses this
    /// too when no helper is running, so both give the same answer.
    public static func scan(_ roots: ScanRoots, overrides: [String: ModelOverride], adapters: [any EngineAdapter]) -> [ModelRecord] {
        let installed = Set(adapters.filter { $0.detect().installed }.map(\.id))
        return Registry.scan(roots, overrides: overrides).map { m in
            var m = m
            if overrides[m.path]?.engines == nil {
                m.engines = adapters.filter { $0.compatibility(with: m).isCompatible }.map(\.id)
            }
            // Offered, chosen and started only on engines that are here; the others are named
            // so the app can offer to install one.
            m.enginesNotInstalled = m.engines.filter { !installed.contains($0) }
            m.engines = m.engines.filter { installed.contains($0) }
            if m.format == .safetensors, m.engines.contains("splash") { m.splashRuns = SplashCheck.ask(m, splash: SplashAdapter().detect().executablePath) == .runs }
            return m
        }
    }

    public func modelList(refresh: Bool = false) async -> [ModelRecord] {
        if refresh || Date().timeIntervalSince(modelsScannedAt) > 60 || models.isEmpty {
            config = GhostConfig.load(from: stateDirectory)   // pick up folders added with `ghoststate dirs add`
            await engines.setCustom(config.customEngines ?? [])
            let roots = scanRoots()
            let adapters = engines.adapters
            models = Self.scan(roots, overrides: config.overrides, adapters: adapters).map { m in
                var m = m
                m.enginesAfterJoining = adapters.filter { $0.runsAfterJoining(m) }.map(\.id)
                if !m.enginesAfterJoining.isEmpty, Files.isFile(atPath: joinedPath(for: m, in: roots)) {
                    m.joinedCopyPath = joinedPath(for: m, in: roots)
                }
                return m
            }
            // Apple's on-device model is part of macOS, not a file: listed when its engine can run it.
            if adapters.contains(where: { $0.id == "apple" && $0.detect().installed }) {
                models.append(AppleOnDevice.record(contextTokens: AppleOnDevice.status().contextTokens))
            }
            // And what each of the person's own servers answers with.
            models += (config.customEngines ?? []).compactMap(\.servedModel)
            modelsScannedAt = Date()
        }
        return models
    }

    func scanRoots() -> ScanRoots {
        var roots = rootsOverride ?? ScanRoots.defaults()
        roots.localDirectories += config.modelDirectories.map { ($0 as NSString).expandingTildeInPath }
        return roots
    }

    public func librarySummary() async -> LibrarySummary {
        Library.summary(models: await modelList(), roots: scanRoots())
    }

    /// Moves a model to the Trash after the safety checks in `Library.moveToTrash`.
    public func trash(modelID: String, confirmName: String) async throws -> TrashResult {
        guard let model = await modelList(refresh: true).first(where: { $0.id == modelID }) else {
            throw EngineError.unknownModel(modelID)
        }
        let running = await engines.states().compactMap { s in s.run.map { (path: $0.modelPath, engine: s.name) } }
        let result = try Library.moveToTrash(model, confirmName: confirmName, roots: scanRoots(), running: running,
                                           mover: trashMover)
        _ = await modelList(refresh: true)
        return result
    }

    public func state() async -> ServiceState {
        ServiceState(version: ghostStateVersion, system: SystemStats.memory(),
                     engines: await engines.states(), jobs: await jobs.snapshot(),
                     waiting: waiting.isEmpty ? nil : waiting.values.sorted { $0.since < $1.since })
    }

    // MARK: - API

    public func handle(_ req: HTTPRequest) async -> HTTPResponse {
        let seg = req.segments
        guard seg.first == "v1" else { return .error(404, "Not found") }
        if req.method == "GET", seg == ["v1", "health"] {
            let body: JSONValue = ["ok": true, "version": .string(ghostStateVersion)]
            return .json(body)
        }
        // Only requests addressed to this Mac's loopback (blocks DNS-rebinding from web pages).
        let host = (req.headers["host"] ?? "").split(separator: ":").first.map(String.init) ?? ""
        guard host == "127.0.0.1" || host == "localhost" else { return .error(403, "Requests must be addressed to 127.0.0.1") }
        let presented = (req.headers["authorization"] ?? "").replacingOccurrences(of: "Bearer ", with: "")
        guard Self.tokensMatch(presented, token) else { return .error(401, "Missing or wrong access token") }

        switch (req.method, Array(seg.dropFirst())) {
        case ("GET", ["state"]):
            return .json(await state())
        case ("GET", ["models"]):
            return .json(["models": await modelList(refresh: req.query["refresh"] == "1")])
        case ("GET", let p) where p.count == 3 && p[0] == "models" && p[2] == "launch":
            var found = await modelList().first(where: { $0.id == p[1] })
            if found == nil { found = await modelList(refresh: true).first(where: { $0.id == p[1] }) }
            guard let model = found else { return .error(404, EngineError.unknownModel(p[1]).localizedDescription) }
            return .json(LaunchDefaults.choose(for: model, config: currentConfig(), benchmarks: benchmarks))
        case ("GET", ["library"]):
            return .json(await librarySummary())
        case ("POST", let p) where p.count == 3 && p[0] == "models" && p[2] == "trash":
            guard let b = try? GhostJSON.decoder().decode(TrashBody.self, from: req.body) else {
                return .error(400, "Expected {\"confirm_name\": \"<model name>\"}")
            }
            do {
                return .json(try await trash(modelID: p[1], confirmName: b.confirmName))
            } catch let e as LibraryError {
                switch e {
                case .inUse: return .error(409, e.localizedDescription)
                case .confirmationMismatch: return .error(400, e.localizedDescription)
                case .outsideLibrary: return .error(403, e.localizedDescription)
                case .missing: return .error(404, e.localizedDescription)
                case .trashFailed: return .error(500, e.localizedDescription)
                }
            } catch {
                return .error(404, error.localizedDescription)
            }
        case ("POST", let p) where p.count == 3 && p[0] == "models" && p[2] == "join":
            return await joinModel(id: p[1])
        case ("GET", ["hub", "search"]):
            guard let q = req.query["q"], !q.isEmpty else { return .error(400, "Give a search with ?q=") }
            let sort = req.query["sort"].flatMap(HubSort.init(rawValue:)) ?? .downloads
            let limit = min(1000, max(1, Int(req.query["limit"] ?? "30") ?? 30))
            do { return .json(["models": try await Hub.search(q == "*" ? "" : q, sort: sort, limit: limit, anyFormat: req.query["all"] == "1",
                                                                    library: ["mlx", "muse", "mflux"].contains(req.query["format"] ?? "") ? req.query["format"]! : "gguf",
                                                                    task: req.query["task"].flatMap { ["text-to-speech", "automatic-speech-recognition"].contains($0) ? $0 : nil },
                                                                    base: hubBase)]) }
            catch { return .error(502, "Hugging Face search failed: \(error.localizedDescription)") }
        case ("GET", ["engines", "versions"]):
            return .json(["versions": await engineVersions(refresh: req.query["refresh"] == "1")])
        case ("GET", ["hub", "files"]):
            guard let repo = req.query["repo"], Self.validRepo(repo) else { return .error(400, "Give a repository with ?repo=OWNER/NAME") }
            do { return .json(["files": try await Hub.files(repo: repo, base: hubBase)]) }
            catch { return .error(502, "Could not list \(repo): \(error.localizedDescription)") }
        case ("GET", ["hub", "model"]):
            guard let repo = req.query["repo"], Self.validRepo(repo) else { return .error(400, "Give a repository with ?repo=OWNER/NAME") }
            do { return .json(try await Hub.model(repo: repo, base: hubBase)) }
            catch HubError.http(404, _) { return .error(404, "Hugging Face has no model \(repo)") }
            catch { return .error(502, "Could not read \(repo): \(error.localizedDescription)") }
        case ("GET", ["hub", "copies"]):
            guard let repo = req.query["repo"], Self.validRepo(repo) else { return .error(400, "Give a repository with ?repo=OWNER/NAME") }
            do { return .json(["models": try await Hub.copies(of: repo, base: hubBase)]) }
            catch { return .error(502, "Could not list copies of \(repo): \(error.localizedDescription)") }
        case ("GET", ["hub", "likes"]):
            guard let user = req.query["user"], HubLikes.validUser(user) else { return .error(400, "Give a Hugging Face username with ?user=") }
            do {
                return .json(try await likes.read(user: user, query: req.query["q"] ?? "", limit: min(1000, max(0, Int(req.query["limit"] ?? "100") ?? 100)),
                                                  refresh: req.query["refresh"] == "1"))
            }
            catch HubError.http(404, _) { return .error(404, "Hugging Face has no user named \(user).") }
            catch { return .error(502, "Could not read \(user)'s likes: \(error.localizedDescription)") }
        case ("GET", ["hub", "sizes"]):
            let repos = (req.query["repos"] ?? "").split(separator: ",").map(String.init)
            guard !repos.isEmpty, repos.count <= 50, repos.allSatisfy(Self.validRepo) else { return .error(400, "Give up to 50 repositories with ?repos=OWNER/NAME,OWNER/NAME") }
            return .json(["sizes": await hubSizes(repos: repos)])
        case ("GET", ["hub", "variants"]):
            guard let repo = req.query["repo"], Self.validRepo(repo) else { return .error(400, "Give a repository with ?repo=OWNER/NAME") }
            do { return .json(["variants": try await hubVariants(repo: repo, check: req.query["check"] != "0")]) }
            catch { return .error(502, "Could not list \(repo): \(error.localizedDescription)") }
        case ("POST", ["hub", "download"]):
            return await hubDownload(body: req.body)
        case ("GET", ["history"]):
            let hours = min(24 * 7, max(0.05, Double(req.query["hours"] ?? "1") ?? 1))
            let points = min(2000, max(10, Int(req.query["points"] ?? "300") ?? 300))
            return .json(["samples": await historySamples(hours: hours, points: points)])
        case ("GET", ["duplicates"]):
            return .json(["groups": await duplicates()])
        case ("GET", ["measurements"]):
            return .json(["measurements": measurements])
        case ("GET", ["activity"]):
            let days = min(90, max(0.01, Double(req.query["days"] ?? "30") ?? 30))
            return .json(["jobs": await activity(days: days)])
        case ("GET", ["requests"]):
            let hours = min(24 * 90, max(0.05, Double(req.query["hours"] ?? "24") ?? 24))
            // ?after=UNIX_TIME: only requests newer than that (the app asks for what it has not seen yet).
            if let after = req.query["after"].flatMap(Double.init) {
                let since = Date(timeIntervalSince1970: after)
                // Times travel with millisecond precision, so the newest one the app holds reads up to 1 ms early.
                let newer = ((try? await history?.requests(since: since)) ?? []).filter { $0.time > since.addingTimeInterval(0.001) }
                return .json(["requests": newer])
            }
            return .json(["requests": await requests(hours: hours)])
        case ("GET", ["usage"]):
            let hours = min(24 * 90, max(0.05, Double(req.query["hours"] ?? "24") ?? 24))
            let buckets = min(400, max(1, Int(req.query["buckets"] ?? "48") ?? 48))
            func set(_ k: String) -> Set<String>? {
                req.query[k].map { Set($0.split(separator: ",").map { String($0).removingPercentEncoding ?? String($0) }) }
            }
            // Seconds since 1970; "hours" back from now without them.
            func moment(_ k: String) -> Date? { req.query[k].flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 && $0 < 1e11 ? Date(timeIntervalSince1970: $0) : nil } }
            return .json(await usage(hours: hours, buckets: buckets, models: set("models"), tools: set("tools"),
                                     since: moment("since"), until: moment("until")))
        case ("GET", ["settings"]):
            return .json(settings())
        case ("PUT", ["settings"]):
            guard let s = try? GhostJSON.decoder().decode(GhostSettings.self, from: req.body) else {
                return .error(400, "Expected {\"idle_unload_minutes\": N}")
            }
            do { return .json(try await update(s)) } catch { return .error(400, error.localizedDescription) }
        case ("GET", ["benchmarks"]):
            return .json(["benchmarks": benchmarks])
        case ("GET", ["jobs"]):
            return .json(["jobs": await jobs.snapshot()])
        case ("POST", let p) where p.count == 3 && p[0] == "jobs" && p[2] == "cancel":
            return await jobs.cancel(p[1]) ? .json(["ok": true] as JSONValue) : .error(404, "No running job \(p[1])")
        case ("POST", let p) where p.count == 3 && p[0] == "downloads" && ["pause", "resume", "move"].contains(p[2]):
            let ok: Bool
            switch p[2] {
            case "pause": ok = await pauseDownload(p[1])
            case "resume": ok = await resumeDownload(p[1])
            default:
                struct MoveBody: Decodable { var position: Int }
                guard let m = try? GhostJSON.decoder().decode(MoveBody.self, from: req.body) else { return .error(400, "Expected {\"position\": N}") }
                ok = await moveDownload(p[1], to: m.position)
            }
            return ok ? .json(["ok": true] as JSONValue) : .error(404, "No queued download \(p[1]) that can do that")
        case ("GET", ["hub", "readme"]):
            guard let repo = req.query["repo"], Self.validRepo(repo) else { return .error(400, "Give a repository with ?repo=OWNER/NAME") }
            return .json(["summary": .string(await Hub.readmeSummary(repo: repo, base: hubBase))] as JSONValue)
        case ("GET", let p) where p.count == 2 && p[0] == "jobs":
            let job = req.query["wait"] == "1" ? await jobs.wait(for: p[1]) : await jobs.get(p[1])
            return job.map { .json($0) } ?? .error(404, "Unknown job")
        case ("GET", let p) where p.count == 3 && p[0] == "engines" && p[2] == "logs":
            guard await engines.adapter(p[1]) != nil else { return .error(404, "Unknown engine") }
            let lines = min(2000, max(1, Int(req.query["lines"] ?? "200") ?? 200))
            let log = await engines.logs(engineID: p[1], lines: lines)
            return .json(["log": log])
        case ("GET", ["custom-engines", "find"]):
            do { return .json(try await EngineLink.find(req.query["link"] ?? "", api: gitHub)) } catch { return .error(409, error.localizedDescription) }
        case ("POST", ["custom-engines", "fetch"]):
            guard let b = try? GhostJSON.decoder().decode(FetchBody.self, from: req.body) else { return .error(400, "Expected {\"link\": \"…\", \"file\": \"…\"}") }
            do { return .json(try await fetchEngine(b), status: 202) } catch { return .error(409, error.localizedDescription) }
        case ("GET", ["custom-engines", "test"]):
            return await tester.latest.map { .json($0) } ?? .error(404, "No engine has been tested yet")
        case ("POST", ["custom-engines", "test", "stop"]):
            await tester.cancel()
            return .json(["ok": true] as JSONValue)
        case ("POST", ["custom-engines"]), ("POST", ["custom-engines", "test"]):
            guard let b = try? GhostJSON.decoder().decode(CustomBody.self, from: req.body) else { return .error(400, "Expected {\"engine\": {…}}") }
            do {
                if seg.count == 2 { return .json(try await saveCustomEngine(b.engine)) }
                return .json(try await testCustomEngine(b.engine, modelID: b.modelId ?? ""), status: 202)
            } catch { return .error(409, error.localizedDescription) }
        case ("POST", let p) where p.count == 3 && p[0] == "custom-engines" && p[2] == "remove":
            do { try await removeCustomEngine(p[1]); return .json(["ok": true] as JSONValue) } catch { return .error(409, error.localizedDescription) }
        case ("POST", let p) where p.count == 3 && p[0] == "engines":
            return await engineAction(engineID: p[1], action: p[2], body: req.body)
        case ("GET", ["events"]):
            return .init(status: 200, body: .events(eventStream()))
        default:
            return .error(404, "Not found")
        }
    }

    // MARK: - engines the person added

    private struct CustomBody: Decodable { var engine: CustomEngine; var modelId: String? }

    /// Saves an engine the person described: a new one (no id yet) or a change to one that isn't running.
    public func saveCustomEngine(_ e: CustomEngine) async throws -> CustomEngine {
        config = GhostConfig.load(from: stateDirectory)   // the app may have saved a folder since
        var all = config.customEngines ?? []
        if !e.id.isEmpty, !all.contains(where: { $0.id == e.id }) { throw EngineError.unknownEngine(e.name) }
        var ready = e.ready(besides: all, taken: Set(engines.adapters.map(\.id)))
        if let why = ready.problem { throw EngineError.requestFailed(why) }
        try await refuseOwnAddress(ready)
        if all.contains(where: { $0.id != ready.id && $0.name.lowercased() == ready.name.lowercased() }) || engines.adapters.contains(where: { $0.id != ready.id && $0.displayName.lowercased() == ready.name.lowercased() }) {
            throw EngineError.requestFailed("Another engine is already called \(ready.name).")
        }
        if ready.isServer {
            if let i = all.firstIndex(where: { $0.id == ready.id }) { all[i] = ready } else { all.append(ready) }
            try await setCustomEngines(all)
            return ready
        }
        try await refuseWhileRunning(ready.id, "Stop \(ready.name) before changing it.")
        let old = all.first { $0.id == ready.id }
        if engineFolder.keeps(ready) { ready.copied = true }
        else if ready.copied == true { ready.program = try engineFolder.keep(ready.program, id: ready.id, trash: trashMover) }
        else if let old, engineFolder.keeps(old) { try engineFolder.discard(old.id, trash: trashMover) }
        // A download has no permission to run until it is given it.
        if access(ready.program, X_OK) != 0 { _ = chmod(ready.program, 0o755) }
        if let i = all.firstIndex(where: { $0.id == ready.id }) { all[i] = ready } else { all.append(ready) }
        try await setCustomEngines(all)
        return ready
    }

    /// Forgets an engine the person added. A copy Ghost State kept goes to the Trash; any other program stays where it is.
    public func removeCustomEngine(_ id: String) async throws {
        config = GhostConfig.load(from: stateDirectory)
        guard let all = config.customEngines, let e = all.first(where: { $0.id == id }) else { throw EngineError.unknownEngine(id) }
        if !e.isServer { try await refuseWhileRunning(id, "Stop \(e.name) before removing it.") }
        if engineFolder.keeps(e) { try engineFolder.discard(id, trash: trashMover) }
        config.routerEngines = config.routerEngines?.filter { $0.value != id }
        try await setCustomEngines(all.filter { $0.id != id })
    }

    /// Connecting to Ghost State itself would send a request round in circles; an engine it runs is already here.
    private func refuseOwnAddress(_ e: CustomEngine) async throws {
        guard e.isServer else { return }
        if [config.port, routerListening ?? config.routerPort ?? ModelRouter.defaultPort].contains(e.port) {
            throw EngineError.requestFailed("Port \(e.port) is Ghost State's own address. Give the other server's.")
        }
        if let run = await engines.currentRuns().first(where: { $0.port == e.port && !$0.modelPath.hasPrefix(ModelRecord.servedScheme) }) {
            throw EngineError.requestFailed("That is \(engines.adapters.first { $0.id == EngineCopy.base(run.engineID) }?.displayName ?? run.engineID), which Ghost State already runs.")
        }
    }

    private func refuseWhileRunning(_ id: String, _ why: String) async throws {
        if let s = await engines.states().first(where: { $0.id == id }), s.run != nil || s.status == .starting || s.status == .stopping { throw EngineError.requestFailed(why) }
    }

    private func setCustomEngines(_ all: [CustomEngine]) async throws {
        config.customEngines = all.isEmpty ? nil : all
        try config.save(to: stateDirectory)
        await engines.setCustom(all)
        _ = await modelList(refresh: true)
    }

    private struct FetchBody: Decodable { var link: String; var file: String }

    /// Downloads one of a project's files for this Mac and describes the engine from it, as a job. The file is
    /// looked up again by name, so only what the project itself publishes is ever fetched.
    private func fetchEngine(_ b: FetchBody) async throws -> JobRecord {
        let found = try await EngineLink.find(b.link, api: gitHub)
        guard let file = found.files.first(where: { $0.name == b.file }) else { throw EngineError.requestFailed("\(found.repo) no longer publishes \(b.file).") }
        let known = await modelList().filter { $0.format == .gguf }.map(\.architecture), folder = engineFolder.downloads(found.repo), gitHub = gitHub
        return try await jobs.submit(kind: "engine-download", label: "Download \(file.name)", group: "engine-download") {
            async let readme = EngineLink.readme(found.repo, api: gitHub)
            let program = try await EngineLink.fetch(file, project: String(found.repo.split(separator: "/")[1]), into: folder)
            let h = EngineHints.read(program: program, readme: await readme, known: known)
            var e = CustomEngine(name: String(found.repo.split(separator: "/")[1]), program: program, arguments: h.arguments, formats: h.formats, kinds: h.kinds, copied: true)
            e.source = found.repo; e.release = found.tag
            return try JSONValue.from(e)
        }
    }

    private func testCustomEngine(_ e: CustomEngine, modelID: String) async throws -> EngineTest {
        let ready = e.ready(besides: config.customEngines ?? [], taken: [])
        if let why = ready.problem { throw EngineError.requestFailed(why) }
        try await refuseOwnAddress(ready)
        let listed = await modelList().first { $0.id == modelID }
        guard let model = ready.servedModel ?? listed else { throw EngineError.unknownModel(modelID) }
        await tester.cancel()   // before its copy is replaced
        let copy = ready.copied == true && !engineFolder.keeps(ready) ? try engineFolder.prepare(ready.program) : nil
        return await tester.begin(ready, copy: copy, model: model, available: Int64(memoryNow().availableBytes))
    }

    /// Where the one-file copy of a model goes: Ghost State's own models folder, never another app's.
    nonisolated func joinedPath(for model: ModelRecord, in roots: ScanRoots) -> String {
        let dir = roots.ghostStateModels ?? GhostPaths.modelsDirectory
        let name = model.parts.isEmpty ? model.name + "-merged" : model.name
        return dir + "/" + name.replacingOccurrences(of: "/", with: "--") + ".gguf"
    }

    /// Joins a model's parts (engram table or shards) into one file, as a job with progress.
    private func joinModel(id: String) async -> HTTPResponse {
        guard let model = await modelList().first(where: { $0.id == id }) else { return .error(404, "Unknown model") }
        let inputs = (model.companions.engram.map { [$0] } ?? []) + model.parts
        guard model.format == .gguf, !inputs.isEmpty else {
            return .error(409, "\(model.name) is already a single file.")
        }
        let output = joinedPath(for: model, in: scanRoots())
        if FileManager.default.fileExists(atPath: output) { return .error(409, "A joined copy already exists: \(output)") }
        let plan: GGUFMerge.Plan
        do { plan = try GGUFMerge.plan(main: model.path, parts: inputs, output: output) }
        catch { return .error(409, error.localizedDescription) }
        do {
            let job = try await jobs.submit(kind: "join", label: "Make one-file copy of \(model.name)", group: "library") { [weak self] report in
                let result = try await Task.detached(priority: .utility) {
                    try GGUFMerge.merge(main: model.path, parts: inputs, output: output, progress: report)
                }.value
                _ = await self?.modelList(refresh: true)
                var v = try JSONValue.from(result, ok: true)
                if case .object(var o) = v { o["planned_bytes"] = .number(Double(plan.outputBytes)); v = .object(o) }
                return v
            }
            return .json(job, status: 202)
        } catch {
            return .error(409, "Another library operation is already in progress")
        }
    }

    static func validRepo(_ repo: String) -> Bool {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { p in !p.isEmpty && p != "." && p != ".." &&
            p.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) } }
    }

    /// What each repository's download takes, for Discover's list (see HubSizesReader).
    func hubSizes(repos: [String]) async -> [String: HubSize] {
        let mem = SystemStats.memory()
        let freed = await engines.states().compactMap(\.footprintBytes).reduce(Int64(0)) { $0 + Int64($1) }
        return await sizes.variants(of: repos).compactMapValues { variants in
            HubSize(variants.map { v in
                let named = named(v)
                return HubChoice(variant: v, fit: HubChoice.judge(v, memory: mem, freedByStopping: freed, kind: v.format == "mflux" ? .image : v.format == "whisper" ? .speech : .text), downloaded: false,
                                 unsupported: v.format == Hub.wholeFormat ? "" : named.why, onlyEngine: named.only)
            })
        }
    }

    /// What a download's file names alone say of what runs it, for when its headers have not been read.
    private func named(_ v: HubVariant) -> (only: String?, why: String?) {
        switch v.files.lazy.compactMap({ GGUFHeader.puliName($0.path) }).first {
        case .loyal: engines.adapters.contains { $0.id == PuliAdapter.engineID } ? (PuliAdapter.engineID, nil) : (nil, GGUFHeader.customQuantReason([144]))
        case .other: (nil, "This file's name says it is in the PULI_T1 format, which no engine here is known to read. Loyal AI's own TQ1_G file is the small version to look for.")
        case nil: (nil, nil)
        }
    }

    /// A repository's download choices, each with a fit estimate for this Mac right now.
    public func hubVariants(repo: String, check: Bool = true) async throws -> [HubChoice] {
        let files = try await Hub.files(repo: repo, base: hubBase)
        let mem = SystemStats.memory()
        let freed = await engines.states().compactMap(\.footprintBytes).reduce(Int64(0)) { $0 + Int64($1) }
        let dest = Hub.destination(repo: repo, root: scanRoots().ghostStateModels ?? GhostPaths.modelsDirectory)
        let variants = Hub.variants(from: files, repo: repo)
        // Read each GGUF choice's header (a few MB each, all at once) to learn whether anything can run it.
        let token = Hub.storedToken()
        var typesByVariant: [String: [Int]] = [:]
        await withTaskGroup(of: (String, [Int]?).self) { group in
            for v in variants where v.format == nil && check {
                // Every shard has its own header, and a fork's type can sit in any of them.
                let ggufs = v.files.filter { $0.path.lowercased().hasSuffix(".gguf") && !($0.path as NSString).lastPathComponent.lowercased().hasPrefix("mmproj") }
                guard !ggufs.isEmpty else { continue }
                group.addTask {
                    var all = Set<Int>(), read = true
                    for (i, file) in ggufs.prefix(12).enumerated() {
                        // The first file carries the tokenizer (a few MB more); the rest are tensor lists only.
                        // A small read first; a longer one only when the header was longer than that.
                        let sizes = i == 0 ? [6 << 20, 24 << 20] : [2 << 20, 8 << 20]
                        var found: [Int]?
                        for bytes in sizes {
                            found = await Hub.probeTensorTypes(repo: repo, file: file, base: self.hubBase, token: token, bytes: bytes)
                            if found != nil { break }
                        }
                        guard let types = found else { read = false; continue }
                        all.formUnion(types)
                    }
                    return (v.name, read || !all.isEmpty ? all.sorted() : nil)
                }
            }
            for await (name, types) in group { typesByVariant[name] = types }
        }
        func here(_ id: String) -> Bool { engines.adapters.first { $0.id == id }?.detect().installed ?? false }
        // An MLX model of a kind no MLX engine here loads is for its maker's own app.
        var mlxReason: String?
        if check, variants.contains(where: { $0.format == "mlx" }), let m = try? await Hub.model(repo: repo, base: hubBase), !m.isAudio,
           let type = m.modelType, !MLXModelTypes.loads(type) { mlxReason = MLXModelTypes.reason(type) }
        // An image model in separate files: the others it needs, where they aren't here yet.
        let imageRoots = scanRoots()
        let folders = [imageRoots.ghostStateModels ?? GhostPaths.modelsDirectory] + imageRoots.localDirectories + imageRoots.comfyUIModels
        let imageSet = variants.contains { $0.format == nil } ? ImageModelSet.of(repo: repo) : nil
        let missing = imageSet.map { set in set.partsToGet(in: folders).map { HubChoice.Extra(role: $0.role.label, repo: $0.file.repo, path: $0.file.path, bytes: $0.file.bytes) } }
        let elsewhere = Set(await modelList().filter { $0.sourceKind == .huggingface && $0.format == .safetensors }.map { $0.source.lowercased() })
        let isImage = imageSet != nil || variants.contains { $0.format == "mflux" }
        return variants.map { v in
            // Judged with every part, here already or not: all are held in memory.
            let fit = HubChoice.judge(v, memory: mem, freedByStopping: freed, kind: isImage ? .image : v.format == "whisper" ? .speech : .text, extraBytes: imageSet?.parts.reduce(0) { $0 + $1.file.bytes } ?? 0)
            // A model that is a whole repository may already be here from another tool (the Hugging Face cache).
            let have = v.files.allSatisfy { Files.size(atPath: v.directory(in: dest) + "/" + Hub.localPath($0.path)) == $0.size }
                || (v.format != nil && v.format != "whisper" && elsewhere.contains("https://huggingface.co/\(repo)".lowercased()))
            // A header that could not be read, or shows nothing unusual, does not overrule a name that does.
            let named = named(v)
            let types = typesByVariant[v.name] ?? []
            if types.isEmpty, let only = named.only { return HubChoice(variant: v, fit: fit, downloaded: have, needsEngine: here(only) ? nil : only, onlyEngine: only) }
            let refused = GGUFHeader.stockRefuses(types)
            // In a format one engine reads: PrismML's own, Loyal 6GB's or Puli's (install it if it is not here yet).
            let only = LoyalAdapter.reads(types) ? LoyalAdapter.engineID : PuliAdapter.reads(types) ? PuliAdapter.engineID
                : !refused.isEmpty && refused.allSatisfy { GGUFHeader.prismMLTypes[$0] != nil } && types.allSatisfy { GGUFHeader.prismMLTypes[$0] != nil || $0 < 142 } ? "prismml" : nil
            if let only, engines.adapters.contains(where: { $0.id == only }) {
                return HubChoice(variant: v, fit: fit, downloaded: have, needsEngine: here(only) ? nil : only, onlyEngine: only)
            }
            if isImage {
                var c = HubChoice(variant: v, fit: fit, downloaded: have)
                c.alsoNeeds = missing?.isEmpty == false ? missing : nil
                return c
            }
            var why = v.format == "mlx" ? mlxReason : GGUFHeader.customQuantReason(types) ?? named.why
            // The small one won't run and the ones that do are far bigger: say why, where they are side by side.
            if v.format == nil, let reason = why, variants.contains(where: { $0.name != v.name && $0.totalBytes > v.totalBytes && typesByVariant[$0.name] == [] }) {
                why = reason + " The bigger sizes here are ordinary files: unpacking the model for ordinary engines is what makes them bigger."
            }
            return HubChoice(variant: v, fit: fit, downloaded: have, unsupported: why)
        }
    }

    /// A GGUF `variant` by name, or named `files` (an app recipe's checkpoint, any format).
    private struct DownloadBody: Codable { var repo: String; var variant: String?; var files: [String]?; var startWhenDone: Bool? }

    /// The download queue as it stands, saved to downloads.json whenever it changes, so a helper that
    /// stops (an update, a restart, a crash) does not drop it: the next helper queues the same downloads
    /// again, in the same order, and each resumes from what had arrived (LIFE-02).
    private struct SavedDownload: Codable { var body: DownloadBody; var paused: Bool? }
    private var savedDownloads: [String: DownloadBody] = [:]     // job id → what was asked
    private var downloadsFile: URL { stateDirectory.appendingPathComponent("downloads.json") }

    private func saveDownloadQueue() {
        let paused = pausedDownloads.get()
        let list = downloadOrder.compactMap { id in savedDownloads[id].map { SavedDownload(body: $0, paused: paused.contains(id) ? true : nil) } }
            + unresumedDownloads
        if list.isEmpty { try? FileManager.default.removeItem(at: downloadsFile); return }
        if let data = try? GhostJSON.encoder(pretty: true).encode(list) { try? data.write(to: downloadsFile, options: .atomic) }
    }

    /// Queues again the downloads a previous helper had not finished. One that can no longer be found
    /// (the repository or file is gone) is dropped; one that cannot be looked up now (offline) is kept for next time.
    private func resumeSavedDownloads() async {
        guard let data = try? Data(contentsOf: downloadsFile),
              let list = try? GhostJSON.decoder().decode([SavedDownload].self, from: data), !list.isEmpty else { return }
        var keep: [SavedDownload] = []
        for item in list {
            guard let body = try? GhostJSON.encoder().encode(item.body) else { continue }
            let resp = await hubDownload(body: body)
            if resp.status == 202, case .data(let d) = resp.body, let job = try? GhostJSON.decoder().decode(JobRecord.self, from: d) {
                // Marked straight away: the job joins the queue a moment later, and a paused one never takes a slot.
                if item.paused == true { pausedDownloads.update { $0.insert(job.id) } }
            } else if resp.status >= 500 {
                keep.append(item)
            }
        }
        // Not queued now, but kept on disk with the rest for the next helper.
        if !keep.isEmpty { unresumedDownloads = keep }
        saveDownloadQueue()
    }
    private var unresumedDownloads: [SavedDownload] = []

    /// Downloads run one at a time, in `downloadOrder`; paused ones keep their place but are skipped.
    private var downloadOrder: [String] = []
    private var activeDownload: String?
    private let pausedDownloads = LockedBox<Set<String>>([])

    private func acquireDownloadSlot(_ id: String) async throws {
        while !(activeDownload == nil && downloadOrder.first(where: { !pausedDownloads.get().contains($0) }) == id) {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        activeDownload = id
        downloadOrder.removeAll { $0 == id }
        downloadOrder.insert(id, at: 0)
        await publishQueue()
    }
    private func releaseDownloadSlot(_ id: String) async {
        if activeDownload == id { activeDownload = nil }
        await publishQueue()
    }
    private func leaveDownloadQueue(_ id: String) async {
        if activeDownload == id { activeDownload = nil }
        downloadOrder.removeAll { $0 == id }
        savedDownloads[id] = nil
        pausedDownloads.update { $0.remove(id) }
        await publishQueue()
    }
    private func publishQueue() async {
        let paused = pausedDownloads.get()
        for (i, id) in downloadOrder.enumerated() { await jobs.setQueue(id, position: i, paused: paused.contains(id)) }
        saveDownloadQueue()
    }

    /// Pauses a queued or downloading item; it keeps its place and what has arrived so far.
    public func pauseDownload(_ id: String) async -> Bool {
        guard downloadOrder.contains(id) else { return false }
        pausedDownloads.update { $0.insert(id) }
        await publishQueue()
        return true
    }
    public func resumeDownload(_ id: String) async -> Bool {
        guard downloadOrder.contains(id) else { return false }
        pausedDownloads.update { $0.remove(id) }
        await publishQueue()
        return true
    }
    /// Moves a waiting download to `position` in the queue. The one downloading now is not interrupted,
    /// so the earliest place a waiting download can take is just after it.
    public func moveDownload(_ id: String, to position: Int) async -> Bool {
        guard let from = downloadOrder.firstIndex(of: id), id != activeDownload else { return false }
        downloadOrder.remove(at: from)
        let floor = activeDownload == nil ? 0 : 1
        downloadOrder.insert(id, at: min(max(position, floor), downloadOrder.count))
        await publishQueue()
        return true
    }
    private func enqueueDownload(_ id: String) async {
        if !downloadOrder.contains(id) { downloadOrder.append(id) }
        await publishQueue()
    }

    private func hubDownload(body: Data) async -> HTTPResponse {
        guard let b = try? GhostJSON.decoder().decode(DownloadBody.self, from: body), Self.validRepo(b.repo), b.variant != nil || b.files?.isEmpty == false else {
            return .error(400, "Expected {\"repo\": \"OWNER/NAME\", \"variant\": \"…\"} or {\"repo\": …, \"files\": [\"…\"]}")
        }
        let files: [HubFile], title: String
        var chosen: HubVariant?
        if let variant = b.variant {
            let choices: [HubChoice]
            do { choices = try await hubVariants(repo: b.repo) } catch { return .error(502, error.localizedDescription) }
            guard let choice = choices.first(where: { $0.variant.name == variant }) else { return .error(404, "No \(variant) in \(b.repo)") }
            if let why = choice.unsupported { return .error(409, "\(variant) won't run here. \(why)") }
            files = choice.variant.files; title = choice.variant.name; chosen = choice.variant
        } else {
            let wanted = Set(b.files ?? [])
            let all: [HubFile]
            do { all = try await Hub.files(repo: b.repo, base: hubBase) } catch { return .error(502, error.localizedDescription) }
            files = all.filter { wanted.contains($0.path) }
            guard files.count == wanted.count else { return .error(404, "\(b.repo) has no \(wanted.subtracting(files.map(\.path)).sorted().joined(separator: ", "))") }
            title = (b.repo.split(separator: "/").last.map(String.init) ?? b.repo) + " " + files.map(\.path).joined(separator: ", ")
        }
        let modelFolder = Hub.destination(repo: b.repo, root: scanRoots().ghostStateModels ?? GhostPaths.modelsDirectory)
        let dest = chosen?.directory(in: modelFolder) ?? modelFolder
        let label = "Download \(title)"
        if await jobs.snapshot().contains(where: { $0.status == .running && $0.label == label }) {
            return .error(409, "\(title) is already downloading or queued")
        }
        let base = hubBase, jobs = self.jobs, startAfter = b.startWhenDone == true
        let idBox = LockedBox<String>("")
        do {
            let job = try await jobs.submit(kind: "download", label: label) { [weak self] report in
                guard let self else { throw CancellationError() }
                var found = idBox.get()
                for _ in 0..<200 where found.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000); found = idBox.get() }   // set just after submit returns
                let id = found
                await self.enqueueDownload(id)
                let paused = self.pausedDownloads
                var paths: [String] = []
                while true {
                    do {
                        await jobs.setWaiting(id, true)
                        try await self.acquireDownloadSlot(id)
                        await jobs.setWaiting(id, false)
                        paths = try await Hub.download(repo: b.repo, files: files, to: dest, base: base,
                                                       progress: { done, total in report(total > 0 ? Double(done) / Double(total) : 0) },
                                                       isCancelled: { Task.isCancelled || paused.get().contains(id) })
                        break
                    } catch HubError.cancelled where !Task.isCancelled && paused.get().contains(id) {
                        await self.releaseDownloadSlot(id)   // paused mid-download: wait to be resumed, then carry on from the partial file
                    } catch {
                        await self.leaveDownloadQueue(id)
                        throw error
                    }
                }
                await self.leaveDownloadQueue(id)
                let models = await self.modelList(refresh: true)
                var started: JSONValue = .null
                if startAfter, let main = paths.first(where: { !($0 as NSString).lastPathComponent.lowercased().hasPrefix("mmproj") }),
                   let model = models.first(where: { $0.path == main || $0.parts.contains(main) }) {
                    if let run = try? await self.ensureRunning(model) { started = .string(run.modelName) }
                }
                return ["ok": true, "paths": .array(paths.map { .string($0) }), "started": started]
            }
            savedDownloads[job.id] = b      // before the job reads its id and joins the queue, which saves it
            idBox.set(job.id)
            // The other files an image model needs come with it, each its own line in the queue.
            if chosen != nil, chosen?.format == nil, let set = ImageModelSet.of(repo: b.repo) {
                let roots = scanRoots()
                let folders = [roots.ghostStateModels ?? GhostPaths.modelsDirectory] + roots.localDirectories + roots.comfyUIModels
                for part in set.partsToGet(in: folders) {
                    let more = DownloadBody(repo: part.file.repo, variant: nil, files: [part.file.path], startWhenDone: nil)
                    if let data = try? GhostJSON.encoder().encode(more) { _ = await hubDownload(body: data) }   // refused when it is already on its way
                }
            }
            return .json(job, status: 202)
        } catch {
            return .error(409, error.localizedDescription)
        }
    }

    private struct TrashBody: Decodable { var confirmName: String }
    private struct StartBody: Decodable { var modelId: String; var options: LaunchOptions? }

    private func engineAction(engineID: String, action: String, body: Data) async -> HTTPResponse {
        guard let adapter = await engines.adapter(engineID) else { return .error(404, "Unknown engine") }
        let engines = self.engines
        do {
            let job: JobRecord
            switch action {
            case "start":
                guard let b = try? GhostJSON.decoder().decode(StartBody.self, from: body) else {
                    return .error(400, "Expected {\"model_id\": \"…\"}")
                }
                var found = await modelList().first(where: { $0.id == b.modelId })
                if found == nil { found = await modelList(refresh: true).first(where: { $0.id == b.modelId }) }
                guard let model = found else {
                    return .error(404, EngineError.unknownModel(b.modelId).localizedDescription)
                }
                routerSetbacks[model.id] = nil   // a start by hand always tries now, and the router may again after it
                if case .incompatible(let why) = adapter.compatibility(with: model) { return .error(409, why) }
                var options = b.options ?? LaunchOptions()
                if let draftID = options.draftModelID {
                    let all = await modelList()
                    guard model.companions.draftIDs.contains(draftID), let draft = all.first(where: { $0.id == draftID }),
                          adapter.acceptsDraft(draft) else {
                        return .error(409, "That draft model does not fit \(model.name) on \(adapter.displayName).")
                    }
                    options.draftModelPath = draft.path
                }
                let launch = options
                job = try await jobs.submit(kind: "start", label: "Start \(model.name) on \(adapter.displayName)", group: "engine-control") { [weak self] in
                    guard let self else { throw CancellationError() }
                    do {
                        let outcome = try await self.startFetchingDraft(engineID: engineID, model: model, options: launch)
                        return try JSONValue.from(outcome, ok: true)
                    } catch let e as EngineError { throw StartFailure(underlying: e, engineID: engineID, modelID: model.id) }
                }
            case "stop":
                // Stop while it starts: cancel the start (it ends the engine), rather than refuse.
                if await engines.isStarting(engineID), let starting = await jobs.running(group: "engine-control"), starting.kind == "start" {
                    await jobs.cancel(starting.id)
                    return .json(starting, status: 202)
                }
                // Nothing to stop: say so, but it is no failure to keep in Activity.
                if let e = await engines.states().first(where: { $0.id == engineID }), e.run == nil, e.status == .stopped {
                    return .error(409, EngineError.notRunning(adapter.displayName).localizedDescription)
                }
                job = try await jobs.submit(kind: "stop", label: "Stop \(adapter.displayName)", group: "engine-control") {
                    try JSONValue.from(try await engines.stop(engineID: engineID), ok: true)
                }
            case "benchmark":
                job = try await jobs.submit(kind: "benchmark", label: "Benchmark \(adapter.displayName)", group: "bench") { [weak self] in
                    let result = try await engines.benchmark(engineID: engineID)
                    await self?.record(result)
                    return try JSONValue.from(result, ok: true)
                }
            case "update":
                guard EngineUpdates.command(for: adapter) != nil || adapter.install?.method == .release else { return .error(409, "\(adapter.displayName) updates itself.") }
                job = try await jobs.submit(kind: "update", label: "Update \(adapter.displayName)", group: "install") { [weak self] in
                    try await engines.update(engineID: engineID)
                    let v = await EngineUpdates.check(adapter)
                    await self?.rememberVersion(v)
                    _ = await self?.modelList(refresh: true)
                    return ["ok": true, "version": .string(v.installed ?? "")]
                }
            case "install":
                guard adapter.install?.command != nil || adapter.install?.method == .recipe || adapter.install?.method == .release else {
                    return .error(409, "\(adapter.displayName) is installed from its website: \(adapter.install?.url ?? "")")
                }
                job = try await jobs.submit(kind: "install", label: "Install \(adapter.displayName)", group: "install") { [weak self] in
                    let path = try await engines.install(engineID: engineID)
                    _ = await self?.modelList(refresh: true)   // newly runnable models
                    return ["ok": true, "executable_path": .string(path)]
                }
            default:
                return .error(404, "Unknown action")
            }
            return .json(job, status: 202)
        } catch let busy as JobGroupBusy {
            let what = busy.group == "bench" ? "benchmark" : busy.group == "install" ? "install" : "start or stop"
            return .error(409, "Another \(what) is already in progress")
        } catch {
            return .error(500, error.localizedDescription)
        }
    }

    /// The running models that make room for this one (see RunPlan).
    func modelsToStop(for model: ModelRecord, on engineID: String, options: LaunchOptions) async -> [RunPlan.Running] {
        let adapters = engines.adapters
        func alongside(_ id: String) -> Bool { adapters.first { $0.id == EngineCopy.base(id) }?.runsAlongside == true }
        guard let engine = adapters.first(where: { $0.id == engineID }) else { return [] }
        let config = currentConfig(), states = await engines.states()
        // Speech and embeddings load beside everything; a new model of theirs replaces their own only.
        if engine.runsAlongside {
            return states.compactMap { e in e.id == engineID ? e.run.map { RunPlan.Running(id: e.id, modelID: $0.modelID, modelName: $0.modelName, bytes: 0, lastUsed: Date()) } : nil }
        }
        let memory = memoryNow()
        let need = FitEstimate.estimate(model: model, contextTokens: options.contextTokens ?? LaunchDefaults.choose(for: model, config: config, benchmarks: []).contextTokens,
                                        options: options, memory: memory, freedByStopping: 0, measured: measurements, engineID: engineID, streamsWeights: engineID == "splash")
        let running = RunPlan.running(states, tuning: config.modelTuning, alongside: alongside)
        return RunPlan.stops(starting: model.id, on: engineID, copies: engine.runsSeveral ? EngineCopy.most : 1, needs: need.totalBytes, available: memory.room(beside: running),
                             running: running, keepSeveral: config.keepSeveral != false)
    }

    /// Models whose picture part an engine could not read, with the engine build that couldn't: a newer one gets another try.
    private var picturesUnread: Set<String> = []

    /// Starts a model for a tool's request. When the engine can't read its picture part, it starts without:
    /// nobody is there to press "Start without vision", and most requests are only text.
    private func startForRequest(engineID: String, model: ModelRecord, options asked: LaunchOptions) async throws -> EngineManager.StartOutcome {
        var options = asked
        let build = engines.adapters.first { $0.id == engineID }?.detect().executablePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } ?? ""
        let key = [model.id, engineID, build].joined(separator: "|")
        if picturesUnread.contains(key) { options.vision = false }
        do { return try await startFetchingDraft(engineID: engineID, model: model, options: options) }
        catch EngineError.exitedDuringStartup(let engine, let code, let log) {
            guard options.vision != false, EngineError.reason(log: log) == .visionPartUnsupported else {
                throw EngineError.exitedDuringStartup(engine: engine, code: code, log: log)
            }
            options.vision = false
            let outcome = try await startFetchingDraft(engineID: engineID, model: model, options: options)
            picturesUnread.insert(key)
            return outcome
        }
    }

    /// Starts a model, and when Splash stops because the model family's DFlash2 draft isn't on this
    /// Mac ("cannot resolve incoai/…-DFlash2"), downloads that draft into Ghost State's models
    /// folder (about 1 GB) and starts again with it. Splash only looks in the Hugging Face cache.
    func startFetchingDraft(engineID: String, model: ModelRecord, options asked: LaunchOptions) async throws -> EngineManager.StartOutcome {
        var options = asked
        let tuning = currentConfig().modelTuning?[model.id]
        if options.parallel == nil { options.parallel = tuning?.parallel }
        if options.drafting == nil { options.drafting = tuning?.drafting }
        do {
            return try await engines.start(engineID: engineID, model: model, options: options, stopping: await modelsToStop(for: model, on: engineID, options: options).map(\.id))
        } catch EngineError.exitedDuringStartup(let engine, let code, let log) where engineID == "splash" && options.draftModelPath == nil {
            guard let repo = Self.missingDraft(in: log), Self.validRepo(repo) else {
                throw EngineError.exitedDuringStartup(engine: engine, code: code, log: log)
            }
            let dest = Hub.destination(repo: repo, root: scanRoots().ghostStateModels ?? GhostPaths.modelsDirectory)
            if !Files.isFile(atPath: dest + "/config.json") {
                let files = try await Hub.files(repo: repo, base: hubBase).filter { f in
                    !f.path.contains("/") && (f.path == "config.json" || f.path.hasSuffix(".safetensors") || f.path.hasSuffix(".json"))
                }
                guard files.contains(where: { $0.path.hasSuffix(".safetensors") }) else {
                    throw EngineError.requestFailed("Splash needs the draft \(repo), and it has no weights to download.")
                }
                _ = try await Hub.download(repo: repo, files: files, to: dest, base: hubBase)
                _ = await modelList(refresh: true)
            }
            var retry = options
            retry.draftModelPath = dest
            return try await engines.start(engineID: engineID, model: model, options: retry, stopping: await modelsToStop(for: model, on: engineID, options: retry).map(\.id))
        }
    }

    /// The draft repository Splash says it could not find, from its startup log.
    public static func missingDraft(in log: String) -> String? {
        guard let r = log.range(of: #"cannot resolve ([A-Za-z0-9._-]+/[A-Za-z0-9._-]+-DFlash2?)"#, options: .regularExpression) else { return nil }
        return String(log[r].dropFirst("cannot resolve ".count))
    }

    /// Waits while another model (one that would be stopped) is answering requests.
    private func waitForAnswers(model: ModelRecord, engineID: String, options: LaunchOptions, tool: String) async throws {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        let started = Date()
        defer { waiting[id] = nil }
        while Date().timeIntervalSince(started) < switchPatience {
            var busy: (String, Int)?
            for run in await modelsToStop(for: model, on: engineID, options: options) where run.modelID != model.id {
                let n = await engines.inFlight(run.id)
                if n > 0 { busy = (run.modelName, n) }
            }
            guard let (busyModel, n) = busy else { return }
            waiting[id] = WaitingRequest(id: id, model: model.name, tool: tool, since: started, busyModel: busyModel, busyRequests: n)
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    // MARK: engine versions

    private var versions: [String: EngineVersion] = [:]
    func rememberVersion(_ v: EngineVersion) { versions[v.engineID] = v }

    /// Every engine's version, checked again when older than 6 hours (or with `refresh`).
    public func engineVersions(refresh: Bool = false) async -> [EngineVersion] {
        let adapters = engines.adapters
        let stale = adapters.filter { a in refresh || versions[a.id].map { Date().timeIntervalSince($0.checked) > 6 * 3600 } ?? true }
        await withTaskGroup(of: EngineVersion.self) { group in
            for a in stale { group.addTask { await EngineUpdates.check(a) } }
            for await v in group { versions[v.engineID] = v }
        }
        return adapters.compactMap { versions[$0.id] }
    }

    private func record(_ result: BenchmarkResult) {
        benchmarks.append(result)
        if benchmarks.count > 500 { benchmarks.removeFirst(benchmarks.count - 500) }
        if let data = try? GhostJSON.encoder().encode(benchmarks) {
            try? Files.writeAtomically(data, to: stateDirectory.appendingPathComponent("benchmarks.json"))
        }
    }

    /// The full state immediately, then every 2 seconds, as JSON server-sent events.
    nonisolated func eventStream(interval: Double = 2) -> AsyncStream<String> {
        AsyncStream { continuation in
            let task = Task { [weak self] in
                while !Task.isCancelled, let self {
                    let state = await self.state()
                    if let data = try? GhostJSON.encoder().encode(state) {
                        if case .terminated = continuation.yield(String(decoding: data, as: UTF8.self)) { break }
                    }
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1e9))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension JSONValue {
    /// Converts an Encodable value to JSON, optionally adding "ok".
    static func from<T: Encodable>(_ value: T, ok: Bool? = nil) throws -> JSONValue {
        var v = try GhostJSON.decoder().decode(JSONValue.self, from: GhostJSON.encoder().encode(value))
        if let ok, case .object(var o) = v { o["ok"] = .bool(ok); v = .object(o) }
        return v
    }
}

/// A failed start with the engine and model it was for, so the failed job can say why and offer a fix.
/// Its message is the engine error's own.
public struct StartFailure: LocalizedError, JobFailureCarrying {
    public let underlying: EngineError
    public let engineID: String
    public let modelID: String
    public init(underlying: EngineError, engineID: String, modelID: String) {
        self.underlying = underlying; self.engineID = engineID; self.modelID = modelID
    }
    public var errorDescription: String? { underlying.errorDescription }
    public var jobFailure: JobFailure? { underlying.failureReason.map { JobFailure(reason: $0, engineID: engineID, modelID: modelID) } }
}
