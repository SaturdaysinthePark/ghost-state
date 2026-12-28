import Foundation

/// An engine's project on GitHub: which of its published files run on this Mac, and fetching one.
public struct EngineLink: Codable, Sendable, Hashable {
    public struct File: Codable, Sendable, Hashable, Identifiable {
        public var name: String
        public var size: Int64
        public var url: URL
        public var sha256: String?
        public var id: String { name }
    }
    /// "owner/name".
    public var repo: String
    public var tag: String
    public var published: Date?
    /// Its files for Apple Silicon, the likeliest server first.
    public var files: [File]

    /// The project a link names: any page of it, or just "owner/name".
    public static func repo(_ link: String) -> String? {
        var s = link.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["https://", "http://"] where s.lowercased().hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        let onGitHub = ["github.com/", "www.github.com/"].first { s.lowercased().hasPrefix($0) }
        if let g = onGitHub { s = String(s.dropFirst(g.count)) }
        let parts = s.split(whereSeparator: { "/?#".contains($0) }).map(String.init)
        guard parts.count >= 2, onGitHub != nil || parts.count == 2 else { return nil }
        let name = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        let fine = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard !name.isEmpty, [parts[0], name].allSatisfy({ $0.unicodeScalars.allSatisfy(fine.contains) && $0 != "." && $0 != ".." }) else { return nil }
        return parts[0] + "/" + name
    }

    /// Whether a published file is a program for Apple Silicon, or an archive of one, by its name.
    static func suits(_ name: String) -> Bool {
        let n = name.lowercased()
        guard n.range(of: "mac|darwin|apple|osx", options: .regularExpression) != nil else { return false }
        if n.range(of: #"\.(whl|dmg|pkg|txt|md|json|sha256|sha512|sig|asc|minisig|sbom|mp4|mov|png|gif|jpg|deb|rpm|exe|xcframework\.zip)$"#, options: .regularExpression) != nil { return false }
        let both = n.contains("universal") || n.contains("arm64") || n.contains("aarch64")
        return both || n.range(of: "x86|amd64|x64|intel", options: .regularExpression) == nil
    }

    /// The newest release with a file for this Mac; a preview only when no finished release has one.
    static func pick(_ releases: [JSONValue], repo: String) -> EngineLink? {
        let wanted = releases.filter { $0["draft"] != .bool(true) }
        for preview in [false, true] {
            for r in wanted where (r["prerelease"] == .bool(true)) == preview {
                guard let tag = r["tag_name"]?.stringValue, case .array(let assets)? = r["assets"] else { continue }
                let files = assets.compactMap { a -> File? in
                    guard let name = a["name"]?.stringValue, suits(name), !name.contains("/"), !name.hasPrefix("."),
                          let url = a["browser_download_url"]?.stringValue.flatMap(URL.init(string:)) else { return nil }
                    let sha = a["digest"]?.stringValue.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
                    return File(name: name, size: Int64(a["size"]?.numberValue ?? 0), url: url, sha256: sha)
                }
                func rank(_ f: File) -> Int { f.name.lowercased().contains("server") ? 0 : 1 }
                if !files.isEmpty {
                    return EngineLink(repo: repo, tag: tag, published: r["published_at"]?.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) },
                                      files: files.sorted { (rank($0), $0.size) < (rank($1), $1.size) })
                }
            }
        }
        return nil
    }

    public static let gitHub = URL(string: "https://api.github.com")!

    public static func find(_ link: String, api: URL = gitHub) async throws -> EngineLink {
        guard let repo = repo(link) else { throw EngineError.requestFailed("Paste a link to a project on GitHub, such as https://github.com/owner/name.") }
        let data: Data
        do { data = try await Hub.get(api.appendingPathComponent("repos/\(repo)/releases").appending(queryItems: [URLQueryItem(name: "per_page", value: "10")])) }
        catch HubError.http(404, _) { throw EngineError.requestFailed("GitHub has no public project called \(repo).") }
        catch HubError.http(let code, _) where code == 403 || code == 429 { throw EngineError.requestFailed("GitHub is limiting requests from your network. Try again in an hour.") }
        guard case .array(let releases)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw EngineError.requestFailed("GitHub's answer couldn't be read.") }
        if let found = pick(releases, repo: repo) { return found }
        let names = releases.flatMap { r -> [String] in if case .array(let a)? = r["assets"] { return a.compactMap { $0["name"]?.stringValue?.lowercased() } }; return [] }
        if names.contains(where: { $0.hasSuffix(".dmg") }) {
            throw EngineError.requestFailed("\(repo) publishes a Mac app (.dmg), not a program Ghost State can fetch. Install it yourself, then choose its program below.")
        }
        throw EngineError.requestFailed(names.isEmpty ? "\(repo) publishes no downloads, only its source code. You would have to build it, then choose the program below."
                                        : "\(repo) has no download for Apple Silicon Macs in its latest releases.")
    }

    /// Fetches one of the files into `folder`, unpacks it if it is an archive, and returns the server program in it.
    static func fetch(_ file: File, project: String, into folder: String) async throws -> String {
        let fm = FileManager.default
        let tmp: URL
        do { tmp = try await ReleaseSource.download(file.url, sha256: file.sha256) }
        catch let e as URLError where e.code != .cancelled { throw EngineError.requestFailed("The download of \(file.name) stopped. \(e.localizedDescription)") }
        defer { try? fm.removeItem(at: tmp) }
        try? fm.removeItem(atPath: folder)
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let program: String
        if file.name.lowercased().range(of: #"\.(zip|tar|tgz|tar\.(gz|xz|bz2|zst))$"#, options: .regularExpression) != nil {
            let tar = try await Exec.run("/usr/bin/tar", ["-xf", tmp.path, "-C", folder], timeout: 180)
            guard tar.code == 0 else { throw EngineError.requestFailed("Unpacking \(file.name) failed:\n\(tar.output)") }
            guard let p = server(in: folder, project: project) else { throw EngineError.requestFailed("\(file.name) has no Mac program in it.") }
            program = p
        } else {
            program = folder + "/" + file.name
            try fm.moveItem(atPath: tmp.path, toPath: program)
            guard CustomEngine.isProgram(program) else { throw EngineError.requestFailed("\(file.name) isn't a program this Mac can run.") }
        }
        // Marked as a browser marks a download, so macOS checks it before it first runs.
        let mark = String(format: "0081;%08x;Ghost State;%@", Int(Date().timeIntervalSince1970), UUID().uuidString)
        _ = mark.withCString { setxattr(program, "com.apple.quarantine", $0, strlen($0), 0, 0) }
        return program
    }

    /// The likeliest server among the programs in a folder: named as one and after its project, else the largest.
    static func server(in folder: String, project: String) -> String? {
        guard let walker = FileManager.default.enumerator(atPath: folder) else { return nil }
        let stem = project.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init) ?? ""
        var best: (String, Int, Int64)?
        for case let rel as String in walker {
            let path = folder + "/" + rel, name = (rel as NSString).lastPathComponent.lowercased()
            // A link in an archive can point anywhere: only real files inside it count.
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil, Files.isFile(atPath: path), !name.hasSuffix(".dylib"), !name.hasSuffix(".so"),
                  !name.hasSuffix(".o"), !name.hasSuffix(".metallib"), CustomEngine.isProgram(path) else { continue }
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
            // Scripts are helpers more often than servers.
            let head = FileHandle(forReadingAtPath: path)?.readData(ofLength: 2)
            let rank = (name.contains("serve") ? 0 : 4) + (!stem.isEmpty && name.contains(stem) ? 0 : 2) + (head == Data("#!".utf8) ? 1 : 0)
            if best == nil || (rank, -size) < (best!.1, -best!.2) { best = (path, rank, size) }
        }
        return best?.0
    }

    /// The project's own instructions, or nothing when it has none.
    static func readme(_ repo: String, api: URL) async -> String {
        guard let d = try? await Hub.get(api.appendingPathComponent("repos/\(repo)/readme")), let j = try? JSONDecoder().decode(JSONValue.self, from: d),
              let text = j["content"]?.stringValue, let raw = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { return "" }
        return String(decoding: raw, as: UTF8.self)
    }
}

