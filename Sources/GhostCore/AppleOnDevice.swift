import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model (the one behind Apple Intelligence, macOS 26 and later), served with the
/// OpenAI chat API by the small `ghoststate-apple` program so the router and every tool can use it.
/// Nothing to download: it ships with macOS. It holds a few thousand tokens at once (prompt and answer
/// together; macOS says how many) and does not call tools here.
public enum AppleOnDevice {
    public static let modelID = "apple-on-device"
    public static let servedName = "apple-on-device"
    public static let displayName = "Apple on-device"

    public struct Status: Codable, Sendable, Hashable {
        public var available: Bool
        /// Why not, in plain words, when it is not.
        public var reason: String?
        public var contextTokens: Int
    }

    /// Whether the model can run on this Mac right now.
    public static func status() -> Status {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                return Status(available: true, reason: nil, contextTokens: model.contextSize)
            case .unavailable(.deviceNotEligible):
                return Status(available: false, reason: "This Mac cannot run Apple Intelligence.", contextTokens: 0)
            case .unavailable(.appleIntelligenceNotEnabled):
                return Status(available: false, reason: "Turn on Apple Intelligence in System Settings › Apple Intelligence & Siri.", contextTokens: 0)
            case .unavailable(.modelNotReady):
                return Status(available: false, reason: "macOS is still downloading Apple's model. Try again in a while.", contextTokens: 0)
            case .unavailable:
                return Status(available: false, reason: "Apple's model is not available on this Mac right now.", contextTokens: 0)
            }
        }
        return Status(available: false, reason: "Needs macOS 26 or later.", contextTokens: 0)
        #else
        return Status(available: false, reason: "This build of Ghost State was made without Apple's Foundation Models.", contextTokens: 0)
        #endif
    }

    /// The model as Ghost State lists it.
    public static func record(contextTokens: Int) -> ModelRecord {
        ModelRecord(id: modelID, name: displayName, path: "apple://on-device", sizeBytes: 0, format: .other, quant: "",
                    source: "https://developer.apple.com/documentation/foundationmodels", sourceKind: .local, engines: ["apple"],
                    notes: "Built into macOS: no download. Holds about \(contextTokens) tokens at once.", kind: .text,
                    contextLength: contextTokens)
    }

    // MARK: request

    /// An OpenAI chat request as Apple's model takes it: system messages become its instructions,
    /// earlier turns are written out above the last message, which is the prompt.
    public struct Conversation: Sendable, Hashable {
        public var instructions: String?
        public var prompt: String
        public var temperature: Double?
        public var maxTokens: Int?
        public var stream: Bool
        public var includeUsage: Bool
    }

    public static func conversation(from body: JSONValue) -> Conversation? {
        guard case .array(let messages)? = body["messages"], !messages.isEmpty else { return nil }
        func text(_ v: JSONValue?) -> String {
            switch v {
            case .string(let s)?: return s
            case .array(let parts)?: return parts.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }.joined(separator: "\n")
            default: return ""
            }
        }
        var system: [String] = [], turns: [(String, String)] = []
        for m in messages {
            let role = m["role"]?.stringValue ?? "user"
            let t = text(m["content"])
            if role == "system" || role == "developer" { if !t.isEmpty { system.append(t) } }
            else if role == "tool" { turns.append(("Tool result", t)) }
            else { turns.append((role == "assistant" ? "Assistant" : "User", t)) }
        }
        guard let last = turns.last else { return nil }
        let earlier = turns.dropLast().map { "\($0.0): \($0.1)" }.joined(separator: "\n\n")
        let prompt = earlier.isEmpty ? last.1 : "The conversation so far:\n\n\(earlier)\n\n\(last.0): \(last.1)"
        let max = body["max_completion_tokens"]?.numberValue ?? body["max_tokens"]?.numberValue
        return Conversation(instructions: system.isEmpty ? nil : system.joined(separator: "\n\n"), prompt: prompt,
                            temperature: body["temperature"]?.numberValue, maxTokens: max.map { Int($0) },
                            stream: body["stream"]?.boolValue == true, includeUsage: body["stream_options"]?["include_usage"]?.boolValue == true)
    }

    /// A plain-words reason for a failed answer: too long, declined, or something else.
    public static func explain(_ error: Error, contextTokens: Int) -> (status: Int, message: String) {
        let d = String(describing: error).lowercased()
        if d.contains("context") || d.contains("exceeded") {
            return (400, "That is more than Apple's on-device model can hold at once (about \(contextTokens) tokens, prompt and answer together). Shorten it, or use a bigger model.")
        }
        if d.contains("guardrail") || d.contains("refusal") || d.contains("unsafe") || d.contains("sensitive") {
            return (400, "Apple's on-device model declined to answer this (its safety rules).")
        }
        if d.contains("locale") || d.contains("language") {
            return (400, "Apple's on-device model does not support this language.")
        }
        if d.contains("ratelimit") || d.contains("rate") || d.contains("concurrent") {
            return (429, "Apple's on-device model is busy. Try again in a moment.")
        }
        return (500, "Apple's on-device model failed: \(error.localizedDescription)")
    }

    /// About four characters a token: the model's own counter needs macOS 26.4.
    static func estimateTokens(_ s: String) -> Int { max(1, s.count / 4) }
}

