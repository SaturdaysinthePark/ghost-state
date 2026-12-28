import CryptoKit
import Foundation

/// An engine whose builds its project publishes as GitHub release archives.
public protocol ReleaseEngine: EngineAdapter {
    var release: ReleaseSource { get }
}

public extension EngineAdapter {
    /// The release build this engine is installed and updated from. Nil when another tool does that, as
    /// Homebrew does for llama.cpp where it is there.
    var releaseBuild: ReleaseSource? { install?.method == .release ? (self as? any ReleaseEngine)?.release : nil }
}

/// Finding, downloading, checking and unpacking a project's release builds. Each lands in
/// `<home>/versions/<tag>`, and `<home>/current.json` names the one in use.
public struct ReleaseSource: Sendable {
    public var repo: String
    /// Who publishes it, for messages.
    public var publisher: String
    /// Matches the name of the Apple Silicon archive among a release's files.
    public var asset: String
    /// The server program inside the archive.
    public var program: String
    /// Arguments that make the program answer and exit 0, to prove an unpacked build runs.
    public var probe: [String]
    public var home: String
    /// How many builds ahead a new one must be to be offered; nil: any new release.
    public var buildsPerUpdate: Int?
    public init(repo: String, publisher: String, asset: String, program: String, probe: [String], home: String, buildsPerUpdate: Int? = nil) {
        self.repo = repo; self.publisher = publisher; self.asset = asset; self.program = program; self.probe = probe; self.home = home
        self.buildsPerUpdate = buildsPerUpdate
    }

    /// What is installed: its release tag and the program inside it.
    public struct Installed: Codable, Sendable, Hashable {
        public var tag: String
        public var executable: String
        public init(tag: String, executable: String) { self.tag = tag; self.executable = executable }
    }

    public func current() -> Installed? {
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

    /// Picks the Apple Silicon archive from GitHub's release list, newest first.
    public func parse(_ data: Data) -> Release? {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data), case .array(let releases) = json else { return nil }
        for r in releases {
            guard r["draft"] != .bool(true), let tag = r["tag_name"]?.stringValue, case .array(let assets)? = r["assets"] else { continue }
            for a in assets {
                guard let name = a["name"]?.stringValue, name.range(of: asset, options: .regularExpression) != nil,
                      let url = a["browser_download_url"]?.stringValue.flatMap(URL.init(string:)) else { continue }
                var sha = a["digest"]?.stringValue
                if let s = sha, s.hasPrefix("sha256:") { sha = String(s.dropFirst(7)) } else { sha = nil }
                return Release(tag: tag, url: url, size: Int64(a["size"]?.numberValue ?? 0), sha256: sha)
            }
        }
        return nil
    }

    /// Whether to offer `latest`. A project that numbers its builds ("master-1278-f5917dd") may publish
    /// several a day: only one well ahead (about a week of them) is worth a download.
    public func worthUpdating(from installed: String?, to latest: String?) -> Bool {
        guard let installed, let latest, installed != latest else { return false }
        guard let stride = buildsPerUpdate, let a = Self.build(installed), let b = Self.build(latest) else { return true }
        return b - a >= stride
    }
    /// "master-1278-f5917dd" is build 1278, and llama.cpp's "b13678" build 13678.
    static func build(_ tag: String) -> Int? {
        if tag.hasPrefix("b"), let n = Int(tag.dropFirst()) { return n }
        return tag.split(separator: "-").dropFirst().first.flatMap { Int($0) }
    }

    public func latest(api: URL = URL(string: "https://api.github.com")!) async throws -> Release {
        let url = api.appendingPathComponent("repos/\(repo)/releases").appending(queryItems: [URLQueryItem(name: "per_page", value: "8")])
        let data = try await Hub.get(url)
        guard let release = parse(data) else {
            throw EngineError.requestFailed("\(publisher) has no Apple Silicon build in its latest releases (\(url.absoluteString)).")
        }
        return release
    }

    /// Fetches a published file and checks it against the checksum GitHub lists. The caller moves or removes it.
    static func download(_ url: URL, sha256: String?) async throws -> URL {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300)
        request.setValue("GhostState/\(ghostStateVersion)", forHTTPHeaderField: "User-Agent")
        let (tmp, response) = try await URLSession.shared.download(for: request)
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: tmp) } }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw EngineError.requestFailed("Downloading \(url.lastPathComponent) failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        if let want = sha256 {
            let handle = try FileHandle(forReadingFrom: tmp)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            let got = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard got == want.lowercased() else {
                throw EngineError.requestFailed("The download did not match the checksum GitHub lists (expected \(want.prefix(12))…, got \(got.prefix(12))…). Nothing was installed.")
            }
        }
        keep = true
        return tmp
    }

    /// Downloads `release`, checks it, unpacks it beside any older one and switches to it. The older
    /// copy is removed once the new one has been started once (`probe`).
    public func install(_ release: Release, log: URL? = nil) async throws -> Installed {
        let fm = FileManager.default
        // Two engines can share a build (llama.cpp and its embeddings server): the second has nothing to do.
        if let have = current(), have.tag == release.tag, fm.isExecutableFile(atPath: have.executable) { return have }
        let versions = home + "/versions"
        let dest = versions + "/" + release.tag
        try fm.createDirectory(atPath: versions, withIntermediateDirectories: true)
        let tmp = try await Self.download(release.url, sha256: release.sha256)
        defer { try? fm.removeItem(at: tmp) }
        try? fm.removeItem(atPath: dest)
        try fm.createDirectory(atPath: dest, withIntermediateDirectories: true)
        let tar = try await Exec.run("/usr/bin/tar", ["-xf", tmp.path, "-C", dest], timeout: 120)
        if let log { try? Files.writeAtomically(Data(tar.output.utf8), to: log) }
        guard tar.code == 0 else { throw EngineError.requestFailed("Unpacking the \(publisher) build failed:\n\(tar.output)") }
        guard let exe = findProgram(in: dest) else {
            throw EngineError.requestFailed("The \(publisher) archive has no \(program) in it.")
        }
        chmod(exe, 0o755)
        // Prove the unpacked build starts before switching to it.
        let probe = try await Exec.run(exe, probe, timeout: 30)
        guard probe.code == 0 else {
            try? fm.removeItem(atPath: dest)
            throw EngineError.requestFailed("The \(publisher) build was downloaded but does not run on this Mac:\n\(probe.output.split(separator: "\n").suffix(8).joined(separator: "\n"))")
        }
        let installed = Installed(tag: release.tag, executable: exe)
        try Files.writeAtomically(try JSONEncoder().encode(installed), to: URL(fileURLWithPath: home + "/current.json"))
        for old in (try? fm.contentsOfDirectory(atPath: versions)) ?? [] where old != release.tag {
            try? fm.removeItem(atPath: versions + "/" + old)
        }
        return installed
    }

    /// The program anywhere inside `folder`.
    public func findProgram(in folder: String) -> String? {
        guard let walker = FileManager.default.enumerator(atPath: folder) else { return nil }
        for case let rel as String in walker where (rel as NSString).lastPathComponent == program {
            let path = folder + "/" + rel
            if Files.isFile(atPath: path) { return path }
        }
        return nil
    }
}
