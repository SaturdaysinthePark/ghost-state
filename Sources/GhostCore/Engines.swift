import Foundation

/// Per-launch settings the user can change.
public struct LaunchOptions: Codable, Sendable, Hashable {
    public var port: Int?
    public var contextTokens: Int?
    public var memoryLimitGB: Double?
    public var extraArguments: [String]
    /// A draft model to speed up generation (speculative decoding), by model id. Nil: the engine's default.
    public var draftModelID: String?
    /// Filled in by the helper from `draftModelID` after checking the draft fits the model.
    public var draftModelPath: String?
    /// Load the vision projector when the model has one (default true).
    public var vision: Bool?
    /// How many requests are answered together, on engines that take a number (ModelTuning.parallelEngines).
    public var parallel: Int?
    /// Let the model draft with a part of its own (oMLX, for models that have one: MTPHead).
    public var drafting: Bool?

    enum CodingKeys: String, CodingKey {
        case port, contextTokens, memoryLimitGB = "memoryLimitGb", extraArguments
        case draftModelID = "draftModelId", draftModelPath, vision, parallel, drafting
    }

    public init(port: Int? = nil, contextTokens: Int? = nil, memoryLimitGB: Double? = nil, extraArguments: [String] = [],
                draftModelID: String? = nil, vision: Bool? = nil) {
        self.port = port; self.contextTokens = contextTokens; self.memoryLimitGB = memoryLimitGB; self.extraArguments = extraArguments
        self.draftModelID = draftModelID; self.vision = vision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        port = try c.decodeIfPresent(Int.self, forKey: .port)
        contextTokens = try c.decodeIfPresent(Int.self, forKey: .contextTokens)
        memoryLimitGB = try c.decodeIfPresent(Double.self, forKey: .memoryLimitGB)
        extraArguments = try c.decodeIfPresent([String].self, forKey: .extraArguments) ?? []
        draftModelID = try c.decodeIfPresent(String.self, forKey: .draftModelID)
        draftModelPath = try c.decodeIfPresent(String.self, forKey: .draftModelPath)
        vision = try c.decodeIfPresent(Bool.self, forKey: .vision)
        parallel = try c.decodeIfPresent(Int.self, forKey: .parallel)
        drafting = try c.decodeIfPresent(Bool.self, forKey: .drafting)
    }
}

public struct EngineInstall: Codable, Sendable, Hashable {
    public var installed: Bool
    public var executablePath: String?
    public init(installed: Bool, executablePath: String?) {
        self.installed = installed; self.executablePath = executablePath
    }
}

public enum Compatibility: Sendable, Hashable {
    case compatible
    case incompatible(String)
    public var isCompatible: Bool { if case .compatible = self { return true }; return false }
}

/// How to install an engine that is missing. Ghost State never installs anything on its own:
/// the app shows this, and runs the command only when the user asks.
public struct InstallRecipe: Codable, Sendable, Hashable {
    public enum Method: String, Codable, Sendable {
        /// `brew install PACKAGE` (needs Homebrew).
        case homebrew
        /// `uv tool install PACKAGE` (Python tools, isolated from the system Python).
        case uvTool
        /// A Mac app the user downloads from the project's site.
        case download
        /// An app recipe: Ghost State clones its code and runs its setup (see AppRecipe).
        case recipe
        /// A build the project publishes as a GitHub release archive: Ghost State downloads, checks and unpacks it.
        case release
    }
    public var method: Method
    public var package: String
    /// Project or download page.
    public var url: String

    /// More arguments for the install command (uv: `--with misaki`).
    public var arguments: [String]?
    /// For a download: the project's own terminal install command, shown for the person to run
    /// themselves. Ghost State never runs it.
    public var terminalCommand: String?

    public init(method: Method, package: String = "", url: String, arguments: [String]? = nil, terminalCommand: String? = nil) {
        self.method = method; self.package = package; self.url = url; self.arguments = arguments; self.terminalCommand = terminalCommand
    }

    /// The tool's own name, without extras: "mlx-audio[server]" → "mlx-audio".
    public var toolName: String { String(package.split(separator: "[").first ?? Substring(package)) }

    /// The command Ghost State would run, shown to the user before running it. Nil for downloads.
    public var command: [String]? {
        switch method {
        case .homebrew: return ["brew", "install", package]
        case .uvTool: return ["uv", "tool", "install", package] + (arguments ?? [])
        case .download, .recipe, .release: return nil
        }
    }
}