#if canImport(FoundationModels)
/// The OpenAI chat API over Apple's model, for the `ghoststate-apple` program.
@available(macOS 26.0, *)
public enum AppleOnDeviceServer {
    public static func handle(_ req: HTTPRequest) async -> HTTPResponse {
        let path = req.path.hasPrefix("/v1/") ? String(req.path.dropFirst(3)) : req.path
        let status = AppleOnDevice.status()
        switch (req.method, path) {
        case ("GET", "/health"):
            return status.available ? .json(["ok": true] as JSONValue) : .error(503, status.reason ?? "unavailable")
        case ("GET", "/models"):
            return .json(["object": "list", "data": [["id": .string(AppleOnDevice.servedName), "object": "model", "owned_by": "apple", "created": 0]]] as JSONValue)
        case ("POST", "/chat/completions"):
            guard status.available else { return error(503, status.reason ?? "Apple's model is not available") }
            guard let body = try? JSONDecoder().decode(JSONValue.self, from: req.body),
                  let c = AppleOnDevice.conversation(from: body) else { return error(400, "Send {\"messages\": [...]}") }
            return c.stream ? stream(c, context: status.contextTokens) : await respond(c, context: status.contextTokens)
        default:
            return error(404, "Unknown endpoint \(req.method) \(req.path)")
        }
    }

    static func error(_ status: Int, _ message: String) -> HTTPResponse {
        .json(["error": ["message": .string(message), "type": status == 400 ? "invalid_request_error" : "server_error"]] as JSONValue, status: status)
    }

    static func session(_ c: AppleOnDevice.Conversation) -> LanguageModelSession {
        LanguageModelSession(instructions: c.instructions)
    }
    static func options(_ c: AppleOnDevice.Conversation) -> GenerationOptions {
        GenerationOptions(temperature: c.temperature, maximumResponseTokens: c.maxTokens)
    }

    static func usage(_ c: AppleOnDevice.Conversation, _ answer: String) -> JSONValue {
        let p = AppleOnDevice.estimateTokens((c.instructions ?? "") + c.prompt), a = AppleOnDevice.estimateTokens(answer)
        return ["prompt_tokens": .number(Double(p)), "completion_tokens": .number(Double(a)), "total_tokens": .number(Double(p + a))]
    }

    static func respond(_ c: AppleOnDevice.Conversation, context: Int) async -> HTTPResponse {
        do {
            let answer = try await session(c).respond(to: c.prompt, options: options(c)).content
            return .json(["id": .string("chatcmpl-" + UUID().uuidString.prefix(12).lowercased()), "object": "chat.completion",
                          "created": .number(Date().timeIntervalSince1970.rounded()), "model": .string(AppleOnDevice.servedName),
                          "choices": [["index": 0, "message": ["role": "assistant", "content": .string(answer)], "finish_reason": "stop"]],
                          "usage": usage(c, answer)] as JSONValue)
        } catch {
            let e = AppleOnDevice.explain(error, contextTokens: context)
            return Self.error(e.status, e.message)
        }
    }

