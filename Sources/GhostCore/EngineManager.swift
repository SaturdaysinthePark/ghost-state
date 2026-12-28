import Foundation

/// A model being served by an engine that Ghost State started.
public struct EngineRun: Codable, Sendable, Hashable {
    public var engineID: String
    public var modelID: String
    public var modelName: String
    public var modelPath: String
    public var port: Int
    public var servedModelName: String
    public var options: LaunchOptions
    public var pid: Int32
    public var startedAt: Date
    /// Bytes of model files the engine loaded (model, engram, vision projector, draft).
    public var weightsBytes: Int64? = nil
    /// False while the engine is still loading the model; nil or true once it answers.
    public var ready: Bool? = nil
    /// Where the engine's OpenAI API lives, when not at /v1 (Magnitude: /inference/v1).
    public var apiPath: String? = nil

    public init(engineID: String, modelID: String, modelName: String, modelPath: String, port: Int,
                servedModelName: String, options: LaunchOptions, pid: Int32, startedAt: Date) {
        self.engineID = engineID; self.modelID = modelID; self.modelName = modelName; self.modelPath = modelPath
        self.port = port; self.servedModelName = servedModelName; self.options = options; self.pid = pid; self.startedAt = startedAt
    }
    public var baseURL: String { "http://127.0.0.1:\(port)" + (apiPath ?? "/v1") }

    // Key names that survive the snake_case round trip ("modelID" would come back as "modelId").
    enum CodingKeys: String, CodingKey {
        case engineID = "engineId", modelID = "modelId"
        case modelName, modelPath, port, servedModelName, options, pid, startedAt, weightsBytes, ready, apiPath
    }
}

public enum EngineRunStatus: String, Codable, Sendable {
    /// Not running.
    case stopped
    case starting
    case running
    case stopping
    /// Something is listening on the engine's port, but Ghost State did not start it.
    case external
}

public struct EngineState: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var installed: Bool
    public var executablePath: String?
    public var status: EngineRunStatus
    public var run: EngineRun?
    /// Memory the engine uses: its weights plus its working memory (see `EngineMemory`).
    public var footprintBytes: UInt64?
    public var weightsBytes: UInt64?
    public var workingBytes: UInt64?
    /// How much of the model's files is in memory now, when measured. A mixture-of-experts model
    /// holds only the experts it has used, so this can be well under `weightsBytes` (the files).
    public var weightsInMemoryBytes: UInt64?
    /// Generation speed over the last few seconds, when the engine reports its counters.
    public var liveTokensPerSecond: Double?
    /// When the engine last worked on a request (or was started), when it reports counters.
    public var lastActive: Date?
    /// Whether this engine reports activity, so idle unloading can work for it.
    public var reportsActivity: Bool?
    /// Set when the last run ended on its own (crash or exit), with the reason.
    public var lastExit: String?
    /// How to install the engine when it is missing.
    public var install: InstallRecipe?
    public var api: EngineAPI
    /// Server engines (Ollama, LM Studio) load models on request instead of being launched per model.
    public var isService: Bool
    /// The engine's own page when it is a web app (ComfyUI), while running.
    public var webURL: String?
    /// How it was described, when the person added it.
    public var custom: CustomEngine?
    /// A server the person runs: Ghost State is connected to it, and can't stop it.
    public var isTheirs: Bool { custom?.isServer == true }
}

public struct BenchmarkResult: Codable, Sendable, Hashable {
    public var engineID: String
    public var modelID: String
    public var tokensPerSecond: Double
    public var tokens: Int
    public var seconds: Double
    public var date: Date
    /// Seconds until the first generated token arrived (reading the prompt, mostly).
    public var timeToFirstToken: Double?
    public var promptTokens: Int?
    /// How fast the prompt was read, from the time to first token.
    public var promptTokensPerSecond: Double?

    public init(engineID: String, modelID: String, tokensPerSecond: Double, tokens: Int, seconds: Double, date: Date,
                timeToFirstToken: Double? = nil, promptTokens: Int? = nil, promptTokensPerSecond: Double? = nil) {
        self.engineID = engineID; self.modelID = modelID; self.tokensPerSecond = tokensPerSecond
        self.tokens = tokens; self.seconds = seconds; self.date = date
        self.timeToFirstToken = timeToFirstToken; self.promptTokens = promptTokens; self.promptTokensPerSecond = promptTokensPerSecond
    }

    enum CodingKeys: String, CodingKey {
        case engineID = "engineId", modelID = "modelId"
        case tokensPerSecond, tokens, seconds, date, timeToFirstToken, promptTokens, promptTokensPerSecond
    }
}