/// Running totals an engine reports about its own work, read to work out live speed and idleness.
public struct LiveCounters: Sendable, Hashable {
    public var generatedTokens: Double
    public var promptTokens: Double
    /// Requests being worked on right now.
    public var activeRequests: Int
    public init(generatedTokens: Double, promptTokens: Double, activeRequests: Int) {
        self.generatedTokens = generatedTokens; self.promptTokens = promptTokens; self.activeRequests = activeRequests
    }

    /// Reads Prometheus text: `name{labels} value` lines; the first series of each name wins.
    public static func prometheus(_ text: String) -> [String: Double] {
        var out: [String: Double] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let parts = line.split(separator: " ")
            guard parts.count >= 2, let v = Double(parts[parts.count - 1]) ?? Double(parts[1]) else { continue }
            let name = String(parts[0].split(separator: "{").first ?? parts[0])
            if out[name] == nil { out[name] = v }
        }
        return out
    }
}

/// The API an engine serves once running.
public enum EngineAPI: String, Codable, Sendable {
    /// OpenAI-compatible /v1/chat/completions: Ghost State can benchmark it and clients can use it.
    case openAI
    /// A web app and its own API (ComfyUI): opened in the browser, not benchmarked.
    case webApp
    /// OpenAI's audio API (/v1/audio/speech and /v1/audio/transcriptions): reached through the router.
    case audio
    /// Makes pictures: OpenAI's images API (/v1/images/generations and /v1/images/edits), reached through the router.
    case images
}

/// Everything Ghost State needs to know to run one kind of engine.
/// Adapters are pure descriptions: they build launch commands and never start processes themselves,
/// which keeps them testable without real engines.
public protocol EngineAdapter: Sendable {
    var id: String { get }
    var displayName: String { get }
    var defaultPort: Int { get }
    /// Seconds to wait for the engine to become healthy after launch (loading big models is slow).
    var startupTimeout: Double { get }
    func detect() -> EngineInstall
    func compatibility(with model: ModelRecord) -> Compatibility
    /// The model name clients pass in API requests.
    func servedModelName(for model: ModelRecord) -> String
    func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec
    /// Arguments that keep web pages out (flag first), for an engine that by default lets any site open
    /// in a browser call it. Passed only to a version that knows the flag.
    func browserGuard(port: Int) -> [String]
    /// The name the running engine gives its model, for engines whose naming isn't known beforehand; nil: `servedModelName`.
    func runningModelName(port: Int, modelName: String, modelPath: String) async -> String?
    /// A key this engine wants with every request; nil for engines without one.
    var requestKey: String? { get }
    /// Whether the model is loaded and answering. Throws when the engine says loading failed.
    func isReady(port: Int) async throws -> Bool
    /// Path that returns 200 once the model is loaded and the server can answer requests.
    var healthPath: String { get }
    var install: InstallRecipe? { get }
    var api: EngineAPI { get }
    /// Where its OpenAI-compatible API lives on its port: "/v1" for nearly all of them.
    var apiPath: String { get }
    /// Whether this engine can use `draft` to speed up a model (speculative decoding).
    func acceptsDraft(_ draft: ModelRecord) -> Bool
    /// Whether the engine picks a draft by itself when none is chosen (Splash's DFlash2).
    var hasBuiltInDraft: Bool { get }
    /// Whether the engine could run `model` once its parts are joined into one file.
    func runsAfterJoining(_ model: ModelRecord) -> Bool
    /// The engine's own running totals, or nil when it does not report them.
    func liveCounters(port: Int) async -> LiveCounters?
    /// True when it uses none of the memory models compete for (Apple's model runs in macOS),
    /// so it runs alongside other engines instead of stopping them.
    var runsAlongside: Bool { get }
    /// True when it can be started more than once, each time with its own model and port (EngineCopy).
    var runsSeveral: Bool { get }
    /// True when one running server answers for any of its models, named in each request (mlx-audio),
    /// so asking for another of its models does not restart it.
    var servesAnyModel: Bool { get }
    /// The kinds of Hugging Face download this engine runs once downloaded (none for engines that keep their own models).
    var hubFormats: Set<HubFormat> { get }
    /// Whether this engine runs the repository Discover is showing.
    func runsHubRepo(_ m: HubModel) -> Bool
}

