import Foundation

/// Runs a short command and collects its output. For engine CLIs (`lms`), never for engines themselves.
public enum Exec {
    public struct Result: Sendable { public var code: Int32; public var output: String }

    public static func run(_ executable: String, _ arguments: [String], timeout: Double = 120,
                           environment: [String: String] = [:], cwd: String? = nil) async throws -> Result {
        // Cancelling the task (a start the person stopped) ends the command too, instead of letting
        // `lms load` run on for minutes (LIFE-03).
        let running = LockedBox<pid_t>(0)
        return try await withTaskCancellationHandler {
            try await runUncancelled(executable, arguments, timeout: timeout, environment: environment, cwd: cwd, running: running)
        } onCancel: {
            let pid = running.get()
            if pid > 0 { kill(pid, SIGTERM) }
        }
    }

    private static func runUncancelled(_ executable: String, _ arguments: [String], timeout: Double,
                                       environment: [String: String], cwd: String?, running: LockedBox<pid_t>) async throws -> Result {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Result, Error>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = arguments
            if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
            p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            p.standardInput = FileHandle.nullDevice
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            let collected = LockedBox(Data())
            out.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if !d.isEmpty { collected.update { $0.append(d) } }
            }
            let finished = LockedBox(false)
            p.terminationHandler = { proc in
                finished.set(true)
                out.fileHandleForReading.readabilityHandler = nil
                let rest = out.fileHandleForReading.readDataToEndOfFile()
                collected.update { $0.append(rest) }
                cont.resume(returning: Result(code: proc.terminationStatus,
                                              output: String(decoding: collected.get(), as: UTF8.self)))
            }
            do {
                try p.run()
                let pid = p.processIdentifier
                running.set(pid)
                if Task.isCancelled { kill(pid, SIGTERM) }   // cancelled before it started
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if !finished.get() { kill(pid, SIGTERM) }   // a stuck CLI must not hang the helper
                }
            } catch {
                cont.resume(throwing: error)
            }
        }
    }
}

// MARK: - MLX

/// Apple's MLX through `mlx_lm.server` (from the mlx-lm Python package). Runs MLX-format
/// Hugging Face folders: safetensors weights plus config.json.
public struct MLXAdapter: EngineAdapter {
    public let id = "mlx"
    public let displayName = "MLX"
    public var hubFormats: Set<HubFormat> { [.mlx] }
    public let defaultPort = 8092
    public let startupTimeout: Double = 300
    public let healthPath = "/v1/models"
    public let install: InstallRecipe? = InstallRecipe(method: .uvTool, package: "mlx-lm", url: "https://github.com/ml-explore/mlx-lm")
    public init() {}

    public func detect() -> EngineInstall {
        let path = Supervisor.resolve("mlx_lm.server", path: ProcessInfo.processInfo.environment["PATH"] ?? "")
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        guard model.format == .safetensors, Files.isDirectory(atPath: model.path),
              Files.isFile(atPath: model.path + "/config.json"),
              Files.walkFiles(model.path).contains(where: { $0.hasSuffix(".safetensors") }) else {
            return .incompatible("MLX runs model folders with safetensors weights and a config.json; use llama.cpp for GGUF files.")
        }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String { model.path }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        let args = ["--model", model.path, "--host", "127.0.0.1", "--port", String(port)] + options.extraArguments
        return LaunchSpec(executable: detect().executablePath ?? "mlx_lm.server", arguments: args)
    }
}

// MARK: - Muse Inference

/// Meta's own engine for Muse models (`muse-inference`, a Python tool installed with uv). Its models are
/// ExecuTorch exports: a `.pte` file in a folder per variant (text only, or text and vision), downloaded
/// from Hugging Face into the usual cache, where Ghost State finds them. It serves the OpenAI API itself
/// and uses its own draft model for speculative decoding when the export includes one.
public struct MuseInferenceAdapter: EngineAdapter {
    public let id = "muse"
    public let displayName = "Muse Inference"
    public var hubFormats: Set<HubFormat> { [.muse] }
    public let defaultPort = 8095
    public let startupTimeout: Double = 600
    public let healthPath = "/health"
    public let install: InstallRecipe? = InstallRecipe(method: .uvTool, package: "muse-inference", url: "https://github.com/meta-models/muse-inference")
    public var hasBuiltInDraft: Bool { true }
    public init() {}

