import Foundation

/// mlx-vlm (github.com/Blaizzy/mlx-vlm): MLX models that take pictures or sound with the text, which
/// mlx-lm runs as text only.
public struct MLXVLMAdapter: EngineAdapter {
    public let id = "mlx-vlm"
    public let displayName = "MLX Vision"
    public var runsSeveral: Bool { true }
    public let defaultPort = 8100
    public let startupTimeout: Double = 300
    public let healthPath = "/health"
    public let install: InstallRecipe? = InstallRecipe(method: .uvTool, package: "mlx-vlm", url: "https://github.com/Blaizzy/mlx-vlm")
    let stateDirectory: URL
    public init(stateDirectory: URL = GhostPaths.defaultStateDirectory) { self.stateDirectory = stateDirectory }

    public func detect() -> EngineInstall {
        let path = Supervisor.resolve("mlx_vlm.server", path: (ProcessInfo.processInfo.environment["PATH"] ?? "") + ":" + NSHomeDirectory() + "/.local/bin")
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        let base = MLXAdapter().compatibility(with: model)
        guard base.isCompatible else { return base }
        return Self.takesMedia(model.path) ? .compatible : .incompatible("This model reads text only; MLX runs it.")
    }

    /// Whether an MLX model folder has a part that reads images or sound, by its config.json.
    public static func takesMedia(_ folder: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: folder + "/config.json")),
              case .object(let config)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { return false }
        return ["vision_config", "audio_config", "vision_tower", "mm_vision_tower"].contains { key in
            switch config[key] { case nil, .null?: false; default: true }
        }
    }

    public func runsHubRepo(_ m: HubModel) -> Bool { m.hubFormat == .mlx && !m.isAudio && !m.isImage && HubFacts(model: m).capabilities.contains(.vision) && MLXModelTypes.loads(m.modelType) }

    public func servedModelName(for model: ModelRecord) -> String { model.path }

    /// mlx-vlm lets any website open in a browser call it and has no switch for that, only a key. So it
    /// always gets one, which Ghost State adds to its own requests (EngineKeys).
    public var requestKey: String? { EngineKeys.stored(in: stateDirectory) }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        guard let key = requestKey else { throw EngineError.requestFailed("The key for MLX Vision could not be saved in \(stateDirectory.path).") }
        var args = ["--model", model.path, "--host", "127.0.0.1", "--port", String(port)]
        if let context = options.contextTokens { args += ["--max-kv-size", String(context)] }
        if let n = options.parallel { args += ["--max-num-seqs", String(n)] }
        // In the environment, not the arguments: any program can read another's arguments.
        return LaunchSpec(executable: detect().executablePath ?? "mlx_vlm.server", arguments: args + options.extraArguments,
                          environment: ["MLX_VLM_SERVER_API_KEY": key])
    }

    /// It answers before the model is loaded, and says when loading failed.
    public func isReady(port: Int) async throws -> Bool {
        guard let r = try? await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)\(healthPath)")!, timeout: 2), r.status == 200, let j = r.json else { return false }
        return try Self.readiness(j)
    }

    public static func readiness(_ health: JSONValue) throws -> Bool {
        if case .object(let failures)? = health["preload_failures"], let why = failures.values.first {
            throw EngineError.requestFailed(why["error"]?.stringValue ?? "the model could not be loaded")
        }
        return health["preload_in_progress"]?.boolValue != true && health["loaded_model"]?.stringValue != nil
    }
}

/// Keys for engines that need one, by port. HTTPClient adds them to requests to this Mac, so nothing
/// that talks to an engine has to know which of them want a key.
public enum EngineKeys {
    private static let keys = LockedBox<[Int: String]>([:])
    public static func set(_ key: String?, port: Int) { keys.update { $0[port] = key } }

    static func authorize(_ request: inout URLRequest) {
        guard let url = request.url, url.host == "127.0.0.1", let port = url.port, let key = keys.get()[port],
              request.value(forHTTPHeaderField: "Authorization") == nil else { return }
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
    }

    /// One random key per Mac, readable by this user only. Kept, so a new helper can still talk to an
    /// engine the last one started.
    static func stored(in dir: URL) -> String? {
        let file = dir.appendingPathComponent("engine-key")
        if let k = try? String(contentsOf: file, encoding: .utf8), k.count >= 32 { return k }
        let key = (0..<4).map { _ in String(UInt64.random(in: .min ... .max), radix: 16) }.joined()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: file.path, contents: Data(key.utf8), attributes: [.posixPermissions: 0o600]) else { return nil }
        return key
    }
}