public extension EngineAdapter {
    var install: InstallRecipe? { nil }
    var api: EngineAPI { .openAI }
    var apiPath: String { "/v1" }
    func browserGuard(port: Int) -> [String] { [] }
    var requestKey: String? { nil }
    func runningModelName(port: Int, modelName: String, modelPath: String) async -> String? { nil }
    func isReady(port: Int) async throws -> Bool { await HTTPClient.isHealthy(URL(string: "http://127.0.0.1:\(port)\(healthPath)")!, timeout: 2) }
    func acceptsDraft(_ draft: ModelRecord) -> Bool { false }
    var hasBuiltInDraft: Bool { false }
    func runsAfterJoining(_ model: ModelRecord) -> Bool { false }
    func liveCounters(port: Int) async -> LiveCounters? { nil }
    var runsAlongside: Bool { false }
    var runsSeveral: Bool { false }
    var servesAnyModel: Bool { false }
    var hubFormats: Set<HubFormat> { [] }
    func runsHubRepo(_ m: HubModel) -> Bool {
        guard let f = m.hubFormat, hubFormats.contains(f), !m.isAudio, !m.isImage else { return false }
        return f == .mlx ? MLXModelTypes.loads(m.modelType) : !LoyalAdapter.isLoyal(m)
    }
}

/// Engines that run as a long-lived server and load models on request (Ollama, LM Studio),
/// instead of taking the model on their command line. Ghost State starts the server if needed
/// (or uses one the user already runs), then loads and unloads models through it.
public protocol ServiceEngineAdapter: EngineAdapter {
    /// True if the engine's server answers on `port`.
    func serverRunning(port: Int) async -> Bool
    /// A server process for Ghost State to supervise, or nil when the engine starts its own
    /// (then `startServer` is called instead).
    func serverLaunchSpec(port: Int) -> LaunchSpec?
    func startServer(port: Int) async throws
    /// Stops a server that `startServer` started.
    func stopServer(port: Int) async throws
    /// Loads the model so it is ready to answer under `servedModelName(for:)`.
    func load(_ model: ModelRecord, port: Int, options: LaunchOptions) async throws
    func unload(servedName: String, port: Int) async throws
    /// Served names of models currently loaded, or nil if the server cannot be asked.
    func loadedModels(port: Int) async -> [String]?
}

public extension ServiceEngineAdapter {
    func serverLaunchSpec(port: Int) -> LaunchSpec? { nil }
    func startServer(port: Int) async throws {}
    func stopServer(port: Int) async throws {}
    var healthPath: String { "/v1/models" }
}

public enum EngineError: Error, LocalizedError, Sendable {
    case notInstalled(String)
    case incompatible(String)
    case unknownEngine(String)
    case unknownModel(String)
    case portInUse(port: Int, by: String)
    case exitedDuringStartup(engine: String, code: Int32, log: String)
    case startupTimedOut(engine: String, seconds: Int, log: String)
    /// The engine runs but told us it could not load the model.
    case loadFailed(engine: String, why: String, log: String)
    case notRunning(String)
    case requestFailed(String)
    /// The start was stopped or cancelled while the engine loaded the model.
    case startCancelled(engine: String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let e): return "\(e) is not installed."
        case .startCancelled(let e): return "Start cancelled: \(e) was stopped while it was loading the model."
        case .incompatible(let why): return why
        case .unknownEngine(let e): return "Unknown engine “\(e)”."
        case .unknownModel(let m): return "Unknown model “\(m)”. Refresh the model list and try again."
        case .portInUse(let port, let by): return "Port \(port) is already used by another program (\(by))."
        case .exitedDuringStartup(let e, let code, let log):
            return (Self.hint(log: log, engine: e).map { $0 + "\n\n" } ?? "")
                + "\(e) exited during startup (code \(code))."
                + (Self.keyLine(log: log).map { "\nIts error: \($0)" } ?? "") + "\n\n\(log)"
        case .startupTimedOut(let e, let s, let log):
            return (Self.hint(log: log, engine: e).map { $0 + "\n\n" } ?? "")
                + "\(e) did not become ready within \(s)s."
                + (Self.keyLine(log: log).map { "\nIts last error: \($0)" } ?? "") + "\n\n\(log)"
        case .loadFailed(let e, let why, let log):
            return (Self.hint(log: why + "\n" + log, engine: e).map { $0 + "\n\n" } ?? "") + "\(e) could not load the model: \(why)\n\n\(log)"
        case .notRunning(let e): return "\(e) is not running."
        case .requestFailed(let m): return m
        }
    }

    /// The engine's own most telling error line: the first "error:" one, else its last error-level line.
    public static func keyLine(log: String) -> String? {
        let lines = log.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if let l = lines.first(where: { $0.lowercased().contains("error:") }) { return String(l.prefix(300)) }
        if let l = lines.last(where: { $0.contains(" E ") || $0.lowercased().hasPrefix("error") }) { return String(l.prefix(300)) }
        return nil
    }

    /// What went wrong, as the app can act on it, read from the engine's own log; nil when nothing familiar.
    public static func reason(log: String) -> FailureReason? {
        let l = log.lowercased()
        if l.contains("unknown projector type") || l.contains("mmproj") && (l.contains("failed to load multimodal") || l.contains("failed to get memory usage")) {
            return .visionPartUnsupported
        }
        if l.contains("out of memory") || l.contains("failed to allocate") || l.contains("insufficient memory")
            || l.contains("kiogpucommandbuffer") || l.contains("not enough memory") { return .outOfMemory }
        if l.contains("address already in use") { return .portInUse }
        if l.contains("unknown model architecture") || l.contains("unsupported model") || l.contains("architecture") && l.contains("not supported") {
            return .engineTooOld
        }
        if l.contains("no such file") || l.contains("failed to open") || l.contains("failed to load model") { return .modelUnreadable }
        return nil
    }

    /// The reason a failed start carries to the app (none for errors that are not about the engine's startup).
    public var failureReason: FailureReason? {
        switch self {
        case .exitedDuringStartup(_, _, let log), .startupTimedOut(_, _, let log): return Self.reason(log: log)
        case .loadFailed(_, let why, let log): return Self.reason(log: why + "\n" + log)
        case .portInUse: return .portInUse
        default: return nil
        }
    }

    /// What usually went wrong, in plain words, from the engine's own log; nil when nothing familiar.
    public static func hint(log: String, engine: String? = nil) -> String? {
        reason(log: log).map { $0.advice(engine: engine) }
    }
}