    public func detect() -> EngineInstall {
        let path = Supervisor.resolve("muse-inference", path: ProcessInfo.processInfo.environment["PATH"] ?? "")
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    /// The folders under a downloaded model that hold a `.pte` file, one per variant ("metal-int4-text-vision").
    static func variantFolders(in path: String) -> [String] {
        guard Files.isDirectory(atPath: path) else { return [] }
        let folders = Set(Files.walkFiles(path).filter { $0.hasSuffix(".pte") }.map { ($0 as NSString).deletingLastPathComponent })
        return folders.sorted()
    }

    /// The variant to serve: one that reads images when `vision` is wanted, else a text-only one, else whatever there is.
    static func chooseVariant(in path: String, vision: Bool) -> String? {
        let folders = variantFolders(in: path)
        func hasVision(_ f: String) -> Bool { (f as NSString).lastPathComponent.localizedCaseInsensitiveContains("vision") }
        return folders.first { hasVision($0) == vision } ?? folders.first
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        guard model.format == .other, !Self.variantFolders(in: model.path).isEmpty else {
            return .incompatible("Muse Inference runs Muse models in its own ExecuTorch format (.pte files); this model is \(model.format.rawValue).")
        }
        return .compatible
    }

    /// The id the server lists; it answers whatever name a request carries.
    public func servedModelName(for model: ModelRecord) -> String {
        model.name.contains("1.5") ? "glimmer_1_5" : "muse-glimmer-30B"
    }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        guard let folder = Self.chooseVariant(in: model.path, vision: options.vision ?? true) else {
            throw EngineError.incompatible("No .pte file found in \(model.name).")
        }
        var args = ["serve", "--model", folder, "--host", "127.0.0.1", "--port", String(port)]
        if let c = options.contextTokens { args += ["--context", String(c)] }
        args += options.extraArguments
        return LaunchSpec(executable: detect().executablePath ?? "muse-inference", arguments: args)
    }
}

// MARK: - ComfyUI

/// ComfyUI for image models. Starting an image model starts ComfyUI with Ghost State's model
/// folders; you then build or open a workflow in ComfyUI's own page.
public struct ComfyUIAdapter: EngineAdapter {
    public let id = "comfyui"
    public let displayName = "ComfyUI"
    public let defaultPort = 8188
    public let startupTimeout: Double = 300
    public let healthPath = "/system_stats"
    public let install: InstallRecipe? = InstallRecipe(method: .download, url: "https://www.comfy.org/download")
    public let api = EngineAPI.webApp
    let locate: @Sendable () -> ComfyUIInstall?

    public init(locate: @escaping @Sendable () -> ComfyUIInstall? = { ComfyUIInstall.find() }) { self.locate = locate }

    public func detect() -> EngineInstall {
        let found = locate()
        return EngineInstall(installed: found != nil, executablePath: found.map { $0.directory + "/main.py" })
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        model.kind == .image ? .compatible : .incompatible("ComfyUI is used here for image models.")
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        guard let install = locate() else { throw EngineError.notInstalled(displayName) }
        var args = [install.directory + "/main.py", "--listen", "127.0.0.1", "--port", String(port)]
        // Point ComfyUI at the shared model folders (Comfy Desktop keeps them outside the install).
        let shared = ComfyUIInstall.modelFolders().filter { !$0.hasPrefix(install.directory) }
        if let yaml = try? Self.writeExtraPaths(shared) { args += ["--extra-model-paths-config", yaml] }
        args += options.extraArguments
        return LaunchSpec(executable: install.python, arguments: args, workingDirectory: install.directory)
    }

