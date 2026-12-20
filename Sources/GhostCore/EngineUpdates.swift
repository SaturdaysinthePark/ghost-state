import Foundation

/// An engine's installed and latest version, and whether Ghost State can update it.
public struct EngineVersion: Codable, Sendable, Hashable {
    public var engineID: String
    public var installed: String?
    public var latest: String?
    public var updateAvailable: Bool
    /// How it updates: "homebrew", "uv", "git", or "self" (the app updates itself).
    public var method: String
    /// For engines Ghost State does not update, or when the check failed: why, in plain words.
    public var note: String?
    public var checked: Date

    /// The app's snake-case decoder reads `engine_id` as `engineId`, not `engineID`.
    enum CodingKeys: String, CodingKey {
        case engineID = "engineId", installed, latest, updateAvailable, method, note, checked
    }
}

/// Finds engines' versions and updates them with the tool that installed them: Homebrew
/// (`brew upgrade`), uv (`uv tool upgrade`) or git (an app recipe: pull and run its setup again).
public enum EngineUpdates {
    static var env: [String: String] { ["PATH": "/opt/homebrew/bin:/usr/local/bin:" + NSHomeDirectory() + "/.local/bin:/usr/bin:/bin", "NONINTERACTIVE": "1"] }

    static func tool(_ name: String) -> String? { AppRecipe.resolveTool(name) ?? AppRecipe.resolveTool("~/.local/bin/" + name) }

    /// Strips a leading "v" and trailing build suffixes Homebrew adds ("_1").
    public static func normalize(_ v: String) -> String {
        var s = v.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") { s.removeFirst() }
        if let r = s.range(of: #"_\d+$"#, options: .regularExpression) { s.removeSubrange(r) }
        return s
    }

    /// True when `latest` is newer than `installed`, comparing dotted numbers (text compares as a fallback).
    public static func isNewer(_ latest: String, than installed: String) -> Bool {
        let a = normalize(latest), b = normalize(installed)
        guard a != b else { return false }
        let pa = a.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        let pb = b.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        if !pa.isEmpty, !pb.isEmpty {
            for i in 0..<max(pa.count, pb.count) {
                let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
                if x != y { return x > y }
            }
            return false
        }
        return a != b
    }

    /// Where a tap formula ("user/tap/name") lives on GitHub: github.com/user/homebrew-tap, in Formula/ or at the top.
    public static func tapFormulaURLs(_ package: String) -> [URL] {
        let p = package.split(separator: "/").map(String.init)
        guard p.count == 3 else { return [] }
        let base = "https://raw.githubusercontent.com/\(p[0])/homebrew-\(p[1])/HEAD/"
        return ["Formula/\(p[2]).rb", "\(p[2]).rb"].compactMap { URL(string: base + $0) }
    }

    /// A formula's stable version: its `version "…"` line, or else the version in its first `url`, as Homebrew reads it.
    public static func formulaVersion(_ rb: String) -> String? {
        func first(_ pattern: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]),
                  let m = re.firstMatch(in: rb, range: NSRange(rb.startIndex..., in: rb)), m.numberOfRanges > 1,
                  let r = Range(m.range(at: 1), in: rb) else { return nil }
            return String(rb[r])
        }
        if let v = first(#"^\s*version\s+"([^"]+)""#) { return v }
        guard let url = first(#"^\s*url\s+"([^"]+)""#) else { return nil }
        let name = url.split(separator: "/").last.map(String.init) ?? url
        return first(in: name, #"(\d+(?:\.\d+)+)"#) ?? first(in: url, #"/v?(\d+(?:\.\d+)+)/"#)
        func first(in s: String, _ pattern: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let r = Range(m.range(at: 1), in: s) else { return nil }
            return String(s[r])
        }
    }

    public static func check(_ adapter: any EngineAdapter) async -> EngineVersion {
        let id = adapter.id
        func v(_ installed: String?, _ latest: String?, _ method: String, note: String? = nil) -> EngineVersion {
            let newer = installed.flatMap { i in latest.map { isNewer($0, than: i) } } ?? false
            return EngineVersion(engineID: id, installed: installed.map(normalize), latest: latest.map(normalize), updateAvailable: newer,
                                 method: method, note: note, checked: Date())
        }
        if let app = adapter as? AppRecipeAdapter {
            guard app.detect().installed, let git = tool("git") else { return v(nil, nil, "git") }
            let dir = app.recipe.directory()
            let head = try? await Exec.run(git, ["rev-parse", "--short=10", "HEAD"], timeout: 20, environment: env, cwd: dir)
            let remote = try? await Exec.run(git, ["ls-remote", app.recipe.source.git, app.recipe.source.ref ?? "HEAD"], timeout: 30, environment: env)
            let installed = head?.code == 0 ? head?.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            let latest = remote?.code == 0 ? remote?.output.split(separator: "\t").first.map { String($0.prefix(10)) } : nil
            var r = v(installed, latest, "git", note: latest == nil ? "Could not reach \(URL(string: app.recipe.source.git)?.host ?? "its source")." : nil)
            r.updateAvailable = installed != nil && latest != nil && installed != latest
            return r
        }
        guard let recipe = adapter.install else { return v(nil, nil, "self") }
        switch recipe.method {
        case .homebrew:
            guard adapter.detect().installed, let brew = tool("brew") else { return v(nil, nil, "homebrew") }
            let installed = try? await Exec.run(brew, ["list", "--versions", recipe.package], timeout: 30, environment: env)
            let iv = installed?.output.split(separator: " ").dropFirst().last.map(String.init)
            // Core formulae: Homebrew's own online index. Taps: the formula in the tap's own GitHub
            // repository. Neither needs `brew update`; brew's local copy is only the fallback.
            var latest: String?
            if !recipe.package.contains("/"), let url = URL(string: "https://formulae.brew.sh/api/formula/\(recipe.package).json"),
               let data = try? await Hub.get(url), let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
                latest = json["versions"]?["stable"]?.stringValue
            }
            if latest == nil, recipe.package.contains("/") {
                for url in tapFormulaURLs(recipe.package) {
                    if let data = try? await Hub.get(url), let v = formulaVersion(String(decoding: data, as: UTF8.self)) { latest = v; break }
                }
            }
            if latest == nil, let info = try? await Exec.run(brew, ["info", "--json=v2", recipe.package], timeout: 30, environment: env),
                      let json = try? JSONDecoder().decode(JSONValue.self, from: Data(info.output.utf8)),
                      case .array(let formulae)? = json["formulae"], let f = formulae.first {
                latest = f["versions"]?["stable"]?.stringValue
            }
            return v(iv, latest, "homebrew", note: latest == nil ? "Could not find the latest version." : nil)
        case .uvTool:
            guard adapter.detect().installed, let uv = tool("uv") else { return v(nil, nil, "uv") }
            let list = try? await Exec.run(uv, ["tool", "list"], timeout: 30, environment: env)
            let line = list?.output.split(separator: "\n").first { $0.hasPrefix(recipe.toolName + " ") }
            let iv = line.flatMap { $0.split(separator: " ").dropFirst().first.map(String.init) }
            var latest: String?
            if let url = URL(string: "https://pypi.org/pypi/\(recipe.toolName)/json"), let data = try? await Hub.get(url),
               let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
                latest = json["info"]?["version"]?.stringValue
            }
            return v(iv, latest, "uv", note: latest == nil ? "Could not reach PyPI." : nil)
        case .download:
            return v(nil, nil, "self", note: adapter.id == "apple" ? "Updates with macOS." : "\(adapter.displayName) updates itself, from its own app.")
        case .recipe:
            return v(nil, nil, "git")
        case .release:
            let installed = PrismMLRelease.current(home: (adapter as? PrismMLAdapter)?.home ?? PrismMLRelease.defaultHome)?.tag
            guard adapter.detect().installed else { return v(nil, nil, "release") }
            let latest = try? await PrismMLRelease.latest().tag
            var r = v(installed, latest, "release", note: latest == nil ? "Could not reach GitHub." : nil)
            r.updateAvailable = installed != nil && latest != nil && installed != latest
            return r
        }
    }