/// Why starting a model failed, in terms the app can offer a fix for. The first of the engine's own
/// log messages that matches decides it (see `EngineError.reason`).
public enum FailureReason: String, Codable, Sendable {
    case outOfMemory = "out_of_memory"
    case portInUse = "port_in_use"
    /// The engine does not know this model's architecture yet: a newer engine may.
    case engineTooOld = "engine_too_old"
    /// The engine cannot read the model's vision (image) part: start without it, or update the engine.
    case visionPartUnsupported = "vision_part_unsupported"
    case modelUnreadable = "model_unreadable"
    /// macOS ended the running engine (SIGKILL), most often to free memory.
    case killedBySystem = "killed_by_system"
    /// The running engine crashed (abort, segmentation fault and the like).
    case crashed = "crashed"

    /// An update of the engine may fix it.
    public var offersEngineUpdate: Bool { self == .engineTooOld || self == .visionPartUnsupported }
    /// Starting the model again without images is the way forward.
    public var offersVisionOff: Bool { self == .visionPartUnsupported }

    public func advice(engine: String? = nil) -> String {
        let name = engine ?? "The engine"
        switch self {
        case .visionPartUnsupported:
            return "\(name) cannot read this model's vision (image) part. Turn off “Read images (vision)” and start again, or update \(engine ?? "the engine") (Engines screen); a model newer than the installed engine often needs a newer one."
        case .outOfMemory:
            return "Not enough memory for this model with these settings. Try a shorter context, a smaller quantization, or close other apps."
        case .portInUse:
            return "Another program is using the engine's port. Quit it, or start the model again (Ghost State picks a free port)."
        case .engineTooOld:
            return "This engine version cannot run this model's architecture yet. Update the engine (Engines screen), or try another engine."
        case .modelUnreadable:
            return "The engine could not read the model file. It may be incomplete or moved; rescan models, or download it again."
        case .killedBySystem:
            return "Start it again with a shorter context or a smaller quantization, or close other apps first."
        case .crashed:
            return "Start it again; if it keeps happening, update the engine (Engines screen) or try another engine."
        }
    }
}

extension Compatibility {
    /// Text a model of unknown kind gets, wherever it is shown.
    public static let unrecognised = "Ghost State could not tell what kind of model this is: it looks for a GGUF file, or a folder whose config.json names a model type."