    static func writeExtraPaths(_ folders: [String]) throws -> String? {
        guard !folders.isEmpty else { return nil }
        var yaml = ""
        for (i, base) in folders.enumerated() {
            yaml += "ghoststate_\(i):\n  base_path: \"\(base)\"\n"
            for (folder, _) in ComfyUIInstall.folderKinds { yaml += "  \(folder): \(folder)\n" }
        }
        let url = GhostPaths.defaultStateDirectory.appendingPathComponent("comfyui-extra-model-paths.yaml")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Files.writeAtomically(Data(yaml.utf8), to: url)
        return url.path
    }
}

// MARK: - Ollama

/// Ollama: a server with its own model store. Ghost State starts `ollama serve` if nothing is
/// listening (or uses the one already running) and loads models with keep_alive.
public struct OllamaAdapter: ServiceEngineAdapter {
    public let id = "ollama"
    public let displayName = "Ollama"
    public let defaultPort: Int
    public let startupTimeout: Double = 300
    public let install: InstallRecipe? = InstallRecipe(method: .homebrew, package: "ollama", url: "https://ollama.com/download")
    let executable: String?

    /// `executable` overrides discovery (tests use a stand-in server).
    public init(port: Int = 11434, executable: String? = nil) { self.defaultPort = port; self.executable = executable }

    public var healthPath: String { "/api/version" }

    public func detect() -> EngineInstall {
        let path = executable ?? Supervisor.resolve("ollama", path: ProcessInfo.processInfo.environment["PATH"] ?? "")
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName), model.kind != .embedding { return no }
        return model.sourceKind == .ollama ? .compatible
            : .incompatible("Ollama runs models from its own library. Pull this model with Ollama, or run it with llama.cpp.")
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }
    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        throw EngineError.requestFailed("Ollama loads models through its server.")
    }

    func url(_ port: Int, _ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    public func serverRunning(port: Int) async -> Bool { await HTTPClient.isHealthy(url(port, "/api/version")) }

    public func serverLaunchSpec(port: Int) -> LaunchSpec? {
        LaunchSpec(executable: detect().executablePath ?? "ollama", arguments: ["serve"],
                   environment: ["OLLAMA_HOST": "127.0.0.1:\(port)"])
    }

    public func load(_ model: ModelRecord, port: Int, options: LaunchOptions) async throws {
        var body: [String: JSONValue] = ["model": .string(model.name), "keep_alive": -1, "prompt": ""]
        if let ctx = options.contextTokens { body["options"] = ["num_ctx": .number(Double(ctx))] }
        let resp = try await HTTPClient.request(url(port, "/api/generate"), method: "POST", json: .object(body), timeout: startupTimeout)
        guard resp.status == 200 else {
            throw EngineError.requestFailed("Ollama could not load \(model.name): " + (resp.json?["error"]?.stringValue ?? "HTTP \(resp.status)"))
        }
    }

    public func unload(servedName: String, port: Int) async throws {
        let body: JSONValue = ["model": .string(servedName), "keep_alive": 0, "prompt": ""]
        let resp = try await HTTPClient.request(url(port, "/api/generate"), method: "POST", json: body, timeout: 60)
        guard resp.status == 200 else { throw EngineError.requestFailed("Ollama could not unload \(servedName) (HTTP \(resp.status))") }
    }

    public func loadedModels(port: Int) async -> [String]? {
        guard let resp = try? await HTTPClient.request(url(port, "/api/ps"), timeout: 3), resp.status == 200,
              case .array(let models)? = resp.json?["models"] else { return nil }
        return models.compactMap { $0["name"]?.stringValue }
    }
}

// MARK: - LM Studio

/// LM Studio through its `lms` command line tool and local server. LM Studio keeps its own
/// models, so this runs models found in LM Studio's folder.
public struct LMStudioAdapter: ServiceEngineAdapter {
    public let id = "lmstudio"
    public let displayName = "LM Studio"
    public let defaultPort = 1234
    public let startupTimeout: Double = 300
    public let install: InstallRecipe? = InstallRecipe(method: .download, url: "https://lmstudio.ai/download")
    public init() {}