    /// The command that updates an engine, shown before running it. Nil when Ghost State does not update it.
    public static func command(for adapter: any EngineAdapter) -> [String]? {
        if let app = adapter as? AppRecipeAdapter { return ["git", "pull", "(then \(app.recipe.setup.map { $0.joined(separator: " ") }.joined(separator: "; ")))"] }
        guard let r = adapter.install else { return nil }
        if r.method == .release { return ["download", "the latest PrismML release for Apple Silicon from github.com/\(PrismMLRelease.repo)"] }
        switch r.method {
        case .homebrew: return ["brew", "upgrade", r.package]
        case .uvTool: return ["uv", "tool", "upgrade", r.toolName] + (r.arguments ?? []).filter { $0.hasPrefix("--prerelease") }
        default: return nil
        }
    }

    /// Updates the engine, writing the tool's output to `log`. The engine must not be running.
    public static func update(_ adapter: any EngineAdapter, log: URL) async throws {
        if let app = adapter as? AppRecipeAdapter { try await app.runSetup(log: log); return }
        if let prism = adapter as? PrismMLAdapter {
            _ = try await PrismMLRelease.install(try await PrismMLRelease.latest(), home: prism.home, log: log)
            return
        }
        guard let cmd = command(for: adapter), let exe = tool(cmd[0]) else {
            throw EngineError.requestFailed("Ghost State does not update \(adapter.displayName); it updates itself.")
        }
        // Homebrew refreshes its formulae first (so the upgrade finds the newest version).
        let r = try await Exec.run(exe, Array(cmd.dropFirst()), timeout: 1800, environment: env)
        try? Files.writeAtomically(Data(r.output.utf8), to: log)
        guard r.code == 0 else {
            let tail = r.output.split(separator: "\n").suffix(15).joined(separator: "\n")
            throw EngineError.requestFailed("Updating \(adapter.displayName) failed (exit \(r.code)):\n\(tail)")
        }
    }
}