    /// Language-model engines share this first check: only text models run. One whose kind could
    /// not be told (a pipeline, a checkpoint folder) is not offered: starting it would only fail.
    static func requireTextModel(_ model: ModelRecord, engine: String) -> Compatibility? {
        switch model.kind {
        case .text: return nil
        case .unknown: return .incompatible(unrecognised)
        case .image: return .incompatible("This is an image model; \(engine) runs language models. stable-diffusion.cpp, mflux or ComfyUI runs it.")
        case .speech: return .incompatible("This is a speech-to-text model; \(engine) runs language models. whisper.cpp or MLX Audio runs it.")
        case .voice: return .incompatible("This is a text-to-speech model; \(engine) runs language models. MLX Audio runs it.")
        case .embedding: return .incompatible("This is an embedding model (it turns text into numbers for search); llama.cpp Embeddings runs the GGUF ones.")
        case .draft: return .incompatible("This is a draft model that speeds up a bigger model; it is not a model on its own.")
        case .component: return .incompatible("This file is used alongside a model (engram table or vision projector), not a model on its own.")
        case .threeD: return .incompatible("This makes 3D objects; it runs in its own app (see Engines).")
        }
    }
}

// MARK: - llama.cpp

public struct LlamaCppAdapter: ReleaseEngine {
    public let id = "llamacpp"
    public let displayName = "llama.cpp"
    public var runsSeveral: Bool { true }
    public let defaultPort = 8091
    public let startupTimeout: Double = 300
    public let healthPath = "/health"
    public var hubFormats: Set<HubFormat> { [.gguf] }
    /// Homebrew where it is there, so llama.cpp stays up to date with the rest; else the build the project
    /// publishes, unpacked into Ghost State's own folder. A copy that came that way is updated that way.
    public var install: InstallRecipe? {
        if onPath("llama-server") == nil, ownCopy != nil || onPath("brew") == nil {
            return InstallRecipe(method: .release, package: Self.repo, url: "https://github.com/\(Self.repo)/releases")
        }
        return InstallRecipe(method: .homebrew, package: "llama.cpp", url: "https://github.com/ggml-org/llama.cpp")
    }
    static let repo = "ggml-org/llama.cpp"
    /// Several builds a day: a new one is offered about once a week.
    public var release: ReleaseSource {
        ReleaseSource(repo: Self.repo, publisher: displayName, asset: #"-bin-macos-arm64\.tar\.gz$"#, program: "llama-server", probe: ["--version"],
                      home: home, buildsPerUpdate: 60)
    }
    let home: String
    let onPath: @Sendable (String) -> String?
    public init(home: String = GhostPaths.appsRoot + "/engines/llamacpp",
                onPath: @escaping @Sendable (String) -> String? = { LlamaCppAdapter.lookUp($0) }) {
        self.home = home; self.onPath = onPath
    }
    /// A command-line tool on this Mac, wherever installers put them.
    public static func lookUp(_ tool: String) -> String? { Supervisor.resolve(tool, path: ProcessInfo.processInfo.environment["PATH"] ?? "") }
    private var ownCopy: String? { release.current().map(\.executable).flatMap { Files.isFile(atPath: $0) ? $0 : nil } }

    /// The person's own copy first, then the one Ghost State unpacked.
    public func detect() -> EngineInstall {
        let path = onPath("llama-server") ?? ownCopy
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        if model.sourceKind == .ollama { return .incompatible("This model lives in Ollama’s store; run it with Ollama.") }
        guard model.format == .gguf else { return .incompatible("llama.cpp runs GGUF files; this model is \(model.format.rawValue).") }
        if let why = model.customQuantReason { return .incompatible(why) }
        if model.path.hasSuffix(".gguf_file") || model.name.localizedCaseInsensitiveContains("engram") {
            return .incompatible("This file is an engram table used alongside a model, not a model on its own.")
        }
        if model.name.lowercased().hasPrefix("mmproj") {
            return .incompatible("This file is a vision projector used alongside a model, not a model on its own.")
        }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }

