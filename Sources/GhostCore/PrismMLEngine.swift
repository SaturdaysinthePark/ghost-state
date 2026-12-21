import Foundation

/// PrismML's fork of llama.cpp: the runtime for their Bonsai and Ternary Bonsai models and the community
/// versions of them, which are stored in formats (PTQ1_0, PQ2_0) that stock llama.cpp cannot all read.
/// It is llama.cpp's `llama-server` with the same flags, so it starts exactly like the llama.cpp engine;
/// what differs is where it comes from (a release archive PrismML publishes on GitHub, unpacked into
/// ~/.ghoststate/engines/prismml) and which files it is offered for.
public struct PrismMLAdapter: ReleaseEngine {
    public let id = "prismml"
    public let displayName = "PrismML llama.cpp"
    public let defaultPort = 8096
    public let startupTimeout: Double = 300
    public let healthPath = "/health"
    public var hubFormats: Set<HubFormat> { [] }
    public let install: InstallRecipe? = InstallRecipe(method: .release, package: PrismMLRelease.repo,
                                                       url: "https://github.com/\(PrismMLRelease.repo)/releases")
    /// Where it is unpacked; tests point this at a temporary folder.
    let home: String
    public init(home: String = PrismMLRelease.defaultHome) { self.home = home }
    public var release: ReleaseSource { PrismMLRelease.source(home: home) }

    public func detect() -> EngineInstall {
        guard let current = release.current(), Files.isFile(atPath: current.executable) else {
            return EngineInstall(installed: false, executablePath: nil)
        }
        return EngineInstall(installed: true, executablePath: current.executable)
    }

    /// Files in PrismML's own formats, which only this build reads. Standard files stay with llama.cpp and Splash.
    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        guard model.format == .gguf else { return .incompatible("\(displayName) runs GGUF files; this model is \(model.format.rawValue).") }
        if model.path.hasSuffix(".gguf_file") || model.name.localizedCaseInsensitiveContains("engram") || model.name.lowercased().hasPrefix("mmproj") {
            return .incompatible("This file is used alongside a model, not a model on its own.")
        }
        let types = Set(model.customTensorTypes)
        guard !types.isEmpty else {
            return .incompatible("\(displayName) is for PrismML's own formats (PTQ1_0, PQ2_0). This file uses standard ones, which llama.cpp runs.")
        }
        let unknown = types.subtracting(GGUFHeader.prismMLTypes.keys)
        guard unknown.isEmpty else {
            return .incompatible("This file also uses a format this build doesn't have (type \(unknown.sorted().map(String.init).joined(separator: ", "))): it needs a patched build.")
        }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }

    /// llama-server, with llama.cpp's flags.
    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        var spec = try LlamaCppAdapter().launchSpec(for: model, port: port, options: options)
        spec.executable = detect().executablePath ?? "llama-server"
        return spec
    }

    public func acceptsDraft(_ draft: ModelRecord) -> Bool { draft.format == .gguf && Files.isFile(atPath: draft.path) }
    public func liveCounters(port: Int) async -> LiveCounters? { await LlamaCppAdapter().liveCounters(port: port) }
}

public enum PrismMLRelease {
    public static let repo = "PrismML-Eng/llama.cpp"
    public static var defaultHome: String { GhostPaths.appsRoot + "/engines/prismml" }
    /// The Apple Silicon archive, not the KleidiAI variant.
    public static func source(home: String = defaultHome) -> ReleaseSource {
        ReleaseSource(repo: repo, publisher: "PrismML", asset: #"-bin-macos-arm64\.tar\.gz$"#, program: "llama-server", probe: ["--version"], home: home)
    }
}