/// Starts, stops and switches engines. Which running models make room for a new one is decided by
/// the caller (RunPlan); an engine that runs one model per process is started again for a second one.
public actor EngineManager {
    /// Every engine: Ghost State's own, then the ones the person added.
    public nonisolated var adapters: [any EngineAdapter] { list.get() }
    private let list: LockedBox<[any EngineAdapter]>
    private let supervisor: Supervisor
    private let runsFile: URL
    private var runs: [String: EngineRun] = [:]
    /// Engines launched but still loading their model. Saved with the runs, marked not ready, so
    /// a new helper (an app update mid-start) finishes the start instead of losing the engine.
    private var pending: [String: EngineRun] = [:]
    /// Each running engine's model files (real paths), to find their pages in its memory.
    private var weightFiles: [String: Set<String>] = [:]
    private var transitions: [String: EngineRunStatus] = [:]
    private var lastExit: [String: String] = [:]
    /// Live activity per engine, from the engine's own counters.
    private var activity: [String: Activity] = [:]
    struct Activity {
        var counters: LiveCounters
        var at: Date
        var tokensPerSecond: Double
        var lastActive: Date
    }

    /// Requests the model router is passing to each engine, and when the last one ended. Gives
    /// idle unloading something to go on for engines that do not report their own activity.
    private var routedInFlight: [String: Int] = [:]
    private var routedLast: [String: Date] = [:]

    /// Router requests the engine is answering right now.
    public func inFlight(_ engineID: String) -> Int { routedInFlight[engineID] ?? 0 }
    /// Router requests being answered right now, on every engine.
    public func totalInFlight() -> Int { routedInFlight.values.reduce(0, +) }

    public func routedRequest(engineID: String, started: Bool, now: Date = Date()) {
        routedInFlight[engineID, default: 0] += started ? 1 : -1
        if routedInFlight[engineID]! < 0 { routedInFlight[engineID] = 0 }
        routedLast[engineID] = now
    }

    /// Server engines whose server Ghost State started through the engine's own tool (LM Studio),
    /// so stopping the model also stops the server. A server the user started is left running.
    private var serversStartedHere: Set<String> = []
    private let healthInterval: UInt64

    public init(adapters: [any EngineAdapter], supervisor: Supervisor, stateDirectory: URL, healthInterval: Double = 0.5) {
        self.list = LockedBox(adapters)
        self.supervisor = supervisor
        self.runsFile = stateDirectory.appendingPathComponent("runs.json")
        self.healthInterval = UInt64(healthInterval * 1e9)
    }

    public static func standardAdapters() -> [any EngineAdapter] {
        [LlamaCppAdapter(), SplashAdapter(), PrismMLAdapter()] + (LoyalAdapter().offered ? [LoyalAdapter()] : []) + (PuliAdapter().offered ? [PuliAdapter()] : []) + [MLXAdapter(), OMLXAdapter(), RapidMLXAdapter(), MLXVLMAdapter(), OllamaAdapter(), LMStudioAdapter(), MagnitudeAdapter(), ComfyUIAdapter(), AppleOnDeviceAdapter(), MLXAudioAdapter(), LlamaCppEmbeddingsAdapter(), WhisperCppAdapter(), SDCppAdapter(), MFluxAdapter(), MuseInferenceAdapter()]
            + AppRecipes.all().map { AppRecipeAdapter(recipe: $0) }
    }

    /// Replaces the engines the person added.
    func setCustom(_ engines: [CustomEngine]) {
        let before = adapters.compactMap { ($0 as? CustomAdapter)?.engine }
        list.update { $0 = $0.filter { !($0 is CustomAdapter) } + engines.map { CustomAdapter($0) } }
        // A server that was removed, or now has another address or model, is looked at afresh.
        for e in before where e.isServer && !engines.contains(e) { runs[e.id] = nil; lookedAt[e.id] = nil; lastExit[e.id] = nil }
    }

    /// When each of the person's own servers last gave its list of models.
    private var lookedAt: [String: Date] = [:]

    /// The run of a server the person started, while it answers: found by asking it, since nothing here started it.
    /// It is asked again now and then, in case it was restarted with another model; one too busy to say keeps its run.
    private func connect(_ a: CustomAdapter) async -> EngineRun? {
        let e = a.engine
        guard let model = e.servedModel, let address = e.address.flatMap({ try? ServerAddress.read($0) }) else { return nil }
        guard Ports.isOpen(address.port) else { runs[e.id] = nil; lookedAt[e.id] = nil; lastExit[e.id] = nil; return nil }
        if let last = lookedAt[e.id], Date().timeIntervalSince(last) < 20 { return runs[e.id] }
        let look = await address.look(timeout: 2)
        guard (adapter(e.id) as? CustomAdapter)?.engine == e else { return nil }   // changed or removed meanwhile
        guard let offered = look.models else { return runs[e.id] }
        lookedAt[e.id] = Date()
        guard offered.contains(e.serves ?? "") else {
            runs[e.id] = nil
            lastExit[e.id] = "It no longer offers \(e.serves ?? "its model"). Press Edit, then Check, to choose one it has now."
            return nil
        }
        lastExit[e.id] = nil
        if runs[e.id] == nil {
            var run = EngineRun(engineID: e.id, modelID: model.id, modelName: model.name, modelPath: model.path, port: address.port,
                                servedModelName: e.serves ?? "", options: LaunchOptions(), pid: 0, startedAt: Date())
            if address.path != "/v1" { run.apiPath = address.path }
            runs[e.id] = run
        }
        return runs[e.id]
    }

    static func key(_ engineID: String) -> String { "engine.\(engineID)" }

    /// Re-adopts engines started before the helper restarted.
    public func restore() async {
        let adopted = Set(await supervisor.adoptPrevious().map(\.key))
        if let data = try? Data(contentsOf: runsFile),
           let saved = try? GhostJSON.decoder().decode([String: EngineRun].self, from: data) {
            // Process engines must still be running; server engines are checked against the server in `states`.
            runs = saved.filter { $0.value.ready != false && (adopted.contains(Self.key($0.key)) || adapter($0.key) is any ServiceEngineAdapter) }
            for (id, run) in runs { EngineKeys.set(adapter(id)?.requestKey, port: run.port) }
            // Still loading when the last helper went away: wait for it here, as the start would have.
            for (id, run) in saved where run.ready == false && adopted.contains(Self.key(id)) && adapter(id) != nil {
                pending[id] = run
                transitions[id] = .starting
                Task { await self.finishPendingStart(id) }
            }
        }
        // An engine process with no run at all (an older helper's) would hold memory nobody counts: stop it.
        let known = Set((Array(runs.keys) + Array(pending.keys)).map(Self.key))
        for key in adopted where key.hasPrefix("engine.") && !known.contains(key) {
            Task { _ = await self.supervisor.stop(key: key, grace: 5) }
        }
        save()
    }

    /// An engine by id, or another copy of one ("llamacpp-2").
    public func adapter(_ id: String) -> (any EngineAdapter)? {
        if let a = adapters.first(where: { $0.id == id }) { return a }
        let base = EngineCopy.base(id)
        guard base != id, let engine = adapters.first(where: { $0.id == base }), engine.runsSeveral, let n = Int(id.dropFirst(base.count + 1)) else { return nil }
        return EngineCopy(engine, number: n)
    }

    /// Engines that stopped on their own since the helper last asked (see `takeCrashes`).
    private var crashes: [EngineCrash] = []

    /// The crashes seen since the last call, once each: the helper records them in Activity.
    public func takeCrashes() -> [EngineCrash] { defer { crashes = [] }; return crashes }

    /// Waits for a launched engine to answer: ends it on cancellation, when it exits, or at `deadline`.
    private func waitUntilReady(_ a: any EngineAdapter, port: Int, deadline: Date) async throws {
        let key = Self.key(a.id)
        EngineKeys.set(a.requestKey, port: port)
        while true {
            // Stopped or cancelled while loading (a big model started by mistake): end the engine now.
            if Task.isCancelled {
                _ = await supervisor.stop(key: key, grace: 3)
                throw EngineError.startCancelled(engine: a.displayName)
            }
            if let code = await supervisor.exitCode(key) {
                let log = await supervisor.logTail(key, lines: 25)
                _ = await supervisor.stop(key: key, grace: 1)
                throw EngineError.exitedDuringStartup(engine: a.displayName, code: code, log: log)
            }
            do { if try await a.isReady(port: port) { return } } catch {
                let log = await supervisor.logTail(key, lines: 25)
                _ = await supervisor.stop(key: key, grace: 5)
                throw EngineError.loadFailed(engine: a.displayName, why: error.localizedDescription, log: log)
            }
            if Date() > deadline {
                let log = await supervisor.logTail(key, lines: 25)
                _ = await supervisor.stop(key: key, grace: 5)
                throw EngineError.startupTimedOut(engine: a.displayName, seconds: Int(a.startupTimeout), log: log)
            }
            try? await Task.sleep(nanoseconds: healthInterval)
        }
    }

    /// A start the previous helper left loading: wait for it, within its own time limit, then keep
    /// it as a run, or end it and say why.
    private func finishPendingStart(_ id: String) async {
        guard var run = pending[id], let a = adapter(id) else { return }
        defer { if transitions[id] == .starting { transitions[id] = nil } }
        do {
            try await waitUntilReady(a, port: run.port, deadline: run.startedAt.addingTimeInterval(a.startupTimeout))
            guard pending[id] != nil else { return }   // stopped meanwhile
            if let name = await a.runningModelName(port: run.port, modelName: run.modelName, modelPath: run.modelPath) { run.servedModelName = name }
            pending[id] = nil
            run.ready = nil
            run.startedAt = Date()
            weightFiles[id] = EngineMemory.files(of: run.modelPath)
            runs[id] = run
        } catch {
            guard pending[id] != nil else { return }   // stopped meanwhile: nothing to explain
            pending[id] = nil
            lastExit[id] = "\(run.modelName) did not finish starting: " + (error.localizedDescription.split(separator: "\n").first.map(String.init) ?? "")
        }
        save()
    }

    /// Whether `id` is starting a model right now.
    public func isStarting(_ id: String) -> Bool { transitions[id] == .starting }

    public func states() async -> [EngineState] {
        var out: [EngineState] = []
        // Other copies of an engine are listed after it, while they run.
        let copies = Set(runs.keys).union(pending.keys).union(transitions.keys)
        let listed = adapters.flatMap { a in [a] + (a.runsSeveral ? (2...EngineCopy.most).map { EngineCopy.id(a.id, $0) }.filter(copies.contains).compactMap(adapter) : []) }
        for a in listed {
            let install = a.detect()
            let key = Self.key(a.id)
            var run = runs[a.id]
            var status: EngineRunStatus = .stopped
            let mine = (a as? CustomAdapter).flatMap { $0.engine.isServer ? $0 : nil }
            if let mine {
                run = await connect(mine)
                status = run == nil ? .stopped : .running
            } else if let svc = a as? any ServiceEngineAdapter {
                if let r = run {
                    let loaded = Ports.isOpen(r.port) ? await svc.loadedModels(port: r.port) : []
                    if let loaded, !loaded.contains(r.servedModelName) {
                        lastExit[a.id] = "\(r.modelName) is no longer loaded in \(a.displayName)"
                        runs[a.id] = nil; run = nil; save()
                    } else {
                        status = .running
                    }
                }
            } else if let r = run {
                if let p = await supervisor.process(key), Processes.isSameProcess(pid: p.pid, startTime: p.startTime),
                   await supervisor.exitCode(key) == nil {
                    status = .running
                } else {
                    let crash = EngineCrash(engineID: a.id, engineName: a.displayName, modelID: r.modelID, modelName: r.modelName,
                                            code: await supervisor.exitCode(key), uptime: Date().timeIntervalSince(r.startedAt),
                                            log: await supervisor.logTail(key, lines: 25))
                    crashes.append(crash)
                    lastExit[a.id] = crash.summary
                    runs[a.id] = nil; run = nil; save()
                }
            }
            // Apple's small server is only ever Ghost State's own: one left behind is replaced at the next start.
            if status == .stopped, a.id != "apple", mine == nil, Ports.isOpen(run?.port ?? a.defaultPort) { status = .external }
            if let t = transitions[a.id] { status = t }
            let working = run.flatMap { r in r.pid > 0 ? Processes.footprintOfGroup(r.pid) : nil }
            // The model's files as they sit in memory: a folder model's files, else the files on the
            // engine's command line (model, engram table, projector, draft).
            let mapped = run.flatMap { r -> UInt64? in
                guard r.pid > 0, !r.modelPath.isEmpty else { return nil }
                return Processes.mappedResidentOfGroup(r.pid, files: weightFiles[a.id] ?? EngineMemory.files(of: r.modelPath))
            }
            let memory = EngineMemory.total(working: working, weights: run?.weightsBytes, mappedResident: mapped,
                                            memory: run == nil ? nil : SystemStats.memory())
            let footprint = memory
            let web = a.api == .webApp && status == .running ? run.map { "http://127.0.0.1:\($0.port)/" } : nil
            out.append(EngineState(id: a.id, name: a.displayName, installed: install.installed,
                                   executablePath: install.executablePath, status: status, run: run,
                                   footprintBytes: footprint,
                                   weightsBytes: run?.weightsBytes.map { UInt64(max(0, $0)) }, workingBytes: working,
                                   weightsInMemoryBytes: mapped,
                                   liveTokensPerSecond: run == nil ? nil : activity[a.id]?.tokensPerSecond,
                                   lastActive: run == nil ? nil : lastActive(a.id),
                                   reportsActivity: run == nil ? nil : activity[a.id] != nil || routedLast[a.id] != nil,
                                   lastExit: lastExit[a.id], install: a.install,
                                   api: a.api, isService: a is any ServiceEngineAdapter, webURL: web, custom: (a as? CustomAdapter)?.engine))
        }
        return out
    }

    public struct StartOutcome: Codable, Sendable, Hashable {
        public var run: EngineRun
        /// Names of models stopped to free memory.
        public var stopped: [String]
        /// The model this engine was running until now, when it had to let go of it for this start.
        public var replaced: String? = nil
        /// The page to open, for web app engines (ComfyUI).
        public var webURL: String?
    }

    /// Starts a model. `stopping`: the engines to stop first (see RunPlan); nil stops every other one.
    public func start(engineID wanted: String, model: ModelRecord, options: LaunchOptions = LaunchOptions(), stopping: [String]? = nil) async throws -> StartOutcome {
        guard let base = adapter(wanted) else { throw EngineError.unknownEngine(wanted) }
        // The copy of the engine to use: the one this model already has, else the first that is free or being freed.
        let taken = Set(runs.keys).union(pending.keys)
        let copies = base.runsSeveral && stopping != nil ? (1...EngineCopy.most).map { EngineCopy.id(wanted, $0) } : [wanted]
        let engineID = copies.first { runs[$0]?.modelID == model.id } ?? copies.first { !taken.contains($0) || stopping?.contains($0) == true } ?? wanted
        guard let a = adapter(engineID) else { throw EngineError.unknownEngine(engineID) }
        guard a.detect().installed else { throw EngineError.notInstalled(a.displayName) }
        if case .incompatible(let why) = a.compatibility(with: model) { throw EngineError.incompatible(why) }
        if let mine = a as? CustomAdapter, mine.engine.isServer {
            if let run = await connect(mine) { return StartOutcome(run: run, stopped: []) }
            throw EngineError.requestFailed(lastExit[engineID].map { "\(a.displayName): \($0)" }
                ?? "\(a.displayName) isn't answering at \(mine.engine.address ?? "its address"). Start it where you run it, then try again.")
        }

        transitions[engineID] = .starting
        defer { transitions[engineID] = nil }
        lastExit[engineID] = nil
        forgetActivity(engineID)

        // Free memory first: stop every engine Ghost State is running, including this one (model switch).
        // Engines that use none of that memory (Apple's model) neither stop others nor are stopped.
        var stopped: [String] = [], replaced: String?
        for otherID in taken where otherID == engineID || (stopping?.contains(otherID) ?? (!a.runsAlongside && adapter(otherID)?.runsAlongside != true)) {
            let name = runs[otherID]?.modelName ?? adapter(otherID)?.displayName ?? otherID
            _ = try await stop(engineID: otherID, keepTransition: otherID == engineID)
            if otherID != engineID { stopped.append(name) } else { replaced = name }
        }

        let port = options.port ?? a.defaultPort
        if let svc = a as? any ServiceEngineAdapter {
            let run = try await startService(svc, model: model, port: port, options: options)
            return StartOutcome(run: run, stopped: stopped, replaced: replaced)
        }
        if a.id == "apple", Ports.isOpen(port) { await PortOwner.endLeftover(port, program: "ghoststate-apple") }
        if Ports.isOpen(port) { throw EngineError.portInUse(port: port, by: PortOwner.describe(port)) }

        var spec = try a.launchSpec(for: model, port: port, options: options)
        spec.arguments += await guardArguments(a.browserGuard(port: port), for: spec)
        let key = Self.key(engineID)
        let proc = try await supervisor.launch(key: key, spec: spec)
        var run = EngineRun(engineID: engineID, modelID: model.id, modelName: model.name, modelPath: model.path,
                            port: port, servedModelName: a.servedModelName(for: model), options: options,
                            pid: proc.pid, startedAt: Date())
        run.weightsBytes = EngineMemory.weights(of: EngineMemory.asHeld(model, on: engineID), arguments: spec.arguments)
        if a.apiPath != "/v1" { run.apiPath = a.apiPath }
        run.ready = false
        pending[engineID] = run
        save()
        do { try await waitUntilReady(a, port: port, deadline: Date().addingTimeInterval(a.startupTimeout)) }
        catch { pending[engineID] = nil; save(); throw error }
        if let name = await a.runningModelName(port: port, modelName: model.name, modelPath: model.path) { run.servedModelName = name }
        pending[engineID] = nil
        run.ready = nil
        run.startedAt = Date()
        // Its files: the model's (a folder's, or the file), and any other file on its command line.
        weightFiles[engineID] = EngineMemory.files(of: model.path)
            .union(spec.arguments.filter { $0.hasPrefix("/") && Files.isFile(atPath: $0) }.map { Files.realPath($0) })
        runs[engineID] = run
        save()
        return StartOutcome(run: run, stopped: stopped, replaced: replaced, webURL: a.api == .webApp ? "http://127.0.0.1:\(port)/" : nil)
    }

    /// The engine's browser guard, when this version of it has the flag and the person hasn't set it.
    /// Its help is read once per copy of the program: MLX's takes about a second.
    private func guardArguments(_ guardArgs: [String], for spec: LaunchSpec) async -> [String] {
        guard let flag = guardArgs.first, !spec.arguments.contains(where: { $0 == flag || $0.hasPrefix(flag + "=") }) else { return [] }
        let copy = spec.executable + "|\(Files.modificationTime(atPath: Files.realPath(spec.executable)))"
        if engineHelp[copy] == nil {
            engineHelp[copy] = (try? await Exec.run(spec.executable, ["--help"], timeout: 15))?.output
        }
        return engineHelp[copy]?.contains(flag) == true ? guardArgs : []
    }
    private var engineHelp: [String: String] = [:]

    /// Server engines: use the running server or start one, then load the model into it.
    private func startService(_ svc: any ServiceEngineAdapter, model: ModelRecord, port: Int, options: LaunchOptions) async throws -> EngineRun {
        let key = Self.key(svc.id)
        var pid: Int32 = 0
        var launchedHere = false
        if await !svc.serverRunning(port: port) {
            if Ports.isOpen(port) { throw EngineError.portInUse(port: port, by: PortOwner.describe(port)) }
            if let spec = svc.serverLaunchSpec(port: port) {
                pid = try await supervisor.launch(key: key, spec: spec).pid
                launchedHere = true
            } else {
                try await svc.startServer(port: port)
                serversStartedHere.insert(svc.id)
            }
            let deadline = Date().addingTimeInterval(60)
            while await !svc.serverRunning(port: port) {
                if launchedHere, let code = await supervisor.exitCode(key) {
                    let log = await supervisor.logTail(key, lines: 25)
                    _ = await supervisor.stop(key: key, grace: 1)
                    throw EngineError.exitedDuringStartup(engine: svc.displayName, code: code, log: log)
                }
                if Date() > deadline {
                    let log = launchedHere ? await supervisor.logTail(key, lines: 25) : ""
                    if launchedHere { _ = await supervisor.stop(key: key, grace: 5) }
                    throw EngineError.startupTimedOut(engine: svc.displayName, seconds: 60, log: log)
                }
                try? await Task.sleep(nanoseconds: healthInterval)
            }
        } else if let p = await supervisor.process(key), await supervisor.exitCode(key) == nil {
            pid = p.pid   // our own server from an earlier start
        }
        do {
            try await svc.load(model, port: port, options: options)
            try Task.checkCancellation()
        } catch {
            if launchedHere { _ = await supervisor.stop(key: key, grace: 5) }
            if Task.isCancelled {
                // The engine's own server may still finish loading it: unload it, so a cancelled start
                // does not leave the model in memory (LIFE-03). Not tied to this (cancelled) task.
                let served = svc.servedModelName(for: model)
                if !launchedHere { await Task.detached { try? await svc.unload(servedName: served, port: port) }.value }
                throw EngineError.startCancelled(engine: svc.displayName)
            }
            throw error
        }
        var run = EngineRun(engineID: svc.id, modelID: model.id, modelName: model.name, modelPath: model.path,
                            port: port, servedModelName: svc.servedModelName(for: model), options: options,
                            pid: pid, startedAt: Date())
        run.weightsBytes = EngineMemory.heldWeights(model, engram: nil, projector: nil, draftBytes: 0)
        if svc.apiPath != "/v1" { run.apiPath = svc.apiPath }
        runs[svc.id] = run
        save()
        return run
    }

    @discardableResult
    public func stop(engineID: String) async throws -> StopResult {
        try await stop(engineID: engineID, keepTransition: false)
    }

    private func stop(engineID: String, keepTransition: Bool) async throws -> StopResult {
        guard let a = adapter(engineID) else { throw EngineError.unknownEngine(engineID) }
        if (a as? CustomAdapter)?.engine.isServer == true {
            throw EngineError.requestFailed("Ghost State didn't start \(a.displayName), so it can't stop it. Stop it where you started it.")
        }
        let tracked = await supervisor.process(Self.key(engineID)) != nil
        guard runs[engineID] != nil || pending[engineID] != nil || tracked else {
            throw EngineError.notRunning(adapter(engineID)?.displayName ?? engineID)
        }
        if !keepTransition { transitions[engineID] = .stopping }
        defer { if !keepTransition { transitions[engineID] = nil } }
        pending[engineID] = nil
        if let svc = adapter(engineID) as? any ServiceEngineAdapter, let run = runs[engineID] {
            // Unload the model; a server Ghost State started is stopped too, one the user runs is left alone.
            if Ports.isOpen(run.port) { try await svc.unload(servedName: run.servedModelName, port: run.port) }
            runs[engineID] = nil
            save()
            forgetActivity(engineID)
            if tracked { return await supervisor.stop(key: Self.key(engineID), grace: 15) }
            if !keepTransition, serversStartedHere.remove(engineID) != nil { try? await svc.stopServer(port: run.port) }
            return StopResult(stopped: true, forced: false)
        }
        let result = await supervisor.stop(key: Self.key(engineID), grace: 15)
        runs[engineID] = nil
        save()
        forgetActivity(engineID)
        return result
    }

    /// A run's activity is its own: an earlier run's last request (hours ago, perhaps) must not
    /// make a model just started by hand look idle. Requests still finishing keep their count.
    private func forgetActivity(_ engineID: String) {
        routedLast[engineID] = nil
        activity[engineID] = nil
    }

    /// When the engine was last busy on this run: its own counters or the router's last request,
    /// never earlier than the run's start. Nil when nothing reports activity for it.
    private func lastActive(_ id: String) -> Date? {
        guard let signal = [activity[id]?.lastActive, routedLast[id]].compactMap({ $0 }).max() else { return nil }
        return max(signal, runs[id]?.startedAt ?? signal)
    }

    public func benchmark(engineID: String, maxTokens: Int = 400) async throws -> BenchmarkResult {
        guard let run = runs[engineID] else { throw EngineError.notRunning(adapter(engineID)?.displayName ?? engineID) }
        if adapter(engineID)?.api == .webApp {
            throw EngineError.requestFailed("\(adapter(engineID)?.displayName ?? engineID) is a web app; speed is measured for language models only.")
        }
        if adapter(engineID)?.api == .images { throw EngineError.requestFailed("Speed is measured for language models only.") }
        let url = URL(string: run.baseURL + "/chat/completions")!
        // A realistic coding request: some code to read (prompt speed), then an answer (generation speed).
        let body: JSONValue = [
            "model": .string(run.servedModelName),
            "messages": [["role": "user", "content": .string(Self.benchmarkPrompt)]],
            "max_tokens": .number(Double(maxTokens)), "temperature": 0,
            "stream": true, "stream_options": ["include_usage": true],
        ]
        let t0 = Date()
        var status = 0, firstToken: Date?, chunks = 0, completion: Double?, prompt: Double?
        var plain = ""   // engines that ignore "stream" answer with one JSON body
        do {
            for try await line in HTTPClient.streamLines(url, json: body, timeout: 600) {
                if line.hasPrefix("status: ") { status = Int(line.dropFirst(8)) ?? 0; continue }
                guard line.hasPrefix("data: ") else { plain += line; continue }
                let payload = line.dropFirst(6)
                if payload == "[DONE]" { break }
                guard let event = try? GhostJSON.decoder().decode(JSONValue.self, from: Data(payload.utf8)) else { continue }
                if let usage = event["usage"], usage != .null {
                    completion = usage["completion_tokens"]?.numberValue ?? completion
                    prompt = usage["prompt_tokens"]?.numberValue ?? prompt
                }
                if case .array(let choices)? = event["choices"], let delta = choices.first?["delta"],
                   !(delta["content"]?.stringValue ?? "").isEmpty || !(delta["reasoning_content"]?.stringValue ?? "").isEmpty
                    || !(delta["reasoning"]?.stringValue ?? "").isEmpty {   // mlx_lm.server names thinking "reasoning"
                    chunks += 1
                    if firstToken == nil { firstToken = Date() }
                }
            }
        } catch {
            throw EngineError.requestFailed("The engine did not answer: \(error.localizedDescription)")
        }
        let end = Date()
        let secs = end.timeIntervalSince(t0)
        guard status == 200 else {
            throw EngineError.requestFailed("The engine returned HTTP \(status): \(plain.prefix(300))")
        }
        let round1 = { (v: Double) in (v * 10).rounded() / 10 }
        if firstToken == nil, let json = try? GhostJSON.decoder().decode(JSONValue.self, from: Data(plain.utf8)) {
            // Not streamed: only the overall speed can be measured.
            guard let tokens = json["usage"]?["completion_tokens"]?.numberValue else {
                throw EngineError.requestFailed("The engine's answer had no token count: \(plain.prefix(300))")
            }
            return BenchmarkResult(engineID: EngineCopy.base(engineID), modelID: run.modelID, tokensPerSecond: round1(tokens / secs),
                                   tokens: Int(tokens), seconds: (secs * 100).rounded() / 100, date: Date(),
                                   promptTokens: json["usage"]?["prompt_tokens"]?.numberValue.map { Int($0) })
        }
        guard let first = firstToken else { throw EngineError.requestFailed("The engine streamed no tokens.") }
        let tokens = completion ?? Double(chunks)
        let ttft = first.timeIntervalSince(t0)
        let decode = end.timeIntervalSince(first)
        return BenchmarkResult(engineID: EngineCopy.base(engineID), modelID: run.modelID,
                               tokensPerSecond: round1(decode > 0 ? max(0, tokens - 1) / decode : 0),
                               tokens: Int(tokens), seconds: (secs * 100).rounded() / 100, date: Date(),
                               timeToFirstToken: (ttft * 1000).rounded() / 1000,
                               promptTokens: prompt.map { Int($0) },
                               promptTokensPerSecond: prompt.map { ttft > 0 ? round1($0 / ttft) : 0 })
    }

    /// About 700 tokens of code to read, then a task: close to how coding tools use a model.
    static let benchmarkPrompt: String = {
        let code = (1...12).map { i in
            """
            def summarize_\(i)(rows):
                \"\"\"Return count, total and mean of the numeric column \(i) in rows.\"\"\"
                values = [float(r[\(i)]) for r in rows if r[\(i)] not in ("", None)]
                total = sum(values)
                return len(values), total, (total / len(values)) if values else 0.0

            """
        }.joined()
        return "Here is part of a Python module:\n\n" + code +
            "\nRewrite these twelve functions as one well-documented function that takes the column index, " +
            "handles bad values, and add three unit tests."
    }()

    public func logs(engineID: String, lines: Int = 200) async -> String {
        await supervisor.logTail(Self.key(engineID), lines: lines)
    }

    /// The models running, the one used last first.
    public func currentRuns() -> [EngineRun] {
        runs.map { (run: $0.value, used: lastActive($0.key) ?? $0.value.startedAt) }.sorted { $0.used > $1.used }.map(\.run)
    }

    /// Reads each running engine's counters and updates live speed and last activity.
    /// Called every few seconds by the helper.
    public func sampleActivity(now: Date = Date()) async {
        for (id, run) in runs {
            guard let a = adapter(id), let c = await a.liveCounters(port: run.port) else { activity[id] = nil; continue }
            if var prev = activity[id] {
                let dt = now.timeIntervalSince(prev.at)
                let generated = c.generatedTokens - prev.counters.generatedTokens
                let busy = generated > 0 || c.promptTokens > prev.counters.promptTokens || c.activeRequests > 0
                prev.tokensPerSecond = dt > 0 && generated > 0 ? generated / dt : 0
                if busy { prev.lastActive = now }
                prev.counters = c
                prev.at = now
                activity[id] = prev
            } else {
                // The idle clock starts when Ghost State first sees the engine (also after a helper restart).
                activity[id] = Activity(counters: c, at: now, tokensPerSecond: 0, lastActive: now)
            }
        }
        for id in activity.keys where runs[id] == nil { activity[id] = nil }
    }

    /// Engines that have done nothing for `minutes`, with how long they have been idle.
    public func idleEngines(minutes: Int, now: Date = Date()) -> [(engineID: String, idleSeconds: Double)] {
        runs.keys.compactMap { id in
            if (adapter(id) as? CustomAdapter)?.engine.isServer == true { return nil }   // not Ghost State's to stop
            // Engines with neither their own counters nor routed requests give no signal: never "idle".
            guard let last = lastActive(id) else { return nil }
            let busy = (activity[id]?.counters.activeRequests ?? 0) > 0 || (routedInFlight[id] ?? 0) > 0
            let idle = now.timeIntervalSince(last)
            return !busy && idle >= Double(minutes) * 60 ? (id, idle) : nil
        }
    }

    /// Installs a missing engine with its recipe's command (Homebrew or uv). Downloads are opened
    /// by the app instead. Output goes to the engine's install log.
    /// Updates an engine that is not running, with the tool that installed it.
    public func update(engineID: String) async throws {
        guard let a = adapter(engineID) else { throw EngineError.unknownEngine(engineID) }
        if runs.keys.contains(where: { EngineCopy.base($0) == engineID }) { throw EngineError.requestFailed("Stop \(a.displayName) first: it is running.") }
        try await EngineUpdates.update(a, log: supervisor.logURL(Self.key("update-" + engineID)))
    }

    public func install(engineID: String) async throws -> String {
        guard let a = adapter(engineID) else { throw EngineError.unknownEngine(engineID) }
        if let app = a as? AppRecipeAdapter {
            try await app.runSetup(log: supervisor.logURL(Self.key("install-" + engineID)))
            return app.detect().executablePath ?? ""
        }
        if let source = a.releaseBuild {
            return try await source.install(try await source.latest(), log: supervisor.logURL(Self.key("install-" + engineID))).executable
        }
        guard let recipe = a.install, let command = recipe.command else {
            throw EngineError.requestFailed("\(a.displayName) is installed from its website: \(a.install?.url ?? "")")
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        guard let tool = Supervisor.resolve(command[0], path: path) else {
            let how = command[0] == "brew" ? "Install Homebrew from https://brew.sh first." : "Install uv first: brew install uv"
            throw EngineError.requestFailed("\(command[0]) is not installed. \(how)")
        }
        let r = try await Exec.run(tool, Array(command.dropFirst()), timeout: 1800,
                                   environment: ["HOMEBREW_NO_AUTO_UPDATE": "1", "NONINTERACTIVE": "1"])
        let log = supervisor.logURL(Self.key("install-" + engineID))
        try? Files.writeAtomically(Data(r.output.utf8), to: log)
        // Homebrew could not: the project's own build, where it publishes one, needs nothing else.
        if r.code != 0 || !a.detect().installed, let source = (a as? any ReleaseEngine)?.release {
            return try await source.install(try await source.latest()).executable
        }
        guard r.code == 0 else {
            let tail = r.output.split(separator: "\n").suffix(15).joined(separator: "\n")
            throw EngineError.requestFailed("Installing \(a.displayName) failed (exit \(r.code)):\n\(tail)")
        }
        guard a.detect().installed else {
            throw EngineError.requestFailed("\(command.joined(separator: " ")) finished, but \(a.displayName) still cannot be found.")
        }
        return a.detect().executablePath ?? ""
    }

    private func save() {
        if let data = try? GhostJSON.encoder(pretty: true).encode(runs.merging(pending) { run, _ in run }) { try? Files.writeAtomically(data, to: runsFile) }
    }
}

/// How much memory an engine really uses. Engines like llama.cpp memory-map the model file and
/// hand it to the GPU: those pages count as wired system memory, not in the process's footprint,
/// so the footprint alone shows ~2 GB for a model that takes ~20 GB.
public enum EngineMemory {
    /// What a model's weights hold in memory while it runs. The fit estimate and the running
    /// engine's figure both use this. Per-layer embedding (engram) tables are read a row at a
    /// time and mostly stay on disk: a twentieth of them counts, in the model's file or beside it.
    /// A vision projector and a draft model count in full.
    public static func heldWeights(_ model: ModelRecord, engram: String?, projector: String?, draftBytes: Int64) -> Int64 {
        let sparseShare: (Int64) -> Int64 = { $0 / 20 }
        let sparse = min(model.sparseBytes ?? 0, model.sizeBytes)
        var held = model.sizeBytes - sparse + sparseShare(sparse)
        if let e = engram { held += sparseShare(Files.size(atPath: e)) }
        if let p = projector { held += Files.size(atPath: p) }
        return held + max(0, draftBytes)
    }

    /// The model as `engineID` keeps it. Some MLX engines read a Qwen4 model's big table from the SSD as they
    /// need it: Splash always, Rapid-MLX when Ghost State tells it to, oMLX when the rest leaves no room for prompts.
    public static func asHeld(_ model: ModelRecord, on engineID: String?, memoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> ModelRecord {
        guard let table = model.tableBytes, table > 0, let engineID else { return model }
        let onDisk: Bool
        switch EngineCopy.base(engineID) {
        case "splash": onDisk = true
        case "rapidmlx": onDisk = RapidMLXAdapter.tableOnDisk(model, memoryBytes: memoryBytes)
        case "omlx": onDisk = Double(model.sizeBytes) > Double(memoryBytes) * 0.8
        default: onDisk = false
        }
        guard onDisk else { return model }
        var m = model
        m.sparseBytes = table
        return m
    }

    /// A model's files as the kernel names them: a folder's files, or the file, symlinks resolved.
    public static func files(of modelPath: String) -> Set<String> {
        // A split model's other numbered files are mapped too.
        Files.isDirectory(atPath: modelPath) ? Processes.modelFiles(in: modelPath) : Set(Shards.siblings(of: modelPath).map(Files.realPath))
    }

    /// What the model files on the engine's command line hold in memory (see `heldWeights`).
    public static func weights(of model: ModelRecord, arguments: [String]) -> Int64 {
        let args = Set(arguments)
        var draft: Int64 = 0
        if let i = arguments.firstIndex(where: { $0 == "-md" || $0 == "--draft-model" }), i + 1 < arguments.count {
            draft = Files.size(atPath: arguments[i + 1])
        }
        return heldWeights(model, engram: model.companions.engram.flatMap { args.contains($0) ? $0 : nil },
                           projector: model.companions.visionProjector.flatMap { args.contains($0) ? $0 : nil }, draftBytes: draft + model.companions.imagePartBytes)
    }

    /// Weights plus working memory, unless the footprint already holds the weights (an engine
    /// that copied them into its own memory instead of mapping the file). With `memory`, never
    /// more than the Mac has in use at all: mapped weights macOS has dropped from an idle model,
    /// or a footprint that counts compressed pages, cannot add up past that.
    /// `mappedResident`: the model files' mapped pages in memory now (see
    /// Processes.mappedResidentOfGroup). When known it is used as it is: the footprint never holds
    /// mapped pages, and copied weights leave none mapped. Without it, a guess by size.
    public static func total(working: UInt64?, weights: Int64?, mappedResident: UInt64? = nil, memory: MemoryInfo? = nil) -> UInt64? {
        let sum: UInt64?
        if let working, let mappedResident {
            sum = working + mappedResident
        } else if let weights, weights > 0 {
            let w = UInt64(weights)
            sum = working.map { Double($0) >= 0.8 * Double(w) ? $0 : $0 + w } ?? w
        } else {
            sum = working
        }
        guard let sum, let memory else { return sum }
        return min(sum, memory.totalBytes - min(memory.availableBytes, memory.totalBytes))
    }
}

/// Who is listening on a port, for error messages.
public enum PortOwner {
    /// Ends `program` listening on `port` when the helper that started it is gone (its parent is launchd):
    /// nothing uses it any more, and it would keep the port from being used again.
    static func endLeftover(_ port: Int, program: String) async {
        guard let pid = Int32(describe(port).components(separatedBy: "pid ").last ?? ""), AppMemory.parent(pid) == 1 else { return }
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0, (String(decoding: path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) as NSString).lastPathComponent == program else { return }
        kill(pid, SIGTERM)
        for _ in 0..<30 where Ports.isOpen(port) { try? await Task.sleep(nanoseconds: 100_000_000) }
    }

    public static func describe(_ port: Int) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "unknown program" }
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        var pid = "", cmd = ""
        for line in text.split(separator: "\n") {
            if line.hasPrefix("p") && pid.isEmpty { pid = String(line.dropFirst()) }
            if line.hasPrefix("c") && cmd.isEmpty { cmd = String(line.dropFirst()) }
        }
        return pid.isEmpty ? "unknown program" : "\(cmd.isEmpty ? "process" : cmd), pid \(pid)"
    }
}