    public func detect() -> EngineInstall {
        let path = Supervisor.resolve("lms", path: ProcessInfo.processInfo.environment["PATH"] ?? "")
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        return model.sourceKind == .lmstudio ? .compatible
            : .incompatible("LM Studio runs models from its own models folder. Import the file into LM Studio first, or use llama.cpp.")
    }

    /// The identifier the model is loaded under, which API clients pass as "model".
    public func servedModelName(for model: ModelRecord) -> String {
        "ghoststate/" + model.name.lowercased()
    }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        throw EngineError.requestFailed("LM Studio loads models through its server.")
    }

    func lms(_ args: [String], timeout: Double = 120) async throws -> Exec.Result {
        guard let exe = detect().executablePath else { throw EngineError.notInstalled(displayName) }
        return try await Exec.run(exe, args, timeout: timeout)
    }

    public func serverRunning(port: Int) async -> Bool {
        await HTTPClient.isHealthy(URL(string: "http://127.0.0.1:\(port)/v1/models")!)
    }

    public func startServer(port: Int) async throws {
        let r = try await lms(["server", "start", "--port", String(port), "--bind", "127.0.0.1"])
        guard r.code == 0 else { throw EngineError.requestFailed("LM Studio's server did not start:\n" + Self.clean(r.output)) }
    }

    public func stopServer(port: Int) async throws {
        _ = try await lms(["server", "stop"])
    }

    /// LM Studio names models by their path inside its models folder.
    public static func modelKey(for model: ModelRecord) -> String {
        let marker = "/.lmstudio/models/"
        if let r = model.path.range(of: marker) { return String(model.path[r.upperBound...]) }
        return model.name
    }

    /// LM Studio's own key for a file ("inkling-2-mini"), looked up in `lms ls --json` by path.
    func lmStudioKey(for model: ModelRecord) async -> String {
        let relative = Self.modelKey(for: model)
        guard let r = try? await lms(["ls", "--json"], timeout: 30), r.code == 0,
              let start = r.output.firstIndex(of: "["),
              let list = try? JSONDecoder().decode(JSONValue.self, from: Data(r.output[start...].utf8)),
              case .array(let entries) = list,
              let match = entries.first(where: { $0["path"]?.stringValue == relative }),
              let key = match["modelKey"]?.stringValue else { return relative }
        return key
    }

    public func load(_ model: ModelRecord, port: Int, options: LaunchOptions) async throws {
        var args = ["load", await lmStudioKey(for: model), "--identifier", servedModelName(for: model), "--gpu", "max", "-y"]
        if let ctx = options.contextTokens { args += ["--context-length", String(ctx)] }
        let r = try await lms(args, timeout: startupTimeout)
        guard r.code == 0 else { throw EngineError.requestFailed("LM Studio could not load \(model.name):\n" + Self.clean(r.output)) }
    }

    public func unload(servedName: String, port: Int) async throws {
        let r = try await lms(["unload", servedName])
        guard r.code == 0 else { throw EngineError.requestFailed("LM Studio could not unload \(servedName):\n" + Self.clean(r.output)) }
    }

    public func loadedModels(port: Int) async -> [String]? {
        // LM Studio's REST API reports each model's state; /v1/models lists everything downloaded.
        guard let resp = try? await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)/api/v0/models")!, timeout: 3),
              resp.status == 200, case .array(let models)? = resp.json?["data"] else { return nil }
        return models.filter { $0["state"]?.stringValue == "loaded" }.compactMap { $0["id"]?.stringValue }
    }

    /// Drops terminal colour codes and spinner lines from `lms` output.
    public static func clean(_ s: String) -> String {
        let noAnsi = s.replacingOccurrences(of: #"\u{1B}\[[0-9;?]*[A-Za-z]"#, with: "", options: .regularExpression)
        return noAnsi.split(separator: "\n").map { $0.split(separator: "\r").last.map(String.init) ?? "" }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(15).joined(separator: "\n")
    }
}

