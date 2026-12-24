import Foundation

/// llama.cpp with Loyal AI's small change, for Loyal 6GB and copies of it. Their weights are stored in a
/// rotated form ("explicit-post" signs) that ordinary llama.cpp and Splash refuse. It is llama.cpp's
/// `llama-server` with the same flags; scripts/build-loyal-llamacpp.sh makes it.
public struct LoyalAdapter: ReleaseEngine {
    public static let engineID = "loyal"
    public let id = LoyalAdapter.engineID
    public let displayName = "Loyal llama.cpp"
    public let defaultPort = 8100
    public let startupTimeout: Double = 300
    public let healthPath = "/health"
    public var runsSeveral: Bool { true }
    /// No build is published yet, so there is nothing to install or update from: a copy built here is used as it is.
    public static let published = false
    public var install: InstallRecipe? {
        Self.published ? InstallRecipe(method: .release, package: Self.repo, url: "https://github.com/\(Self.repo)/releases") : nil
    }
    static let repo = "SaturdaysinthePark/loyal-llama.cpp"
    let home: String
    public init(home: String = GhostPaths.appsRoot + "/engines/loyal") { self.home = home }
    public var release: ReleaseSource {
        ReleaseSource(repo: Self.repo, publisher: displayName, asset: #"-bin-macos-arm64\.tar\.gz$"#, program: "llama-server", probe: ["--version"], home: home)
    }

    /// Whether to list it at all: only where it is, or can be, installed.
    public var offered: Bool { Self.published || detect().installed }

    public func detect() -> EngineInstall {
        let path = release.current().map(\.executable).flatMap { Files.isFile(atPath: $0) ? $0 : nil }
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    /// The files only this build reads. Standard ones stay with llama.cpp and Splash.
    public func compatibility(with model: ModelRecord) -> Compatibility {
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        guard model.format == .gguf, model.sourceKind != .ollama, Self.reads(model.customTensorTypes) else {
            return .incompatible("\(displayName) is only for Loyal 6GB and copies of it. Other models run on llama.cpp or Splash.")
        }
        return .compatible
    }

    /// Whether a file with these markers is one of them (current llama.cpp reads type 143 itself).
    public static func reads(_ types: [Int]) -> Bool {
        types.contains(GGUFHeader.loyalRotation) && types.allSatisfy { $0 == GGUFHeader.loyalRotation || $0 == 143 }
    }

    /// Before a download is opened, Loyal 6GB and its copies are known by name or by the model they say they came from.
    public func runsHubRepo(_ m: HubModel) -> Bool { m.hubFormat == .gguf && Self.isLoyal(m) }
    public static func isLoyal(_ m: HubModel) -> Bool {
        ([m.id] + (m.tags ?? []).filter { $0.hasPrefix("base_model:") }).contains { $0.lowercased().contains("loyal-6gb") }
    }

    /// The same repository without the marks above, to ask what ordinary engines make of it: some copies are ordinary files.
    public static func asOrdinary(_ m: HubModel) -> HubModel {
        var o = m
        o.id = "copy/" + m.id.lowercased().replacingOccurrences(of: "loyal-6gb", with: "model").replacingOccurrences(of: "/", with: "-")
        o.tags = m.tags?.filter { !$0.hasPrefix("base_model:") }
        return o
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        var spec = try LlamaCppAdapter().launchSpec(for: model, port: port, options: options)
        spec.executable = detect().executablePath ?? "llama-server"
        // What Loyal recommends where a request doesn't say.
        spec.arguments += ["--temp", "1.0", "--top-p", "0.95", "--top-k", "20", "--min-p", "0", "--presence-penalty", "1.5"]
        return spec
    }

    public func acceptsDraft(_ draft: ModelRecord) -> Bool { draft.format == .gguf && Files.isFile(atPath: draft.path) }
    public func liveCounters(port: Int) async -> LiveCounters? { await LlamaCppAdapter().liveCounters(port: port) }
}