/// How an engine is probably started and what it reads, from the text inside its program and its project's
/// instructions. The program is not run. Suggestions only: the person checks them, and Test proves them.
public struct EngineHints: Sendable, Hashable {
    public var arguments = ""
    public var formats: [String] = []
    public var kinds: [String] = []

    /// The program's own option for how many requests to answer at once, if its text names one.
    public static func requestFlag(program: String) -> String? {
        let words = read(program: program).arguments.split(separator: " ").map(String.init)
        guard let i = words.firstIndex(of: "{requests}"), i > 0 else { return nil }
        return words[i - 1]
    }

    /// Text files of one program: itself, and its own libraries while the options haven't been seen.
    public static func read(program: String, readme: String = "", known: [String] = []) -> EngineHints {
        let path = (program as NSString).resolvingSymlinksInPath, folder = (path as NSString).deletingLastPathComponent
        var texts: [Data] = [(try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)) ?? Data()]
        if !has("--port", texts) {
            for f in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() where f.hasSuffix(".dylib") && texts.count < 24 {
                if let d = try? Data(contentsOf: URL(fileURLWithPath: folder + "/" + f), options: .mappedIfSafe) { texts.append(d) }
            }
        }
        return make(name: (path as NSString).lastPathComponent, texts: texts, readme: readme, known: known)
    }

    static let contexts = ["--ctx-size", "--ctx", "--context-size", "--contextsize", "--context-length", "--max-context"]
    static let commonKinds = ["llama", "qwen2", "qwen3", "qwen3moe", "qwen35", "qwen35moe", "gemma3", "gemma4", "phi3", "glm4", "deepseek2", "gpt-oss", "mistral3", "granite", "olmo2", "smollm3"]

    static func make(name: String, texts: [Data], readme: String, known: [String]) -> EngineHints {
        var h = EngineHints()
        let base = plain(name), doc = Data(readme.utf8)
        // The program's own options; its instructions only when it holds none as text (some pack themselves).
        let from = has("--port", texts) || has("--model", texts) ? texts : [doc]
        var words = command(base, texts: texts, readme: readme)
        if words.isEmpty { words = has("--model", from) ? ["--model", "{model}"] : ["{model}"] }
        if has("--host", from) { words += ["--host", "127.0.0.1"] }
        if has("--port", from) { words += ["--port", "{port}"] }
        if let c = contexts.first(where: { has($0, from) }) { words += [c, "{context}"] }
        if let r = CustomEngine.requestFlags.first(where: { $0.hasPrefix("--") && has($0, from) }) { words += [r, "{requests}"] }
        h.arguments = words.joined(separator: " ")

        let all = texts + [doc]
        if ["GGUF", "gguf", "general.architecture"].contains(where: { has($0, all) }) { h.formats = ["gguf"] }
        else { h.formats = has("MLX", all) || has("mlx", all) ? ["mlx"] : ["gguf"] }
        // llama.cpp, or built on it: it reads far more than its text shows.
        let onLlama = texts.contains { $0.range(of: Data("llama_model_load".utf8)) != nil }
        if h.formats == ["gguf"], !onLlama, has("general.architecture", texts) {
            let seen = Array(Set(commonKinds + known.map { $0.lowercased() })).filter { !$0.isEmpty && has($0, texts) }.sorted()
                .filter { $0 != "qwen2" || !has("qwen3", texts) }   // also what Qwen3 calls its tokenizer
            // One that reads nearly everything needs no list.
            if (1...6).contains(seen.count) { h.kinds = seen }
        }
        return h
    }

    /// "llama-blood-server-macos-arm64" → "llama-blood-server".
    public static func plain(_ name: String) -> String {
        let cut = name.lowercased().range(of: #"[-_.](v?\d+[.\d]*[-_.])?(macos|mac|darwin|osx|apple|aarch64|arm64|universal).*$"#, options: .regularExpression)
        return cut.map { String(name.lowercased()[..<$0.lowerBound]) } ?? name.lowercased()
    }

    /// Where the model goes, from the program's usage line, else from a command in the instructions.
    static func command(_ base: String, texts: [Data], readme: String) -> [String] {
        for t in texts {
            for word in ["usage: ", "Usage: "] {
                var at = t.startIndex
                while let r = t.range(of: Data(word.utf8), in: at..<t.endIndex) {
                    at = r.upperBound
                    let line = t[r.upperBound...].prefix(300).prefix { $0 >= 0x20 && $0 < 0x7F }
                    let w = String(decoding: line, as: UTF8.self).split(separator: " ").map(String.init)
                    guard let p = w.first, plain((p as NSString).lastPathComponent) == base, w.count > 1 else { continue }
                    if isModel(w[1]) || w[1].lowercased().contains("model") && !w[1].hasPrefix("-") && !w[1].hasPrefix("[-") { return ["{model}"] }
                }
            }
        }
        for line in readme.split(whereSeparator: \.isNewline) {
            var w = line.replacingOccurrences(of: "`", with: " ").split(separator: " ").map(String.init)
            guard let i = w.firstIndex(where: { plain(($0 as NSString).lastPathComponent) == base }) else { continue }
            w = Array(w[(i + 1)...])
            var out: [String] = []
            // A word before the model that says what to do: "serve".
            if let first = w.first, ["serve", "server", "run-server", "start"].contains(first) { out.append(first); w.removeFirst() }
            if let first = w.first, isModel(first) { return out + ["{model}"] }
            if let f = w.firstIndex(where: { ["-m", "--model", "--model-path"].contains($0) }), f + 1 < w.count { return out + [w[f], "{model}"] }
        }
        return []
    }

    private static func isModel(_ word: String) -> Bool {
        let w = word.trimmingCharacters(in: CharacterSet(charactersIn: "<>[]\"'"))
        return !w.hasPrefix("-") && (w.lowercased().contains(".gguf") || w == "MODEL" || w == "MODEL_PATH" || word.hasPrefix("<model") || w.hasPrefix("models/"))
    }

    /// Whether a word stands on its own in any of the texts.
    static func has(_ word: String, _ texts: [Data]) -> Bool {
        let w = Data(word.utf8)
        func part(_ b: UInt8) -> Bool { (0x30...0x39).contains(b) || (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b) || b == 0x5F || b == 0x2D }
        return texts.contains { t in
            var at = t.startIndex
            while let r = t.range(of: w, in: at..<t.endIndex) {
                if (r.lowerBound == t.startIndex || !part(t[r.lowerBound - 1])) && (r.upperBound == t.endIndex || !part(t[r.upperBound])) { return true }
                at = r.upperBound
            }
            return false
        }
    }
}
