import Foundation

/// oMLX (github.com/jundot/omlx): an MLX server that keeps the conversations it has read on the SSD, so
/// a coding tool that sends the same long prompt again doesn't wait for it to be read again, even
/// after a restart.
///
/// Ghost State runs it with a folder of its own (`--base-path`), holding its settings, one link to the
/// model and the cache, so an oMLX the person runs themselves keeps its own settings and models.
public struct OMLXAdapter: EngineAdapter {
    public let id = "omlx"
    public let displayName = "oMLX"
    public let defaultPort = 8099
    public let startupTimeout: Double = 600
    /// 503 until the pinned model is loaded, then 200.
    public let healthPath = "/health"
    public var hubFormats: Set<HubFormat> { [.mlx] }
    /// Its Mac app has the fast kernels built in; the Homebrew build needs full Xcode for them.
    public let install: InstallRecipe? = InstallRecipe(method: .download, url: "https://github.com/jundot/omlx/releases/latest",
        terminalCommand: "brew tap jundot/omlx https://github.com/jundot/omlx && brew install jundot/omlx/omlx --with-custom-kernel")

    let home: URL
    let candidates: [String]
    public init(home: URL = GhostPaths.defaultStateDirectory.appendingPathComponent("omlx"),
                candidates: [String] = ["/Applications/oMLX.app/Contents/MacOS/omlx-cli", NSHomeDirectory() + "/Applications/oMLX.app/Contents/MacOS/omlx-cli"]) {
        self.home = home; self.candidates = candidates
    }

    /// The app's own command first: `~/.omlx/bin/omlx` only controls the server the app manages.
    public func detect() -> EngineInstall {
        let path = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
            ?? ["/opt/homebrew/bin/omlx", "/usr/local/bin/omlx", NSHomeDirectory() + "/.local/bin/omlx"].first { FileManager.default.isExecutableFile(atPath: $0) }
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        if case .incompatible = MLXAdapter().compatibility(with: model) {
            return .incompatible("oMLX runs MLX model folders (safetensors weights and a config.json); use llama.cpp for GGUF files.")
        }
        return .compatible
    }

    /// oMLX names a model after its folder. A Hugging Face cache folder is named after a commit, so the
    /// link Ghost State gives it carries the model's own name.
    public func servedModelName(for model: ModelRecord) -> String {
        let last = model.name.split(separator: "/").last.map(String.init) ?? model.name
        return String(last.map { $0.isLetter || $0.isNumber || "-_.".contains($0) ? $0 : "-" })
    }

    /// How much of the SSD the saved conversations may take: 20 GB, less when the disk is nearly full.
    public static func cacheGB(freeBytes: Int64) -> Int { max(1, min(20, Int(freeBytes / 10 / 1_000_000_000))) }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        let fm = FileManager.default, name = servedModelName(for: model)
        let models = home.appendingPathComponent("models")
        try? fm.removeItem(at: models)   // links only: the models themselves are elsewhere
        try fm.createDirectory(at: models, withIntermediateDirectories: true)
        let link = models.appendingPathComponent(name), drafting = options.drafting == true && MTPHead.isIn(model)
        if drafting, let config = MTPHead.correctedConfig(model.path) {
            // A folder of links with a settings file of its own: the model's stays as it is.
            try fm.createDirectory(at: link, withIntermediateDirectories: true)
            for f in Files.sortedEntries(model.path) where f != "config.json" && !f.hasPrefix(".") {
                try fm.createSymbolicLink(at: link.appendingPathComponent(f), withDestinationURL: URL(fileURLWithPath: model.path + "/" + f))
            }
            try write(config, to: "models/\(name)/config.json")
        } else { try fm.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: model.path)) }

        // By default any website open in a browser may call it: only its own page may.
        var settings: [String: JSONValue] = ["version": "1.0", "server": ["cors_origins": .array([.string("http://127.0.0.1:\(port)")])]]
        if let context = options.contextTokens {
            settings["sampling"] = ["max_context_window": .number(Double(context)), "max_context_window_policy": .number(Double(context))]
        }
        try write(.object(settings), to: "settings.json")
        // Pinned: loaded at start, and kept until Ghost State stops it.
        try write(["version": 1, "models": .object([name: ["is_pinned": true, "mtp_enabled": .bool(drafting)]])], to: "model_settings.json")

        let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
        let args = ["serve", "--base-path", home.path, "--model-dir", models.path, "--no-hf-cache", "--host", "127.0.0.1", "--port", String(port),
                    "--headless", "--paged-ssd-cache-dir", home.appendingPathComponent("cache").path, "--paged-ssd-cache-max-size", "\(Self.cacheGB(freeBytes: free))GB"]
        let together = options.parallel.map { ["--max-concurrent-requests", String($0)] } ?? []
        return LaunchSpec(executable: detect().executablePath ?? "omlx", arguments: args + together + options.extraArguments)
    }

    private func write(_ value: JSONValue, to file: String) throws {
        try Files.writeAtomically(try JSONEncoder().encode(value), to: home.appendingPathComponent(file))
    }

    /// Its health check turns green even when loading the pinned model failed: then nothing is loaded.
    public func isReady(port: Int) async throws -> Bool {
        guard let r = try? await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)\(healthPath)")!, timeout: 2), r.status == 200, let j = r.json else { return false }
        if j["engine_pool"]?["loaded_count"]?.numberValue == 0 { throw EngineError.requestFailed("its log below says why") }
        return true
    }

    public func liveCounters(port: Int) async -> LiveCounters? {
        guard let r = try? await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)/api/status")!, timeout: 2), r.status == 200, let j = r.json,
              let generated = j["total_completion_tokens"]?.numberValue else { return nil }
        return LiveCounters(generatedTokens: generated, promptTokens: j["total_prompt_tokens"]?.numberValue ?? 0, activeRequests: Int(j["active_requests"]?.numberValue ?? 0))
    }
}