    /// llama.cpp's Prometheus endpoint (enabled with --metrics).
    public func liveCounters(port: Int) async -> LiveCounters? {
        guard let r = try? await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)/metrics")!, timeout: 2),
              r.status == 200 else { return nil }
        let m = LiveCounters.prometheus(String(decoding: r.body, as: UTF8.self))
        guard var generated = m["llamacpp:tokens_predicted_total"] else { return nil }
        var prompt = m["llamacpp:prompt_tokens_total"] ?? 0
        var active = Int(m["llamacpp:requests_processing"] ?? 0)
        // /metrics only counts finished requests; /slots has the tokens of requests still running,
        // which makes the speed live instead of jumping when an answer completes.
        if let s = try? await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)/slots")!, timeout: 2), s.status == 200,
           case .array(let slots)? = s.json {
            let busy = slots.filter { $0["is_processing"] == .bool(true) }
            active = max(active, busy.count)
            for slot in busy {
                let next: JSONValue? = { if case .array(let a)? = slot["next_token"] { return a.first }; return slot["next_token"] }()
                generated += next?["n_decoded"]?.numberValue ?? 0
                prompt += slot["n_prompt_tokens_processed"]?.numberValue ?? 0
            }
        }
        return LiveCounters(generatedTokens: generated, promptTokens: prompt, activeRequests: active)
    }

    /// Only its own chat page may call it from a browser (the default is every site).
    public func browserGuard(port: Int) -> [String] { ["--cors-origins", "localhost"] }

    /// llama.cpp drafts are small GGUF models (Splash's DFlash folders do not apply).
    public func acceptsDraft(_ draft: ModelRecord) -> Bool { draft.format == .gguf && Files.isFile(atPath: draft.path) }

    /// The prompt cache llama-server may keep, in MiB: the smaller of 2 GB and 5% of memory. Left
    /// to itself it keeps up to 8 GB: each new prompt adds its state (about 386 MB a prompt for
    /// Qwen3-0.6B at 16K, measured), so a coding tool grows it by gigabytes in minutes.
    public static func promptCacheMiB(totalBytes: UInt64) -> Int {
        min(2048, Int((totalBytes / 20) >> 20))
    }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        var args = ["-m", model.path, "--host", "127.0.0.1", "--port", String(port),
                    "--alias", servedModelName(for: model), "-ngl", "999", "--jinja", "--metrics",
                    "-c", String(options.contextTokens ?? 16384),
                    "--cache-ram", String(Self.promptCacheMiB(totalBytes: SystemStats.memory().totalBytes))]
        // One shared context, not a share each: with a number given, llama-server would otherwise split it.
        if let n = options.parallel { args += ["-np", String(n), "--kv-unified"] }
        // Qwen4-style models ship their per-layer embedding ("engram") table as a separate file.
        if let engram = model.companions.engram {
            args += ["--ple", engram, "-ot", "per_layer_token_embd=CPU"]
        }
        if options.vision ?? true, let mmproj = model.companions.visionProjector { args += ["--mmproj", mmproj] }
        if let draft = options.draftModelPath {
            args += ["-md", draft, "-ngld", "999"]
            // DFlash and EAGLE drafts predict several tokens at once: llama.cpp is told which kind.
            let name = (draft as NSString).lastPathComponent.lowercased()
            if name.contains("dflash") { args += ["--spec-type", "draft-dflash", "--spec-draft-n-max", "15"] }
            else if name.contains("eagle") { args += ["--spec-type", "draft-eagle3"] }
        }
        args += options.extraArguments
        return LaunchSpec(executable: detect().executablePath ?? "llama-server", arguments: args)
    }

    /// An engram table next to the model: `engram/*.gguf_file` or `*engram*.gguf_file` in the same folder.
    static func companionEngram(for modelPath: String) -> String? {
        let dir = (modelPath as NSString).deletingLastPathComponent
        let candidates = Files.sortedEntries(dir + "/engram").map { dir + "/engram/" + $0 }
            + Files.sortedEntries(dir).filter { $0.localizedCaseInsensitiveContains("engram") }.map { dir + "/" + $0 }
        return candidates.first { $0.hasSuffix(".gguf_file") || ($0.hasSuffix(".gguf") && Files.isFile(atPath: $0)) }
    }
}

/// llama.cpp serving an embedding model (text into vectors, for search in documents and code). A
/// server of its own, beside the chat model: tools that search ask both in turn, and swapping one
/// for the other on every question would reload the chat model each time.
public struct LlamaCppEmbeddingsAdapter: ReleaseEngine {
    public let id = "llamacpp-embeddings"
    public let displayName = "llama.cpp Embeddings"
    public let defaultPort = 8098
    public let startupTimeout: Double = 120
    public let healthPath = "/health"
    public var install: InstallRecipe? { LlamaCppAdapter().install }
    public var release: ReleaseSource { LlamaCppAdapter().release }
    public var runsAlongside: Bool { true }
    public init() {}

