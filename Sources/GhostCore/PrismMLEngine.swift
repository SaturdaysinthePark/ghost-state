import CryptoKit
import Foundation

/// PrismML's fork of llama.cpp: the runtime for their Bonsai and Ternary Bonsai models and the community
/// versions of them, which are stored in formats (PTQ1_0, PQ2_0) that stock llama.cpp cannot all read.
/// It is llama.cpp's `llama-server` with the same flags, so it starts exactly like the llama.cpp engine;
/// what differs is where it comes from (a release archive PrismML publishes on GitHub, unpacked into
/// ~/.ghoststate/engines/prismml) and which files it is offered for.
public struct PrismMLAdapter: EngineAdapter {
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

    public func detect() -> EngineInstall {
        guard let current = PrismMLRelease.current(home: home), Files.isFile(atPath: current.executable) else {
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

/// Finding, downloading and unpacking PrismML's release builds.
public enum PrismMLRelease {
    public static let repo = "PrismML-Eng/llama.cpp"
    public static var defaultHome: String { GhostPaths.appsRoot + "/engines/prismml" }

    /// What is installed: its release tag and the llama-server inside it.
    public struct Installed: Codable, Sendable, Hashable {
        public var tag: String
        public var executable: String
        public init(tag: String, executable: String) { self.tag = tag; self.executable = executable }
    }

    public static func current(home: String) -> Installed? {
        guard let data = FileManager.default.contents(atPath: home + "/current.json") else { return nil }
        return try? JSONDecoder().decode(Installed.self, from: data)
    }

    /// A published release and its Apple Silicon archive.
    public struct Release: Sendable, Hashable {
        public var tag: String
        public var url: URL
        public var size: Int64
        /// SHA-256 GitHub reports for the archive, when it does.
        public var sha256: String?
    }

    /// Picks the Apple Silicon archive (not the KleidiAI variant) from GitHub's release list, newest first.
    public static func parse(_ data: Data) -> Release? {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data), case .array(let releases) = json else { return nil }
        for r in releases {
            guard r["draft"] != .bool(true), let tag = r["tag_name"]?.stringValue, case .array(let assets)? = r["assets"] else { continue }
            for a in assets {
                guard let name = a["name"]?.stringValue, name.hasSuffix("-bin-macos-arm64.tar.gz"),
                      let url = a["browser_download_url"]?.stringValue.flatMap(URL.init(string:)) else { continue }
                var sha = a["digest"]?.stringValue
                if let s = sha, s.hasPrefix("sha256:") { sha = String(s.dropFirst(7)) } else { sha = nil }
                return Release(tag: tag, url: url, size: Int64(a["size"]?.numberValue ?? 0), sha256: sha)
            }
        }
        return nil
    }

    public static func latest(api: URL = URL(string: "https://api.github.com")!) async throws -> Release {
        let url = api.appendingPathComponent("repos/\(repo)/releases").appending(queryItems: [URLQueryItem(name: "per_page", value: "8")])
        let data = try await Hub.get(url)
        guard let release = parse(data) else {
            throw EngineError.requestFailed("PrismML has no Apple Silicon build in its latest releases (\(url.absoluteString)).")
        }
        return release
    }

    /// Downloads `release`, checks it, unpacks it beside any older one and switches to it. The older
    /// copy is removed once the new one has been started once (`llama-server --version`).
    public static func install(_ release: Release, home: String, log: URL? = nil) async throws -> Installed {
        let fm = FileManager.default
        let versions = home + "/versions"
        let dest = versions + "/" + release.tag
        try fm.createDirectory(atPath: versions, withIntermediateDirectories: true)
        var request = URLRequest(url: release.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300)
        request.setValue("GhostState/\(ghostStateVersion)", forHTTPHeaderField: "User-Agent")
        let (tmp, response) = try await URLSession.shared.download(for: request)
        defer { try? fm.removeItem(at: tmp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw EngineError.requestFailed("Downloading \(release.url.lastPathComponent) failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        if let want = release.sha256 {
            let handle = try FileHandle(forReadingFrom: tmp)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            let got = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard got == want.lowercased() else {
                throw EngineError.requestFailed("The download did not match the checksum GitHub lists (expected \(want.prefix(12))…, got \(got.prefix(12))…). Nothing was installed.")
            }
        }
        try? fm.removeItem(atPath: dest)
        try fm.createDirectory(atPath: dest, withIntermediateDirectories: true)
        let tar = try await Exec.run("/usr/bin/tar", ["-xzf", tmp.path, "-C", dest], timeout: 120)
        if let log { try? Files.writeAtomically(Data(tar.output.utf8), to: log) }
        guard tar.code == 0 else { throw EngineError.requestFailed("Unpacking the PrismML build failed:\n\(tar.output)") }
        guard let exe = findServer(in: dest) else {
            throw EngineError.requestFailed("The PrismML archive has no llama-server in it.")
        }
        chmod(exe, 0o755)
        // Prove the unpacked build starts before switching to it.
        let probe = try await Exec.run(exe, ["--version"], timeout: 30)
        guard probe.code == 0 else {
            try? fm.removeItem(atPath: dest)
            throw EngineError.requestFailed("The PrismML build was downloaded but does not run on this Mac:\n\(probe.output.split(separator: "\n").suffix(8).joined(separator: "\n"))")
        }
        let installed = Installed(tag: release.tag, executable: exe)
        try Files.writeAtomically(try JSONEncoder().encode(installed), to: URL(fileURLWithPath: home + "/current.json"))
        for old in (try? fm.contentsOfDirectory(atPath: versions)) ?? [] where old != release.tag {
            try? fm.removeItem(atPath: versions + "/" + old)
        }
        return installed
    }

    /// The `llama-server` file anywhere inside `folder`.
    public static func findServer(in folder: String) -> String? {
        guard let walker = FileManager.default.enumerator(atPath: folder) else { return nil }
        for case let rel as String in walker where (rel as NSString).lastPathComponent == "llama-server" {
            let path = folder + "/" + rel
            if Files.isFile(atPath: path) { return path }
        }
        return nil
    }
}
