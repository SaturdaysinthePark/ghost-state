import Foundation

/// An engine the person added: a program on this Mac that loads one model and serves it with OpenAI's chat API,
/// or (with an `address`) a server they already run.
/// Saved in the settings; `CustomAdapter` runs it like any other.
public struct CustomEngine: Codable, Sendable, Hashable, Identifiable {
    /// "my-" and the name's letters and digits; empty until it is saved.
    public var id: String
    public var name: String
    /// Where the program is.
    public var program: String
    /// Its start options, with {model}, {port}, {context} and {requests} (how many to answer at once) where Ghost State fills them in.
    public var arguments: String
    /// "gguf", "mlx" or both.
    public var formats: [String]
    /// The only kinds of model it reads, as model files name them ("qwen3"); empty for any.
    public var kinds: [String]
    public var port: Int
    /// Run a copy kept in Ghost State's engines folder, not the file that was chosen.
    public var copied: Bool?
    /// The GitHub project it was fetched from ("owner/name"), and the release.
    public var source: String?
    public var release: String?
    /// For a server the person runs: where it answers, and which of its models to use. Nothing above but the name applies then.
    public var address: String?
    public var serves: String?

    public init(id: String = "", name: String = "", program: String = "", arguments: String = "", formats: [String] = ["gguf"], kinds: [String] = [], port: Int = 0, copied: Bool? = nil) {
        self.id = id; self.name = name; self.program = program; self.arguments = arguments
        self.formats = formats; self.kinds = kinds; self.port = port; self.copied = copied
    }

    public static let prefix = "my-"
    static let firstPort = 8400

    /// Start options many engines share, to fill the field in with.
    public static let presets: [(name: String, arguments: String)] = [
        ("Like llama.cpp", "-m {model} --host 127.0.0.1 --port {port} -c {context}"),
        ("Like MLX", "--model {model} --host 127.0.0.1 --port {port}"),
        ("Model first", "{model} --port {port}"),
    ]

    /// Splits a line into words as a shell does (quotes and backslashes), without running one. Nil: a quote is left open.
    public static func words(_ line: String) -> [String]? {
        var out: [String] = [], word = "", inWord = false, quote: Character?, escaped = false
        for c in line {
            if escaped { word.append(c); escaped = false; continue }
            if c == "\\", quote != "'" { escaped = true; inWord = true; continue }
            if let q = quote { if c == q { quote = nil } else { word.append(c) }; continue }
            if c == "\"" || c == "'" { quote = c; inWord = true; continue }
            if c.isWhitespace { if inWord { out.append(word); word = ""; inWord = false }; continue }
            word.append(c); inWord = true
        }
        guard quote == nil, !escaped else { return nil }
        if inWord { out.append(word) }
        return out
    }

    /// The words the program is started with. A path with spaces stays one word.
    public func expand(model: String, port: Int, context: Int, requests: Int = 4) -> [String] {
        (Self.words(arguments) ?? []).map {
            // The model last, so nothing inside its path is taken for a blank to fill.
            $0.replacingOccurrences(of: "{port}", with: String(port))
                .replacingOccurrences(of: "{context}", with: String(context))
                .replacingOccurrences(of: "{requests}", with: String(requests))
                .replacingOccurrences(of: "{model}", with: model)
        }
    }

    /// Options by which engines are told how many requests to answer at once.
    static let requestFlags = ["--agents", "--parallel", "--max-num-seqs", "--max-concurrent-requests", "-np"]

    /// A number written after one of those options, and where it stands in the line.
    private var fixedRequests: (number: Int, place: Range<String.Index>)? {
        let flags = Self.requestFlags.joined(separator: "|")
        guard let r = try? NSRegularExpression(pattern: "(?:^|\\s)(?:\(flags))(?:\\s+|=)(\\d+)(?=\\s|$)"),
              let m = r.firstMatch(in: arguments, range: NSRange(arguments.startIndex..., in: arguments)),
              let place = Range(m.range(at: 1), in: arguments), let n = Int(arguments[place]) else { return nil }
        return (n, place)
    }

    /// The number its start options hold it to, however many are sent; nil when they name none.
    public var requestLimit: Int? { fixedRequests?.number }
    /// Whether it is told how many requests are coming.
    public var toldRequests: Bool { arguments.contains("{requests}") }

    /// The same engine told how many to expect: in place of its fixed number, or with the option its program is known to have.
    public func tellingRequests(flag: String? = nil) -> CustomEngine? {
        guard !toldRequests else { return nil }
        var e = self
        if let place = fixedRequests?.place { e.arguments.replaceSubrange(place, with: "{requests}"); return e }
        guard let flag else { return nil }
        e.arguments += " \(flag) {requests}"
        return e
    }

    /// What has to be put right before it can be tried or saved; nil when it is ready.
    public var problem: String? {
        if let address {
            do { _ = try ServerAddress.read(address) } catch { return error.localizedDescription }
            if serves?.isEmpty != false { return "Press Check to read its models." }
            return name.trimmingCharacters(in: .whitespaces).isEmpty ? "Give it a name." : nil
        }
        if program.trimmingCharacters(in: .whitespaces).isEmpty { return "Choose the engine's program." }
        if let p = programProblem { return p }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a name." }
        guard Self.words(arguments) != nil else { return "A quote in the start options is never closed." }
        if !arguments.contains("{model}") { return "Add {model} to the start options, where the model's path goes." }
        if !arguments.contains("{port}") { return "Add {port} to the start options, so Ghost State knows where to reach it." }
        if formats.isEmpty { return "Tick at least one kind of file it reads." }
        return nil
    }

