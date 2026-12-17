import Foundation

/// Ready-to-paste settings that point coding tools and scripts at the model router.
public enum ConnectGuide {
    public enum Tool: String, CaseIterable, Sendable, Identifiable {
        case claudeCode, openCode, cline, python, curl
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .claudeCode: return "Claude Code"
            case .openCode: return "OpenCode"
            case .cline: return "Cline"
            case .python: return "Python"
            case .curl: return "curl"
            }
        }
    }

    public struct Snippet: Sendable, Hashable {
        /// What to do with the text, in one sentence.
        public var instructions: String
        public var text: String
        /// Where it goes (a file path), when it is a file.
        public var file: String?
    }

    public static func baseURL(port: Int) -> String { "http://127.0.0.1:\(port)" }

    /// What Claude Code needs to talk to Ghost State, for one session only (see `ghoststate claude`).
    /// Every model slot points at the same local model, so sub-agents and quick tasks use it too.
    public static func claudeEnvironment(model: String, port: Int = ModelRouter.defaultPort, contextTokens: Int = 32768) -> [(String, String)] {
        [("ANTHROPIC_BASE_URL", baseURL(port: port)),
         ("ANTHROPIC_AUTH_TOKEN", "ghoststate"),
         ("ANTHROPIC_MODEL", model),
         ("ANTHROPIC_DEFAULT_OPUS_MODEL", model),
         ("ANTHROPIC_DEFAULT_SONNET_MODEL", model),
         ("ANTHROPIC_DEFAULT_HAIKU_MODEL", model),
         ("CLAUDE_CODE_MAX_CONTEXT_TOKENS", String(contextTokens)),
         ("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "1")]
    }

    public static func snippet(for tool: Tool, model: String, port: Int = ModelRouter.defaultPort, contextTokens: Int = 32768) -> Snippet {
        let base = baseURL(port: port)
        switch tool {
        case .claudeCode:
            // Settings written in front of the command apply to that one process: the shell, other
            // terminals and every other Claude Code session keep using the person's Claude account.
            let env = claudeEnvironment(model: model, port: port, contextTokens: contextTokens)
            let lines = env.map { k, v in "\(k)=\(v.contains(" ") || v.contains("-") ? "\"\(v)\"" : v) \\" }
            return Snippet(
                instructions: "Paste into Terminal to start one Claude Code session on this model. Only this session uses it: your shell and your other Claude Code sessions keep using your Claude account. (Avoid putting these in ~/.claude/settings.json, which would switch every session.)",
                text: (["env -u ANTHROPIC_API_KEY \\"] + lines + ["claude"]).joined(separator: "\n"))   // a key in the shell would win over the local address
        case .openCode:
            let json = """
            {
              "$schema": "https://opencode.ai/config.json",
              "provider": {
                "ghoststate": {
                  "npm": "@ai-sdk/openai-compatible",
                  "name": "Ghost State",
                  "options": { "baseURL": "\(base)/v1" },
                  "models": {
                    "\(model)": { "name": "\(model)", "limit": { "context": \(contextTokens), "output": 8192 } }
                  }
                }
              },
              "model": "ghoststate/\(model)"
            }
            """
            return Snippet(instructions: "Save as opencode.json in your project (or ~/.config/opencode/opencode.json for all projects).",
                           text: json, file: "opencode.json")
        case .cline:
            return Snippet(
                instructions: "In Cline's settings choose the API provider \"OpenAI Compatible\" and enter:",
                text: """
                Base URL:  \(base)/v1
                API Key:   ghoststate
                Model ID:  \(model)
                Context window size:  \(contextTokens)
                """)
        case .python:
            return Snippet(
                instructions: "Any OpenAI client works; install it with `pip install openai`.",
                text: """
                from openai import OpenAI

                client = OpenAI(base_url="\(base)/v1", api_key="ghoststate")
                reply = client.chat.completions.create(
                    model="\(model)",
                    messages=[{"role": "user", "content": "Hello!"}],
                )
                print(reply.choices[0].message.content)
                """)
        case .curl:
            return Snippet(
                instructions: "The router starts the model if it is not running, then answers.",
                text: """
                curl \(base)/v1/chat/completions \\
                  -H "Content-Type: application/json" \\
                  -d '{"model": "\(model)", "messages": [{"role": "user", "content": "Hello!"}]}'
                """)
        }
    }
}

/// Streams chat replies through the model router: used by the app's chat and compare views.
public enum RouterChat {
    public struct Message: Codable, Sendable, Hashable {
        public var role: String
        public var content: String
        public init(role: String, content: String) { self.role = role; self.content = content }
    }

    public enum Event: Sendable, Hashable {
        case thinking(String)
        case text(String)
        /// The reply is complete.
        case done(Stats)
    }

    public struct Stats: Sendable, Hashable, Codable {
        public var promptTokens: Int?
        public var completionTokens: Int?
        public var timeToFirstToken: Double?
        public var seconds: Double
        /// Generation speed after the first token.
        public var tokensPerSecond: Double?
    }

    public static func stream(model: String, messages: [Message], maxTokens: Int = 2048, temperature: Double? = nil,
                              port: Int = ModelRouter.defaultPort, client: String = "Ghost State Chat") -> AsyncThrowingStream<Event, Error> {
        var body: [String: JSONValue] = [
            "model": .string(model), "stream": true, "max_tokens": .number(Double(maxTokens)),
            "stream_options": ["include_usage": true],
            "messages": .array(messages.map { ["role": .string($0.role), "content": .string($0.content)] }),
        ]
        if let temperature { body["temperature"] = .number(temperature) }
        let request = JSONValue.object(body)
        let url = URL(string: ConnectGuide.baseURL(port: port) + "/v1/chat/completions")!
        return AsyncThrowingStream { continuation in
            let task = Task {
                let t0 = Date()
                var first: Date?
                var chunks = 0
                var usage: (Int?, Int?) = (nil, nil)
                do {
                    for try await line in HTTPClient.streamLines(url, json: request, timeout: 3600, headers: ["X-GhostState-Client": client]) {
                        if line.hasPrefix("status: ") {
                            let status = Int(line.dropFirst(8)) ?? 0
                            if status != 200 { throw EngineError.requestFailed("The router answered HTTP \(status)") }
                            continue
                        }
                        if !line.hasPrefix("data:") {
                            // A plain JSON error (for example, the model could not be started).
                            if let err = (try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)))?["error"]?["message"]?.stringValue {
                                throw EngineError.requestFailed(err)
                            }
                            continue
                        }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let chunk = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) else { continue }
                        if let message = chunk["error"]?["message"]?.stringValue { throw EngineError.requestFailed(message) }
                        if let u = chunk["usage"], u != .null {
                            usage = (u["prompt_tokens"]?.numberValue.map { Int($0) }, u["completion_tokens"]?.numberValue.map { Int($0) })
                        }
                        guard case .array(let choices)? = chunk["choices"], let delta = choices.first?["delta"] else { continue }
                        for key in ["reasoning_content", "reasoning"] {
                            if let r = delta[key]?.stringValue, !r.isEmpty {
                                if first == nil { first = Date() }
                                chunks += 1
                                continuation.yield(.thinking(r))
                            }
                        }
                        if let t = delta["content"]?.stringValue, !t.isEmpty {
                            if first == nil { first = Date() }
                            chunks += 1
                            continuation.yield(.text(t))
                        }
                    }
                    let end = Date()
                    let tokens = usage.1 ?? chunks
                    let decode = first.map { end.timeIntervalSince($0) } ?? 0
                    continuation.yield(.done(Stats(promptTokens: usage.0, completionTokens: tokens,
                                                   timeToFirstToken: first.map { $0.timeIntervalSince(t0) },
                                                   seconds: end.timeIntervalSince(t0),
                                                   tokensPerSecond: decode > 0 ? Double(max(0, tokens - 1)) / decode : nil)))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