// MARK: - MLX Audio

/// mlx-audio's server: read aloud (text-to-speech: Kokoro, Qwen3-TTS…) and transcription
/// (speech-to-text: Whisper, Parakeet…) on Apple silicon, behind OpenAI's audio API. One server
/// answers for every audio model, named in each request, so it starts once and stays up for any of
/// them. Audio models are small, so it runs alongside the language model in memory.
public struct MLXAudioAdapter: EngineAdapter {
    public let id = "mlx-audio"
    public var hubFormats: Set<HubFormat> { [.mlx] }
    public func runsHubRepo(_ m: HubModel) -> Bool { m.hubFormat == .mlx && m.isAudio }
    public let displayName = "MLX Audio"
    public let defaultPort = 8094
    public let startupTimeout: Double = 120
    public let healthPath = "/v1/models"
    public let install: InstallRecipe? = InstallRecipe(method: .uvTool, package: "mlx-audio[server,tts,stt]",
                                                        url: "https://github.com/Blaizzy/mlx-audio",
                                                        arguments: ["--with", "misaki", "--with", "espeakng-loader", "--with", "num2words",
                                                                    "--with", "phonemizer-fork", "--with", "spacy", "--with", Self.englishModel,
                                                                    "--prerelease=if-necessary-or-explicit"])
    /// spaCy's small English model, which Kokoro's English pronunciation needs. misaki would fetch it
    /// with pip at first use, which a uv tool can't do. (misaki's own "en" extra also pulls a
    /// transformer plugin that breaks against the PyTorch mlx-audio installs, so its parts are listed.)
    static let englishModel = "en_core_web_sm @ https://github.com/explosion/spacy-models/releases/download/en_core_web_sm-3.8.0/en_core_web_sm-3.8.0-py3-none-any.whl"
    public var api: EngineAPI { .audio }
    public var runsAlongside: Bool { true }
    public var servesAnyModel: Bool { true }
    let executable: String?
    public init(executable: String? = nil) { self.executable = executable }

    public func detect() -> EngineInstall {
        let path = executable ?? Supervisor.resolve("mlx_audio.server", path: (ProcessInfo.processInfo.environment["PATH"] ?? "") + ":" + NSHomeDirectory() + "/.local/bin")
        return EngineInstall(installed: path.map { Files.isFile(atPath: $0) } ?? false, executablePath: path)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        guard model.kind == .speech || model.kind == .voice else {
            return .incompatible("MLX Audio runs speech-to-text and text-to-speech models.")
        }
        guard model.format == .safetensors, Files.isDirectory(atPath: model.path), Files.isFile(atPath: model.path + "/config.json") else {
            return .incompatible("MLX Audio runs MLX model folders (a config.json and safetensors weights).")
        }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String { Self.served(model) }

    /// The path mlx-audio is given for a model: a link named "stt-…" or "tts-…" to its folder.
    /// mlx-audio works out whether a model speaks or listens from words in its folder name, and a
    /// word like "base" (whisper-base) can send a speech model to its text-to-speech loader; a name
    /// that starts with the kind settles it first.
    public static func served(_ model: ModelRecord, linksIn dir: String = GhostPaths.defaultStateDirectory.appendingPathComponent("audio-links").path) -> String {
        let kind = model.kind == .voice ? "tts" : "stt"
        let link = dir + "/" + kind + "-" + (model.path as NSString).lastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) != model.path {
            try? FileManager.default.removeItem(atPath: link)
            guard (try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: model.path)) != nil else { return model.path }
        }
        return link
    }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        let logs = NSTemporaryDirectory() + "ghoststate-mlx-audio-logs"
        try? FileManager.default.createDirectory(atPath: logs, withIntermediateDirectories: true)
        return LaunchSpec(executable: detect().executablePath ?? "mlx_audio.server",
                          arguments: ["--host", "127.0.0.1", "--port", String(port), "--log-dir", logs] + options.extraArguments)
    }
}