extension Processes {
    /// Bytes of files under `folder` that a process group has mapped and that are in memory now:
    /// a model's weights, for an engine that maps them (llama.cpp) instead of copying them into
    /// its own memory. They are not in the footprint, and the part macOS has dropped from an idle
    /// model is not counted. Nil when the kernel would not say.
    public static func mappedResidentOfGroup(_ pgid: Int32, under folder: String) -> UInt64? {
        mappedResidentOfGroup(pgid, files: modelFiles(in: folder))
    }

    /// The real paths of the files in `folder` and its subfolders, symlinks resolved (the Hugging
    /// Face cache links a snapshot's files to its blobs/, and the kernel names the blob).
    public static func modelFiles(in folder: String) -> Set<String> {
        Set(Files.walkFiles(folder).map { Files.realPath($0) })
    }

    /// Resident mapped bytes of exactly these files (real paths) in a process group.
    public static func mappedResidentOfGroup(_ pgid: Int32, files: Set<String>) -> UInt64? {
        var total: UInt64 = 0
        var read = false
        for p in all() where getpgid(p.pid) == pgid {
            guard let bytes = mappedResident(p.pid, files: files) else { continue }
            read = true
            total += bytes
        }
        return read ? total : nil
    }

    /// One process's resident bytes of `files`, region by region.
    static func mappedResident(_ pid: Int32, files: Set<String>) -> UInt64? {
        var info = proc_regionwithpathinfo()
        let size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        var address: UInt64 = 0
        var total: UInt64 = 0
        var regions = 0
        let page = UInt64(getpagesize())
        while proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, address, &info, size) == size {
            regions += 1
            let r = info.prp_prinfo
            let path = withUnsafeBytes(of: info.prp_vip.vip_path) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            if !path.isEmpty, files.contains(path) { total += UInt64(r.pri_pages_resident) * page }
            let next = r.pri_address + r.pri_size
            guard next > address, regions < 200_000 else { break }
            address = next
        }
        return regions > 0 ? total : nil
    }

    /// Combined memory footprint of a process group (an engine and its helper processes).
    /// A footprint larger than the Mac's whole memory can't all be in memory: PyTorch's Metal
    /// allocator (FLiTo) reserves GPU memory it mostly leaves empty, and macOS counts it, and
    /// compressed pages, at full size. Then what it really takes is its resident memory plus its
    /// compressed memory at the size the compressor stores it.
    public static func footprintOfGroup(_ pgid: Int32, physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> UInt64? {
        var total: UInt64 = 0
        var found = false
        for p in all() where getpgid(p.pid) == pgid {
            guard let f = footprint(p.pid) else { continue }
            found = true
            if f > physicalMemory, let vm = vmInfo(p.pid) {
                total += min(f, vm.resident + UInt64(Double(vm.compressed) * SystemStats.compressionRatio()))
            } else {
                total += f
            }
        }
        return found ? total : nil
    }
}