    /// What is wrong with the program itself.
    public var programProblem: String? {
        guard program.hasPrefix("/") else { return "Give the program's full path." }
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: program, isDirectory: &folder) else { return "There is no program at \(program)." }
        if folder.boolValue { return "That is a folder or an app. Choose the engine's program inside it." }
        return Self.isProgram(program) ? nil : "\((program as NSString).lastPathComponent) isn't a program this Mac can run. If it's source code, look for a Mac download on the project's releases page."
    }

    /// A Mac program, or a script that names what runs it. One that can't be read is left for macOS to judge.
    static func isProgram(_ path: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: path) else { return true }
        defer { try? file.close() }
        let b = [UInt8]((try? file.read(upToCount: 4)) ?? Data())
        return b.starts(with: [0x23, 0x21]) || b == [0xCF, 0xFA, 0xED, 0xFE] || b == [0xCA, 0xFE, 0xBA, 0xBE] || b == [0xCA, 0xFE, 0xBA, 0xBF]
    }

    /// As it is saved: tidied, with an id and a port no other engine has.
    public func ready(besides others: [CustomEngine], taken: Set<String>) -> CustomEngine {
        var e = self
        e.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        e.program = (program.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        e.arguments = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        e.kinds = kinds.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let server = address.flatMap { try? ServerAddress.read($0) }
        if let server { e.address = server.url }
        if let same = others.first(where: { $0.id == id }) { e.port = server?.port ?? same.port; return e }
        var slug = String(e.name.lowercased().unicodeScalars.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) }.map(Character.init))
        if slug.isEmpty || slug.allSatisfy(\.isNumber) { slug = "engine" + slug }   // "my-2" would read as a second copy of "my"
        let used = Set(others.map(\.id)).union(taken)
        e.id = Self.prefix + slug
        var n = 2
        while used.contains(e.id) { e.id = Self.prefix + slug + "x\(n)"; n += 1 }
        if let server { e.port = server.port; return e }
        let ports = Set(others.map(\.port))
        e.port = (Self.firstPort...).first { !ports.contains($0) } ?? Self.firstPort
        return e
    }

    /// Whether it reads this model, going by what the person said it reads.
    public func reads(_ model: ModelRecord) -> Bool {
        guard formats.contains(model.format == .gguf ? "gguf" : model.format == .safetensors ? "mlx" : "other") else { return false }
        guard !kinds.isEmpty else { return true }
        let a = model.architecture.lowercased()
        // MLX folders name the class: "Qwen3ForCausalLM".
        return kinds.contains { k in a == k || a.hasPrefix(k + "for") }
    }
}

/// Runs an engine the person added.
public struct CustomAdapter: EngineAdapter {
    public let engine: CustomEngine
    public init(_ engine: CustomEngine) { self.engine = engine }
    public var id: String { engine.id }
    public var displayName: String { engine.name }
    public var defaultPort: Int { engine.port }
    public let startupTimeout: Double = 300
    public let healthPath = "/health"
    static let context = 8192
    private var server: ServerAddress? { engine.address.flatMap { try? ServerAddress.read($0) } }
    /// A server's memory is its own affair: it neither stops other models nor is stopped for one.
    public var runsAlongside: Bool { engine.isServer }
    public var apiPath: String { server?.path ?? "/v1" }

    public func detect() -> EngineInstall {
        if engine.isServer { return EngineInstall(installed: true, executablePath: nil) }
        let there = engine.programProblem == nil && access(engine.program, X_OK) == 0
        return EngineInstall(installed: there, executablePath: engine.program)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        if engine.isServer || model.isServed {
            return model.id == engine.servedModel?.id ? .compatible : .incompatible("\(displayName) can't run this model.")
        }
        if let no = Compatibility.requireTextModel(model, engine: displayName) { return no }
        if model.sourceKind == .ollama { return .incompatible("This model lives in Ollama’s store; run it with Ollama.") }
        guard engine.reads(model) else {
            return .incompatible("\(displayName) isn't set to read this model. You can change that on its page in Engines.")
        }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String {
        engine.isServer ? engine.serves ?? "" : model.format == .safetensors ? model.path : model.name
    }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        if engine.isServer { throw EngineError.requestFailed("You start \(displayName) yourself.") }
        return LaunchSpec(executable: engine.program,
                   arguments: engine.expand(model: model.path, port: port, context: options.contextTokens ?? Self.context, requests: options.parallel ?? 4) + options.extraArguments,
                   workingDirectory: (engine.program as NSString).deletingLastPathComponent)
    }

    public func isReady(port: Int) async throws -> Bool { await Self.readyPath(port: port) != nil }

    /// The page that says it is ready: /health where there is one, else its list of models.
    static func readyPath(port: Int) async -> String? {
        let base = "http://127.0.0.1:\(port)"
        guard let health = try? await HTTPClient.request(URL(string: base + "/health")!, timeout: 2) else { return nil }
        if health.status == 200 { return "/health" }
        guard [400, 404, 405, 501].contains(health.status) else { return nil }   // there, and still loading
        return await HTTPClient.isHealthy(URL(string: base + "/v1/models")!) ? "/v1/models" : nil
    }

    /// The name it answers to, from its own list of models: engines disagree on what to call the one they loaded.
    public func runningModelName(port: Int, modelName: String, modelPath: String) async -> String? {
        guard let r = try? await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)/v1/models")!, timeout: 5), r.status == 200,
              case .array(let list)? = r.json?["data"] else { return nil }
        let ids = list.compactMap { $0["id"]?.stringValue }
        return ids.first { $0 == modelPath || $0 == modelName } ?? (ids.count == 1 ? ids[0] : nil)
    }
}
