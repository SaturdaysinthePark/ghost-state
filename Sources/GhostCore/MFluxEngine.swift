import Foundation

/// mflux (github.com/mflux-community/mflux): image models in Apple's MLX format, each a folder with all its
/// parts, so there is nothing to match up. Ghost State runs it with a small server of its own (MFluxServer).
public struct MFluxAdapter: EngineAdapter {
    public let id = "mflux"
    public let displayName = "mflux"
    public let defaultPort = 8102
    public let startupTimeout: Double = 420
    /// Answers once the model is loaded.
    public let healthPath = "/sdcpp/v1/capabilities"
    public var api: EngineAPI { .images }
    public let install: InstallRecipe? = InstallRecipe(method: .uvTool, package: "mflux", url: "https://github.com/mflux-community/mflux")
    public var hubFormats: Set<HubFormat> { [.mflux] }
    public func runsHubRepo(_ m: HubModel) -> Bool { m.hubFormat == .mflux }

    let stateDirectory: URL
    /// The Python mflux is installed in; tests give their own.
    let python: String?
    public init(stateDirectory: URL = GhostPaths.defaultStateDirectory, python: String? = nil) { self.stateDirectory = stateDirectory; self.python = python }

    public func detect() -> EngineInstall {
        if let python { return EngineInstall(installed: true, executablePath: python) }
        let command = Supervisor.resolve("mflux-generate", path: (ProcessInfo.processInfo.environment["PATH"] ?? "") + ":" + NSHomeDirectory() + "/.local/bin")
        // The command is a link into the tool's own environment; its Python is beside the real file.
        let found = command.map { (Files.realPath($0) as NSString).deletingLastPathComponent + "/python" }
        guard let found, FileManager.default.isExecutableFile(atPath: found) else { return EngineInstall(installed: false, executablePath: nil) }
        return EngineInstall(installed: true, executablePath: found)
    }

    /// Whether `folder` holds a model mflux saved: numbered weight files for the part that draws, beside its other parts.
    public static func isModel(_ folder: String) -> Bool {
        Files.isFile(atPath: folder + "/transformer/0.safetensors") && Files.isDirectory(atPath: folder + "/vae") && Files.isDirectory(atPath: folder + "/text_encoder")
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        guard model.kind == .image else { return .incompatible("mflux runs image models.") }
        guard Self.isModel(model.path) else { return .incompatible("mflux runs image models saved in its own format, usually with “mflux” or “MLX” in their name.") }
        guard ImageModelSet.of(model)?.engine == id else {
            return .incompatible("Ghost State doesn't know this mflux model's settings yet. On mflux it runs \(ImageModelSet.names(on: id)).")
        }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }
    public var requestKey: String? { EngineKeys.stored(in: stateDirectory) }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        if case .incompatible(let why) = compatibility(with: model) { throw EngineError.incompatible(why) }
        guard let key = requestKey, let set = ImageModelSet.of(model) else { throw EngineError.requestFailed("The key for mflux could not be saved in \(stateDirectory.path).") }
        let script = stateDirectory.appendingPathComponent("mflux/server.py")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Files.writeAtomically(Data(MFluxServer.source.utf8), to: script)
        // -I: nothing from the folder it runs in or the person's own Python settings gets loaded.
        // Offline: a missing part is an error that says so, never a quiet download.
        return LaunchSpec(executable: detect().executablePath ?? "python3",
                          arguments: ["-I", script.path, "--model", model.path, "--family", set.family, "--port", String(port)] + options.extraArguments,
                          environment: ["GHOSTSTATE_ENGINE_KEY": key, "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1", "PYTHONUNBUFFERED": "1"])
    }
}