/// A running engine that stopped on its own: what it was running, why it stopped (in plain words,
/// from its exit status and its log), and the end of its log.
public struct EngineCrash: Error, LocalizedError, JobFailureCarrying, Sendable {
    public var engineID: String
    public var engineName: String
    public var modelID: String
    public var modelName: String
    /// Exit code; 128 + signal for a signal (137: SIGKILL).
    public var code: Int32?
    public var uptime: TimeInterval
    public var log: String

    public var reason: FailureReason {
        code == 137 ? .killedBySystem : EngineError.reason(log: log) ?? .crashed
    }

    /// Why it stopped, in a sentence.
    public var why: String {
        switch code {
        case 137?: return "macOS ended \(engineName), most likely because memory ran out"
        case 134?, 138?, 139?, 132?: return "\(engineName) crashed (signal \(code! - 128))"
        case 143?, 130?: return "\(engineName) received a quit signal"
        case let c?: return "\(engineName) exited with code \(c)"
        case nil: return "\(engineName)'s process is gone"
        }
    }

    /// One line, for the engine's status.
    public var summary: String { "\(modelName) stopped unexpectedly after \(Self.duration(uptime)): \(why)." }

    public var errorDescription: String? {
        summary + "\n" + reason.advice(engine: engineName)
            + (EngineError.keyLine(log: log).map { "\nIts last error: \($0)" } ?? "")
            + (log.isEmpty ? "" : "\n\n" + log)
    }

    public var jobFailure: JobFailure? { JobFailure(reason: reason, engineID: engineID, modelID: modelID) }

    static func duration(_ t: TimeInterval) -> String {
        t < 60 ? "\(Int(t)) s" : t < 3600 ? "\(Int(t / 60)) min" : "\(Int(t / 3600)) h \(Int(t) % 3600 / 60) min"
    }
}

