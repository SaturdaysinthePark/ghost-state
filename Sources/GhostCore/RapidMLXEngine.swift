import Foundation

/// Rapid-MLX (github.com/raullenchai/Rapid-MLX): a server for many kinds of MLX model, made for coding tools.
///
/// Offered, never picked by itself: MLX and Splash come first (EngineChoice) unless the person chooses it or
/// has measured it fastest. It sends usage reports unless told not to, so Ghost State always tells it not to.
public struct RapidMLXAdapter: EngineAdapter {
    public let id = "rapidmlx"
    public let displayName = "Rapid-MLX"
    public let defaultPort = 8104
    public let startupTimeout: Double = 600
    /// 503 while the model loads and warms up, then 200.
    public let healthPath = "/health/ready"
    public var hubFormats: Set<HubFormat> { [.mlx] }
    /// With uv it gets a folder of its own. Homebrew's build brings PyTorch and FFmpeg, and upgrades libraries other tools share.
    public let install: InstallRecipe? = InstallRecipe(method: .uvTool, package: "rapid-mlx", url: "https://github.com/raullenchai/Rapid-MLX")

    let stateDirectory: URL
    let executable: String?
    let memoryBytes: UInt64
    public init(stateDirectory: URL = GhostPaths.defaultStateDirectory, executable: String? = nil, memoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) {
        self.stateDirectory = stateDirectory; self.executable = executable; self.memoryBytes = memoryBytes
    }

    public func detect() -> EngineInstall {
        let path = executable ?? Supervisor.resolve("rapid-mlx", path: (ProcessInfo.processInfo.environment["PATH"] ?? "") + ":" + NSHomeDirectory() + "/.local/bin")
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        if case .incompatible = MLXAdapter().compatibility(with: model) {
            return .incompatible("Rapid-MLX runs MLX model folders (safetensors weights and a config.json); use llama.cpp for GGUF files.")
        }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }

    /// Any program on the Mac could otherwise use it without going through Ghost State.
    public var requestKey: String? { EngineKeys.stored(in: stateDirectory) }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        guard let key = requestKey else { throw EngineError.requestFailed("The key for Rapid-MLX could not be saved in \(stateDirectory.path).") }
        // It saves gigabytes of read prompts when it stops, and fetches models it is asked for: neither is wanted here.
        var args = ["serve", model.path, "--host", "127.0.0.1", "--port", String(port), "--served-model-name", servedModelName(for: model),
                    "--disable-model-downloads", "--disable-disk-caches"]
        if let context = options.contextTokens { args += ["--context-length", String(context)] }
        if let n = options.parallel { args += ["--max-num-seqs", String(n)] }
        if Self.tableOnDisk(model, memoryBytes: memoryBytes) { args.append("--ssd-offload") }
        return LaunchSpec(executable: detect().executablePath ?? "rapid-mlx", arguments: args + options.extraArguments,
                          environment: ["RAPID_MLX_API_KEY": key, "RAPID_MLX_TELEMETRY": "0", "DO_NOT_TRACK": "1", "HF_HUB_OFFLINE": "1"])
    }

    /// Qwen4 has a table of word pieces, a third of its size, that can be read from the SSD as needed. Kept in
    /// memory it leaves a 36 GB Mac no room for prompts, so it stays on the SSD unless there is plenty.
    public static func tableOnDisk(_ model: ModelRecord, memoryBytes: UInt64) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: model.path + "/config.json")),
              let type = (try? JSONDecoder().decode(JSONValue.self, from: data))?["model_type"]?.stringValue else { return false }
        return type.hasPrefix("qwen4") && Double(model.sizeBytes) > Double(memoryBytes) * 0.55
    }

    public func liveCounters(port: Int) async -> LiveCounters? {
        guard let r = try? await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)/v1/status")!, timeout: 2), r.status == 200, let j = r.json,
              let generated = j["total_completion_tokens"]?.numberValue else { return nil }
        return LiveCounters(generatedTokens: generated, promptTokens: j["total_prompt_tokens"]?.numberValue ?? 0, activeRequests: Int(j["num_running"]?.numberValue ?? 0))
    }
}
