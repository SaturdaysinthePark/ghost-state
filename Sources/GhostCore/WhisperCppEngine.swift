import Foundation

/// whisper.cpp (github.com/ggml-org/whisper.cpp): OpenAI's Whisper speech-to-text models as single files,
/// on the Mac's GPU, with subtitles (SRT, VTT) and translation into English. Small, so it runs beside
/// the language model.
///
/// Its server lets any website open in a browser call it, down to loading any file as a model, and it has
/// no key. It can serve under a path of our choosing, though: a secret one, which only Ghost State knows.
public struct WhisperCppAdapter: EngineAdapter {
    public let id = "whispercpp"
    public let displayName = "whisper.cpp"
    public let defaultPort = 8103
    public let startupTimeout: Double = 180
    public var healthPath: String { apiPath + "/health" }
    public var apiPath: String { "/" + (EngineKeys.stored(in: stateDirectory) ?? "no-key") }
    public var api: EngineAPI { .audio }
    public var runsAlongside: Bool { true }
    public let install: InstallRecipe? = InstallRecipe(method: .homebrew, package: "whisper.cpp", url: "https://github.com/ggml-org/whisper.cpp")
    public var hubFormats: Set<HubFormat> { [.whisper] }
    public func runsHubRepo(_ m: HubModel) -> Bool { m.hubFormat == .whisper }

    let stateDirectory: URL
    let executable: String?
    public init(stateDirectory: URL = GhostPaths.defaultStateDirectory, executable: String? = nil) { self.stateDirectory = stateDirectory; self.executable = executable }

    public func detect() -> EngineInstall {
        let path = executable ?? Supervisor.resolve("whisper-server", path: ProcessInfo.processInfo.environment["PATH"] ?? "")
        return EngineInstall(installed: path != nil, executablePath: path)
    }

    /// The repository with every size of the model, by whisper.cpp's authors.
    public static let repo = "ggerganov/whisper.cpp"

    /// Whether a file is a Whisper model in whisper.cpp's format, by its first bytes. (Its small
    /// voice-activity models start the same way: those are told by name.)
    public static func isModel(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        guard name.hasSuffix(".bin"), !name.contains("silero"), !name.contains("for-tests"), Files.size(atPath: path) > 1 << 20,
              let f = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? f.close() }
        return (try? f.read(upToCount: 4)) == Data("lmgg".utf8)
    }

    /// "ggml-large-v3-turbo-q5_0.bin" → "whisper-large-v3-turbo-q5_0".
    static func modelName(file: String) -> String {
        var n = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        if n.lowercased().hasPrefix("ggml-") { n.removeFirst(5) }
        return n.lowercased().contains("whisper") ? n : "whisper-" + n
    }

    /// Models named ".en" know English only; the others can tell which language they hear.
    public static func englishOnly(_ name: String) -> Bool { name.range(of: #"\.en($|[-.])"#, options: .regularExpression) != nil }

    /// Why this model can't put speech into English, or nil when it can. Asked anyway, a turbo model writes
    /// down the original language and calls it done.
    public static func cannotTranslate(_ name: String) -> String? {
        let other = "Use one such as whisper-small, whisper-medium or whisper-large-v3 (Discover, \"whisper\")."
        if englishOnly(name) { return "\(name) knows English only. \(other)" }
        return name.lowercased().contains("turbo") ? "\(name) can't translate: Whisper's turbo models were made for transcribing only. \(other)" : nil
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        guard model.kind == .speech else { return .incompatible("whisper.cpp runs speech-to-text models.") }
        guard Self.isModel(model.path) else { return .incompatible("whisper.cpp runs its own single-file models (ggml-….bin). MLX Audio runs speech models in MLX format.") }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        guard EngineKeys.stored(in: stateDirectory) != nil else { throw EngineError.requestFailed("whisper.cpp's private address could not be saved in \(stateDirectory.path).") }
        // It answers in English unless told otherwise: let it listen for the language first.
        let args = ["-m", model.path, "--host", "127.0.0.1", "--port", String(port), "--request-path", apiPath, "--inference-path", "/audio/transcriptions",
                    "-l", Self.englishOnly(model.name) ? "en" : "auto"]
        // It serves files from a folder "public" where it runs: give it an empty place.
        let folder = stateDirectory.appendingPathComponent("whisper")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return LaunchSpec(executable: detect().executablePath ?? "whisper-server", arguments: args + options.extraArguments, workingDirectory: folder.path)
    }
}

/// Sound as whisper.cpp reads it. It takes WAV, MP3, FLAC and Ogg Vorbis; phones and Voice Memos record
/// M4A, which macOS converts.
enum SpeechAudio {
    static func readable(_ d: Data) -> Bool {
        let b = [UInt8](d.prefix(64))
        guard b.count >= 12 else { return false }
        if b.starts(with: Array("RIFF".utf8)) || b.starts(with: Array("fLaC".utf8)) || b.starts(with: Array("ID3".utf8)) { return true }
        if b.starts(with: Array("OggS".utf8)) { return Data(b).range(of: Data("vorbis".utf8)) != nil }
        return b[0] == 0xFF && b[1] & 0xE0 == 0xE0 && b[1] & 0x06 != 0   // an MP3 frame, not AAC's
    }

    /// 16 kHz mono WAV, or nil when macOS can't read it either.
    static func wav(_ data: Data) async -> Data? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ghoststate-audio-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("in.\(suffix(data))"), out = dir.appendingPathComponent("out.wav")
        guard (try? data.write(to: source)) != nil,
              let r = try? await Exec.run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", source.path, out.path], timeout: 300), r.code == 0 else { return nil }
        return try? Data(contentsOf: out)
    }

    /// afconvert goes by the name's ending for some kinds.
    private static func suffix(_ d: Data) -> String {
        let b = d.prefix(12)
        if b.dropFirst(4).starts(with: Data("ftyp".utf8)) { return "m4a" }
        if b.starts(with: Data("caff".utf8)) { return "caf" }
        if b.starts(with: Data("FORM".utf8)) { return "aiff" }
        if b.starts(with: Data("OggS".utf8)) { return "ogg" }
        return b.first == 0xFF ? "aac" : "audio"
    }
}
