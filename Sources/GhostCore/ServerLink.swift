import Foundation

/// A server the person runs themselves, on this Mac, that answers like OpenAI's API. Ghost State only connects to it:
/// it never starts, stops or measures the memory of one.
public struct ServerAddress: Sendable, Hashable {
    public var port: Int
    /// Where its API lives: "/v1" unless the address says otherwise.
    public var path: String
    public var url: String { "http://127.0.0.1:\(port)\(path)" }

    /// Reads an address as people paste it: "localhost:8080", "http://127.0.0.1:8080/v1/chat/completions".
    /// Throws what is wrong with it, in plain words.
    public static func read(_ text: String) throws -> ServerAddress {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { throw EngineError.requestFailed("Give the server's address.") }
        if s.lowercased().hasPrefix("https://") { throw EngineError.requestFailed("Use its http:// address. Servers on this Mac rarely use https.") }
        if !s.contains("://") { s = "http://" + s }
        guard let u = URLComponents(string: s), u.scheme?.lowercased() == "http", let host = u.host?.lowercased() else {
            throw EngineError.requestFailed("That isn't an address. It looks like http://127.0.0.1:8080/v1")
        }
        guard ["127.0.0.1", "localhost", "0.0.0.0", "[::1]", "::1"].contains(host) else {
            throw EngineError.requestFailed("Only servers on this Mac can be added, at 127.0.0.1 or localhost.")
        }
        guard let port = u.port, (1...65535).contains(port) else { throw EngineError.requestFailed("Add its port, as in http://127.0.0.1:8080/v1") }
        var path = u.path
        while path.hasSuffix("/") { path.removeLast() }
        for end in ["/chat/completions", "/completions", "/models"] where path.hasSuffix(end) { path.removeLast(end.count) }
        return ServerAddress(port: port, path: path.isEmpty ? "/v1" : path)
    }

    /// What a server said when asked for its models.
    public struct Look: Sendable, Hashable {
        /// Their names, in its own order; nil when it gave no list.
        public var models: [String]?
        public var problem: String?
        public init(models: [String]? = nil, problem: String? = nil) { self.models = models; self.problem = problem }
    }

    public func look(timeout: Double = 5) async -> Look {
        guard Ports.isOpen(port) else { return Look(problem: "Nothing is answering on port \(port). Start the server, then check again.") }
        guard let r = try? await HTTPClient.request(URL(string: url + "/models")!, timeout: timeout) else {
            return Look(problem: "Something is on port \(port), but it didn't answer in time.")
        }
        if r.status == 401 || r.status == 403 { return Look(problem: "It asks for a key, which Ghost State can't send yet.") }
        guard r.status == 200, case .array(let list)? = r.json?["data"] else {
            return Look(problem: "It has no list of models at \(url)/models, so it may not be a model server, or its API may be at another path.")
        }
        return Look(models: list.compactMap { $0["id"]?.stringValue }.filter { !$0.isEmpty })
    }
}

public extension CustomEngine {
    /// Whether it is a server the person runs, not a program Ghost State starts.
    var isServer: Bool { address != nil }

    static func server(name: String = "", address: String = "", serves: String = "") -> CustomEngine {
        var e = CustomEngine(name: name, formats: [])
        e.address = address; e.serves = serves
        return e
    }

    /// The model it answers with, as Ghost State lists it: "myserver/Qwen3-4B", so it is never mistaken for a file of the same name.
    var servedModel: ModelRecord? {
        guard isServer, let serves, !serves.isEmpty else { return nil }
        var short = (serves as NSString).lastPathComponent
        if short.lowercased().hasSuffix(".gguf") { short.removeLast(5) }
        let slug = id.hasPrefix(Self.prefix) ? String(id.dropFirst(Self.prefix.count)) : id
        let place = ModelRecord.servedScheme + id + "/" + serves   // another of its models has speeds of its own
        return ModelRecord(id: place, name: slug + "/" + short, path: place, sizeBytes: 0, format: .other,
                           quant: "", source: name, sourceKind: .local, engines: [id], notes: "Answered by \(name), a server you run.", kind: .text,
                           group: place)
    }
}

public extension ModelRecord {
    static let servedScheme = "server://"
    /// Answered by a server the person runs.
    var isServed: Bool { path.hasPrefix(Self.servedScheme) }
    /// No file of its own on this Mac: Apple's model, or one a server answers with.
    var hasNoFile: Bool { isServed || path.hasPrefix("apple://") }
}