    public func detect() -> EngineInstall { LlamaCppAdapter().detect() }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        guard model.kind == .embedding else { return .incompatible("llama.cpp Embeddings runs embedding models only.") }
        guard model.format == .gguf else { return .incompatible("llama.cpp runs GGUF files; this model is \(model.format.rawValue).") }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }
    public func browserGuard(port: Int) -> [String] { LlamaCppAdapter().browserGuard(port: port) }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        // A text must fit in one batch, so the batch is as long as the context; past 8K costs memory for nothing.
        let context = String(min(options.contextTokens ?? 8192, model.contextLength ?? 8192, 8192))
        let args = ["-m", model.path, "--host", "127.0.0.1", "--port", String(port), "--alias", servedModelName(for: model),
                    "-ngl", "999", "--embeddings", "-c", context, "-b", context, "-ub", context]
        return LaunchSpec(executable: detect().executablePath ?? "llama-server", arguments: args + options.extraArguments)
    }
}

// MARK: - Splash

public struct SplashAdapter: EngineAdapter {
    public let id = "splash"
    public let displayName = "Splash"
    public var hubFormats: Set<HubFormat> { [.gguf, .mlx] }
    public let defaultPort = 8000
    public let startupTimeout: Double = 420
    public let healthPath = "/health"
    public let install: InstallRecipe? = InstallRecipe(method: .homebrew, package: "incoai/tap/splash", url: "https://github.com/incoai/splash")
    let executable: String?
    public init(executable: String? = nil) { self.executable = executable }

    public func detect() -> EngineInstall {
        let path = executable ?? Supervisor.resolve("splash", path: ProcessInfo.processInfo.environment["PATH"] ?? "")
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        if model.sourceKind == .ollama { return .incompatible("This model lives in Ollama’s store; run it with Ollama.") }
        guard model.format == .gguf || model.format == .safetensors else {
            return .incompatible("Splash runs GGUF or MLX models; this model is \(model.format.rawValue).")
        }
        if let why = model.customQuantReason { return .incompatible(why) }
        if model.path.hasSuffix(".gguf_file") || model.name.localizedCaseInsensitiveContains("engram") {
            return .incompatible("This file is an engram table, not a model on its own.")
        }
        if model.name.lowercased().hasPrefix("mmproj") || model.name.contains("DFlash") {
            return .incompatible("This is a helper file (vision projector or draft model), not a model on its own.")
        }
        // Splash needs the per-layer table inside the GGUF; split Qwen4 files must be merged first.
        if model.format == .gguf, model.companions.engram != nil {
            return .incompatible("This model keeps its engram table in a separate file, which Splash cannot load. Make a Splash copy (one joined file) first.")
        }
        if !model.parts.isEmpty {
            return .incompatible("This model is split into \(model.parts.count + 1) files, which Splash cannot load. Make a Splash copy (one joined file) first.")
        }
        // GGUF: only the architectures Splash itself lists (it refuses the rest at start).
        if model.format == .gguf, !model.architecture.isEmpty, !Self.architectures(splash: detect().executablePath).contains(model.architecture) {
            return .incompatible("Splash doesn't run the \(model.architecture) architecture (it runs Qwen3.5 and later, Qwen4, Flint and Inkling); use llama.cpp.")
        }
        // MLX: what Splash itself says, when it can be asked.
        if model.format == .safetensors, let answer = SplashCheck.ask(model, splash: detect().executablePath) {
            guard case .refuses(let why) = answer else { return .compatible }
            return .incompatible(why.contains("no supported model") ? "Splash doesn't run this model: it runs a few at exact sizes, such as Qwen3.8 27B and Qwen4 35B. Use the MLX engine for this one." : "Splash can't run this model: \(why)")
        }
        // Splash runs a few families as MLX folders (Qwen3.5 and later, Qwen4, Flint, Inkling), whose
        // config nests a "text_config"; other MLX folders are the MLX engine's.
        if model.format == .safetensors, Files.isDirectory(atPath: model.path),
           let data = FileManager.default.contents(atPath: model.path + "/config.json"),
           let config = try? JSONDecoder().decode(JSONValue.self, from: data), config["text_config"] == nil {
            return .incompatible("Splash runs only the Qwen3.5 family and later, Qwen4, Flint and Inkling as MLX folders; use the MLX engine for this one.")
        }
        return .compatible
    }

    static let pictureSettings = ["preprocessor_config.json", "processor_config.json"]
    static func hasPictureSettings(_ folder: String) -> Bool { pictureSettings.contains { Files.isFile(atPath: folder + "/" + $0) } }