    static func stream(_ c: AppleOnDevice.Conversation, context: Int) -> HTTPResponse {
        let id = "chatcmpl-" + UUID().uuidString.prefix(12).lowercased()
        let created = Date().timeIntervalSince1970.rounded()
        func chunk(_ delta: JSONValue, finish: String? = nil) -> String {
            let v: JSONValue = ["id": .string(id), "object": "chat.completion.chunk", "created": .number(created), "model": .string(AppleOnDevice.servedName),
                                "choices": [["index": 0, "delta": delta, "finish_reason": finish.map { .string($0) } ?? .null]]]
            return String(decoding: (try? GhostJSON.compactEncoder().encode(v)) ?? Data(), as: UTF8.self)
        }
        let events = AsyncStream<String> { continuation in
            let task = Task {
                continuation.yield(chunk(["role": "assistant", "content": ""]))
                var sent = ""
                do {
                    // Each snapshot holds the whole answer so far: send what is new.
                    for try await snapshot in session(c).streamResponse(to: c.prompt, options: options(c)) {
                        let now = snapshot.content
                        if now.count > sent.count, now.hasPrefix(sent) {
                            continuation.yield(chunk(["content": .string(String(now.dropFirst(sent.count)))]))
                        }
                        sent = now
                    }
                    continuation.yield(chunk(.object([:]), finish: "stop"))
                    if c.includeUsage {
                        let v: JSONValue = ["id": .string(id), "object": "chat.completion.chunk", "created": .number(created),
                                            "model": .string(AppleOnDevice.servedName), "choices": [], "usage": usage(c, sent)]
                        continuation.yield(String(decoding: (try? GhostJSON.compactEncoder().encode(v)) ?? Data(), as: UTF8.self))
                    }
                } catch {
                    let e = AppleOnDevice.explain(error, contextTokens: context)
                    let v: JSONValue = ["error": ["message": .string(e.message), "type": "server_error"]]
                    continuation.yield(String(decoding: (try? GhostJSON.compactEncoder().encode(v)) ?? Data(), as: UTF8.self))
                }
                continuation.yield("[DONE]")
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return HTTPResponse(status: 200, body: .events(events))
    }
}
#endif

/// Runs Apple's on-device model as an engine: starts `ghoststate-apple`, which answers with the
/// OpenAI chat API. Listed only when Apple Intelligence is on.
public struct AppleOnDeviceAdapter: EngineAdapter {
    public let id = "apple"
    public let displayName = "Apple on-device"
    public let defaultPort = 8790
    public let startupTimeout: Double = 30
    public let healthPath = "/health"
    public var install: InstallRecipe? { InstallRecipe(method: .download, url: "https://www.apple.com/apple-intelligence/") }
    public var runsAlongside: Bool { true }
    let executable: String?

    /// `executable` overrides where the server program is (it sits next to the helper in the app).
    public init(executable: String? = nil) { self.executable = executable }

    var serverPath: String {
        executable ?? (Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("ghoststate-apple").path ?? "ghoststate-apple")
    }

    public func detect() -> EngineInstall {
        let ok = AppleOnDevice.status().available && FileManager.default.isExecutableFile(atPath: serverPath)
        return EngineInstall(installed: ok, executablePath: ok ? serverPath : nil)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        model.id == AppleOnDevice.modelID ? .compatible : .incompatible("Apple's engine runs only Apple's own on-device model.")
    }

    public func servedModelName(for model: ModelRecord) -> String { AppleOnDevice.servedName }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        let s = AppleOnDevice.status()
        guard s.available else { throw EngineError.requestFailed(s.reason ?? "Apple's model is not available.") }
        return LaunchSpec(executable: serverPath, arguments: ["--port", String(port)])
    }
}
