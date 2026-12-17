import Foundation

/// Adds Ghost State to OpenCode's settings (~/.config/opencode/opencode.json) as a provider with
/// every model, so it shows in OpenCode's model picker, and keeps that list up to date. Only the
/// "ghoststate" provider is ever written; everything else in the file is kept, and the original is
/// copied to opencode.json.ghoststate-backup before the first change.
public struct OpenCodeConfig: Sendable {
    public enum Status: Equatable, Sendable {
        /// No settings file yet (adding creates one).
        case absent
        /// A settings file without Ghost State.
        case notAdded
        /// Ghost State is there, listing these models.
        case added(models: [String])
        /// The file could not be read as plain JSON (comments, for example): add it by hand.
        case unreadable(String)
    }

    public let url: URL
    public init(home: String = NSHomeDirectory()) {
        url = URL(fileURLWithPath: home).appendingPathComponent(".config/opencode/opencode.json")
    }
    var backupURL: URL { url.appendingPathExtension("ghoststate-backup") }

    public func status() -> Status {
        guard FileManager.default.fileExists(atPath: url.path) else {
            // OpenCode also reads opencode.jsonc; leave that one alone (it may hold comments).
            let jsonc = url.deletingPathExtension().appendingPathExtension("jsonc")
            return FileManager.default.fileExists(atPath: jsonc.path) ? .unreadable("Your settings are in opencode.jsonc, which can hold comments; add Ghost State there by hand.") : .absent
        }
        switch read() {
        case .failure(let why): return .unreadable(why.localizedDescription)
        case .success(let json):
            guard case .object(let models)? = json["provider"]?["ghoststate"]?["models"] else { return .notAdded }
            return .added(models: models.keys.sorted())
        }
    }

    func read() -> Result<JSONValue, EngineError> {
        guard let data = try? Data(contentsOf: url) else { return .failure(.requestFailed("Could not read \(url.path).")) }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return .success(.object([:])) }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data), case .object = json else {
            return .failure(.requestFailed("opencode.json is not plain JSON (it may have comments), so Ghost State leaves it alone. Add the snippet by hand."))
        }
        return .success(json)
    }

    /// The provider entry for these models.
    public static func provider(models: [String], port: Int, contextTokens: Int) -> JSONValue {
        var list: [String: JSONValue] = [:]
        for m in models { list[m] = ["name": .string(m), "limit": ["context": .number(Double(contextTokens)), "output": 8192]] }
        return ["npm": "@ai-sdk/openai-compatible", "name": "Ghost State",
                "options": ["baseURL": .string(ConnectGuide.baseURL(port: port) + "/v1")], "models": .object(list)]
    }

    /// Adds Ghost State, or updates its model list. Never touches anything else in the file.
    public func add(models: [String], port: Int, contextTokens: Int) throws {
        var root: [String: JSONValue] = ["$schema": "https://opencode.ai/config.json"]
        if FileManager.default.fileExists(atPath: url.path) {
            switch read() {
            case .failure(let why): throw why
            case .success(let json): if case .object(let o) = json { root = o }
            }
            if !FileManager.default.fileExists(atPath: backupURL.path) { try? FileManager.default.copyItem(at: url, to: backupURL) }
        }
        var providers: [String: JSONValue] = { if case .object(let p)? = root["provider"] { return p }; return [:] }()
        providers["ghoststate"] = Self.provider(models: models, port: port, contextTokens: contextTokens)
        root["provider"] = .object(providers)
        try write(.object(root))
    }

    /// Takes Ghost State out again, leaving the rest as it is.
    public func remove() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard case .success(let json) = read(), case .object(var root) = json else { throw EngineError.requestFailed("opencode.json could not be read.") }
        guard case .object(var providers)? = root["provider"], providers["ghoststate"] != nil else { return }
        providers["ghoststate"] = nil
        root["provider"] = providers.isEmpty ? nil : .object(providers)
        try write(.object(root))
    }

    func write(_ json: JSONValue) throws {
        let data = try GhostJSON.compactEncoder(pretty: true).encode(json)
        try Files.writeAtomically(data + Data("\n".utf8), to: url)
    }
}
