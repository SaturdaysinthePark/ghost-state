import Foundation

/// llama.cpp with Loyal AI's change for its small Puli files (TQ1_G, GGUF tensor type 144). It is the
/// llama.cpp version that change was made for (b13449), so it is a build of its own, apart from LoyalAdapter's:
/// `scripts/build-loyal-llamacpp.sh puli` makes it. Puli's ordinary GGUF files run on llama.cpp.
public struct PuliAdapter: ReleaseEngine {
    public static let engineID = "puli"
    public let id = PuliAdapter.engineID
    public let displayName = "Loyal Puli llama.cpp"
    public let defaultPort = 8106
    public let startupTimeout: Double = 300
    public let healthPath = "/health"
    public var runsSeveral: Bool { true }
    /// Not published, like LoyalAdapter's: a copy built here is used as it is.
    public var install: InstallRecipe? { nil }
    let home: String
    public init(home: String = GhostPaths.appsRoot + "/engines/puli") { self.home = home }
    public var release: ReleaseSource {
        ReleaseSource(repo: LoyalAdapter.repo, publisher: displayName, asset: #"-puli.*-bin-macos-arm64\.tar\.gz$"#, program: "llama-server", probe: ["--version"], home: home)
    }
    public var offered: Bool { detect().installed }

    public func detect() -> EngineInstall {
        let path = release.current().map(\.executable).flatMap { Files.isFile(atPath: $0) ? $0 : nil }
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        guard model.format == .gguf, model.sourceKind != .ollama, Self.reads(model.customTensorTypes) else {
            return .incompatible("\(displayName) is only for Loyal's small Puli files (TQ1_G). Other models run on llama.cpp or Splash.")
        }
        return .compatible
    }
    public static func reads(_ types: [Int]) -> Bool { types == [144] }
    /// Discover learns which repositories have these files from their names, then from their headers.
    public func runsHubRepo(_ m: HubModel) -> Bool { false }

    public func servedModelName(for model: ModelRecord) -> String { model.name }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        var spec = try LlamaCppAdapter().launchSpec(for: model, port: port, options: options)
        spec.executable = detect().executablePath ?? "llama-server"
        // Puli 1.5's own settings, where a request doesn't say.
        spec.arguments += ["--temp", "1.0", "--top-p", "0.95", "--top-k", "64"]
        return spec
    }

    public func acceptsDraft(_ draft: ModelRecord) -> Bool { false }
    public func liveCounters(port: Int) async -> LiveCounters? { await LlamaCppAdapter().liveCounters(port: port) }
}

/// The credit a model's licence asks for while it is in use: beside the model in Chat, and with each answer
/// the router gives. Loyal's Puli models ask for one.
public enum ModelCredit {
    public static let header = "X-Model-Credit"
    public static func of(_ model: String) -> String? {
        guard model.lowercased().contains("puli") else { return nil }
        return "Powered by Loyal Puli\(model.contains("1.5") ? " 1.5" : "") by Loyal"
    }
}
