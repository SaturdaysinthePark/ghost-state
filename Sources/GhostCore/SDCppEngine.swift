import Foundation

/// stable-diffusion.cpp (github.com/leejet/stable-diffusion.cpp): makes pictures with GGUF and
/// safetensors image models on the Mac's GPU, from the same family of code as llama.cpp. Its server
/// takes a picture as a job that reports its steps, shows an early view of it and can be cancelled.
public struct SDCppAdapter: ReleaseEngine {
    public let id = "sdcpp"
    public let displayName = "stable-diffusion.cpp"
    public let defaultPort = 8101
    public let startupTimeout: Double = 300
    /// Answers once the model's files are loaded (`--eager-load`). It turns web pages away by itself.
    public let healthPath = "/sdcpp/v1/capabilities"
    public var api: EngineAPI { .images }
    static let repo = "leejet/stable-diffusion.cpp"
    public let install: InstallRecipe? = InstallRecipe(method: .release, package: Self.repo, url: "https://github.com/\(Self.repo)/releases")

    public var hubFormats: Set<HubFormat> { [.gguf] }
    public func runsHubRepo(_ m: HubModel) -> Bool { m.hubFormat == .gguf && m.isImage }

    let home: String
    public init(home: String = GhostPaths.appsRoot + "/engines/sdcpp") { self.home = home }

    public var release: ReleaseSource {
        ReleaseSource(repo: Self.repo, publisher: displayName, asset: #"-bin-Darwin-macOS-[0-9.]+-arm64\.zip$"#, program: "sd-server", probe: ["--help"],
                      home: home, buildsPerUpdate: 60)
    }

    public func detect() -> EngineInstall {
        guard let current = release.current(), Files.isFile(atPath: current.executable) else { return EngineInstall(installed: false, executablePath: nil) }
        return EngineInstall(installed: true, executablePath: current.executable)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        guard model.kind == .image else { return .incompatible("\(displayName) runs image models.") }
        guard !Files.isDirectory(atPath: model.path), model.format == .gguf || model.format == .safetensors else {
            return .incompatible("\(displayName) runs single GGUF or safetensors files; this is a folder of parts.")
        }
        guard let set = ImageModelSet.of(model) else {
            return .incompatible("Ghost State doesn't know which files this image model needs. It runs \(ImageModelSet.names(on: id)).")
        }
        let missing = set.missing(for: model)
        guard missing.isEmpty else {
            return .incompatible("\(set.name) also needs its \(missing.map { $0.role.label.lowercased() }.joined(separator: " and ")): \(missing.map(\.file.name).joined(separator: ", ")).")
        }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        if case .incompatible(let why) = compatibility(with: model) { throw EngineError.incompatible(why) }
        // It looks for models and writes its scripts' output where it runs: a folder of its own.
        let folder = home + "/work"
        try FileManager.default.createDirectory(atPath: folder + "/models", withIntermediateDirectories: true)
        var args = ["--diffusion-model", model.path]
        for (role, flag) in [(ImageModelSet.Role.textEncoder, "--llm"), (.decoder, "--vae")] {
            if let path = model.companions.imageParts[role.rawValue] { args += [flag, path] }
        }
        args += ["--listen-ip", "127.0.0.1", "--listen-port", String(port), "--eager-load", "--no-media-view"]
        return LaunchSpec(executable: detect().executablePath ?? "sd-server", arguments: args + options.extraArguments, workingDirectory: folder)
    }
}