    public func servedModelName(for model: ModelRecord) -> String {
        // Splash wants a valid Hugging Face id, "owner/name": a name with its own slash
        // (mlx-community/Qwen3-0.6B-4bit) is folded in with "-" (ids may not contain "--").
        "local/" + model.name.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "/", with: "-")
    }

    /// The GGUF architectures Splash runs, read from its own install (its `ARCHITECTURES` table), so a
    /// Splash update that adds a family is picked up; today's list when that can't be read.
    static let knownArchitectures: Set<String> = ["qwen35", "qwen35moe", "qwen4exp", "flint", "inkling2", "inkling2_loop", "inkling2_loop_text"]
    private static let architectureCache = LockedBox<[String: Set<String>]>([:])

    public static func architectures(splash executable: String?) -> Set<String> {
        guard let exe = executable else { return knownArchitectures }
        let real = Files.realPath(exe)
        if let cached = architectureCache.get()[real] { return cached }
        // <prefix>/bin/splash → <prefix>/libexec/install/gguf.py (Homebrew's layout).
        let file = ((real as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent + "/libexec/install/gguf.py"
        var found = Set<String>()
        if let text = try? String(contentsOfFile: file, encoding: .utf8), let start = text.range(of: "\nARCHITECTURES = {") {
            for line in text[start.upperBound...].split(separator: "\n", omittingEmptySubsequences: false) {
                if line.hasPrefix("}") { break }
                if let r = line.range(of: #"^    "([A-Za-z0-9_.-]+)":"#, options: .regularExpression) {
                    found.insert(String(line[r].dropFirst(5).dropLast(2)))
                }
            }
        }
        let result = found.isEmpty ? knownArchitectures : found
        architectureCache.update { $0[real] = result }
        return result
    }

    /// Only the families Splash lists. MLX names them with underscores ("qwen3_5_moe" is GGUF's "qwen35moe").
    public func runsHubRepo(_ m: HubModel) -> Bool {
        guard let f = m.hubFormat, hubFormats.contains(f), !m.isAudio, !m.isImage, !LoyalAdapter.isLoyal(m) else { return false }
        guard let type = m.modelType else { return true }
        let name = type.replacingOccurrences(of: "_", with: "")
        return Self.hubArchitectures().contains(name == "qwen4moe" ? "qwen4exp" : name)
    }
    private static let hubCache = LockedBox<(at: Date, names: Set<String>)?>(nil)
    /// Looked up at most once a minute: Discover asks for every row it draws.
    private static func hubArchitectures() -> Set<String> {
        if let c = hubCache.get(), Date().timeIntervalSince(c.at) < 60 { return c.names }
        let names = Set(architectures(splash: SplashAdapter().detect().executablePath).map { $0.replacingOccurrences(of: "_", with: "") })
        hubCache.set((Date(), names))
        return names
    }

    /// Splash takes DFlash2 drafts as a local folder of BF16 weights.
    public func acceptsDraft(_ draft: ModelRecord) -> Bool {
        draft.kind == .draft && draft.format == .safetensors && Files.isDirectory(atPath: draft.path)
    }
    public var hasBuiltInDraft: Bool { true }

    public func runsAfterJoining(_ model: ModelRecord) -> Bool {
        var joined = model
        joined.companions.engram = nil
        joined.parts = []
        return model.format == .gguf && (model.companions.engram != nil || !model.parts.isEmpty) && compatibility(with: joined).isCompatible
    }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        var args = ["serve", "--model", servedModelName(for: model), "--model-dir", model.path,
                    "--host", "127.0.0.1", "--port", String(port),
                    "--max-context", "\((options.contextTokens ?? 65536) / 1024)K"]
        // Splash takes a fraction (2.5G); "G" is 1024³ bytes in its serve_options.py.
        if let mem = options.memoryLimitGB, mem > 0 {
            args += ["--max-memory", mem == mem.rounded() ? "\(Int(mem))G" : String(format: "%.1fG", mem)]
        }
        if options.vision ?? true, let mmproj = model.companions.visionProjector { args += ["--mmproj", mmproj] }
        // An MLX folder without its picture settings holds the text half of a model that can see: Splash won't start it unless told.
        if model.format == .safetensors, !Self.hasPictureSettings(model.path) {
            args.append("--language-only")
        }
        // Splash loads the family's DFlash2 draft on its own; a local copy is used only when chosen.
        if let draft = options.draftModelPath { args += ["--draft-model", draft] }
        args += options.extraArguments
        return LaunchSpec(executable: detect().executablePath ?? "splash", arguments: args)
    }
}
