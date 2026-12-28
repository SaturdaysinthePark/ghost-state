import Foundation

/// Ready-to-paste settings that point coding tools and scripts at the model router.
public enum ConnectGuide {
    /// Apps and tools that can use local models, grouped for the Connect gallery. Setup steps follow
    /// each app's own documentation (December 2026); `docs` links to it.
    public enum Tool: String, CaseIterable, Sendable, Identifiable {
        case claudeCode, openCode, aider, goose, codex
        case xcode, zed, vscode, continueDev, cline, roo
        case openWebUI, jan, raycast
        case python, llm, curl

        public var id: String { rawValue }

        public enum Group: String, CaseIterable, Sendable { case agents = "Coding agents", editors = "Editors", apps = "Chat apps", scripts = "Scripts" }

        public var group: Group {
            switch self {
            case .claudeCode, .openCode, .aider, .goose, .codex: .agents
            case .xcode, .zed, .vscode, .continueDev, .cline, .roo: .editors
            case .openWebUI, .jan, .raycast: .apps
            case .python, .llm, .curl: .scripts
            }
        }

        public var title: String {
            switch self {
            case .claudeCode: "Claude Code"
            case .openCode: "OpenCode"
            case .aider: "Aider"
            case .goose: "Goose"
            case .codex: "Codex CLI"
            case .xcode: "Xcode"
            case .zed: "Zed"
            case .vscode: "VS Code Copilot"
            case .continueDev: "Continue"
            case .cline: "Cline"
            case .roo: "Roo Code / Kilo Code"
            case .openWebUI: "Open WebUI"
            case .jan: "Jan"
            case .raycast: "Raycast"
            case .python: "Python"
            case .llm: "llm (CLI)"
            case .curl: "curl"
            }
        }

        public var summary: String {
            switch self {
            case .claudeCode: "Coding agent in Terminal"
            case .openCode: "Coding agent in Terminal"
            case .aider: "Pair programming in Terminal"
            case .goose: "Agent, Terminal or desktop"
            case .codex: "OpenAI's coding agent"
            case .xcode: "Coding assistant in Xcode 26"
            case .zed: "Agent panel in Zed"
            case .vscode: "Bring your own model"
            case .continueDev: "VS Code or JetBrains"
            case .cline: "VS Code extension"
            case .roo: "VS Code extensions"
            case .openWebUI: "Chat in the browser"
            case .jan: "Chat app"
            case .raycast: "Raycast AI (Pro)"
            case .python: "Scripts and notebooks"
            case .llm: "Simon Willison's llm"
            case .curl: "A quick test"
            }
        }

        /// The names Ghost State records requests from this app under (see `RequestRecord.tool`).
        public var requestNames: Set<String> {
            switch self {
            case .roo: ["Roo Code", "Kilo Code"]
            case .vscode: ["VS Code"]
            // The router records it as "Codex" (its User-Agent is codex_cli_rs/…), as stored history has it.
            case .codex: ["Codex", "Codex CLI"]
            case .llm: ["llm"]
            default: [title]
            }
        }

        /// What "Check it works" shows for this tool.
        public enum CheckResult: Equatable, Sendable {
            case waiting
            case connected(RequestRecord)
            case failed(RequestRecord)
            /// Nothing from this tool, but a request from an app that does not say what it is.
            case unrecognised(String)
        }

        /// Apps that do not name themselves (the OpenAI SDK's own agent, a plain HTTP library).
        public static let unnamedSenders: Set<String> = ["Python", "JavaScript", "Other", "Unknown"]

        /// What happened since setup began (`since`): this tool's newest request decides, answered
        /// (connected, by which model) or refused (failed, with why); a tool the person cancelled
        /// counts as reaching Ghost State. With nothing from it, a request from an app that does not
        /// name itself is pointed out, since it may well be this one.
        public func check(requests: [RequestRecord], since: Date) -> CheckResult {
            let recent = requests.filter { $0.time >= since }.sorted { $0.time > $1.time }
            if let mine = recent.first(where: { requestNames.contains($0.tool) }) {
                return mine.failed ? .failed(mine) : .connected(mine)
            }
            if let other = recent.first(where: { Self.unnamedSenders.contains($0.tool) && !requestNames.contains($0.tool) }) {
                return .unrecognised(other.tool)
            }
            return .waiting
        }

        /// False when the app cannot use Ghost State yet, and why.
        public var unsupportedReason: String? {
            switch self {
            default: nil
            }
        }

        public var docs: String? {
            switch self {
            case .claudeCode: "https://code.claude.com/docs/en/llm-gateway-connect"
            case .openCode: "https://opencode.ai/docs/providers/"
            case .aider: "https://aider.chat/docs/llms/openai-compat.html"
            case .goose: "https://goose-docs.ai/docs/getting-started/providers"
            case .codex: "https://learn.chatgpt.com/docs/config-file/config-advanced"
            case .xcode: "https://developer.apple.com/documentation/xcode/setting-up-coding-intelligence"
            case .zed: "https://zed.dev/docs/ai/use-api-access#openai-compatible"
            case .vscode: "https://code.visualstudio.com/docs/agent-customization/model-providers"
            case .continueDev: "https://docs.continue.dev/customize/model-providers/top-level/openai"
            case .cline: nil
            case .roo: "https://roocodeinc.github.io/Roo-Code/providers/openai-compatible"
            case .openWebUI: "https://docs.openwebui.com/getting-started/quick-start/connect-a-provider/starting-with-openai-compatible"
            case .jan: "https://docs.jan.ai/desktop/remote-models/custom-endpoint"
            case .raycast: "https://manual.raycast.com/ai/custom-providers"
            case .python: nil
            case .llm: "https://llm.datasette.io/en/stable/other-models.html"
            case .curl: nil
            }
        }
    }

    public struct Snippet: Sendable, Hashable {
        /// What to do with the text, in one sentence.
        public var instructions: String
        public var text: String
        /// Where it goes (a file path), when it is a file.
        public var file: String?
        /// A file of its own (Codex's profile), saved whole. Otherwise `file` is the person's own
        /// settings, which this is added to: saving over it would lose them.
        public var newFile = false
        /// The bold step title over it.
        public var stepTitle: String {
            guard let file else { return "Paste this" }
            return newFile ? "Save this as \(file)" : "Add this to \(file)"
        }
    }

    public static func baseURL(port: Int) -> String { "http://127.0.0.1:\(port)" }

    /// One line to paste in Terminal that asks the model a short question through the router: a quick
    /// test that the address and the model answer, before setting up a tool.
    public static func curl(model: String, port: Int) -> String {
        let body: [String: Any] = ["model": model, "max_tokens": 64,
                                   "messages": [["role": "user", "content": "Say hello in five words."]]]
        let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        let json = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "'", with: "'\\''")
        return "curl -s \(baseURL(port: port))/v1/chat/completions -H 'Content-Type: application/json' -d '\(json)'"
    }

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

    /// `allModels`: every model to list where an app shows a model picker (OpenCode); defaults to `model`.
    public static func snippet(for tool: Tool, model: String, port: Int = ModelRouter.defaultPort, contextTokens: Int = 32768,
                               allModels: [String]? = nil) -> Snippet {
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
            // Every model, so Ghost State shows in OpenCode's model picker as a provider; no top-level
            // "model", so OpenCode's own default stays as it is.
            let names = (allModels?.isEmpty == false ? allModels! : [model])
            let entries = names.map { n in "        \"\(n)\": { \"name\": \"\(n)\", \"limit\": { \"context\": \(contextTokens), \"output\": 8192 } }" }
                .joined(separator: ",\n")
            let json = """
            {
              "$schema": "https://opencode.ai/config.json",
              "provider": {
                "ghoststate": {
                  "npm": "@ai-sdk/openai-compatible",
                  "name": "Ghost State",
                  "options": { "baseURL": "\(base)/v1" },
                  "models": {
            \(entries)
                  }
                }
              }
            }
            """
            return Snippet(instructions: "Add this to ~/.config/opencode/opencode.json: if you already have one, add just the \"ghoststate\" part to its \"provider\" section; if not, this is the whole file. Ghost State then appears in OpenCode's model picker, in the app and in Terminal, with every model listed; your default model stays as it is.",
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
        case .roo:
            return Snippet(
                instructions: "In Roo Code (or Kilo Code) settings, choose the API provider \"OpenAI Compatible\" and enter these. Pick a model that handles tool calls well.",
                text: """
                Base URL:  \(base)/v1
                API Key:   ghoststate
                Model:     \(model)
                """)
        case .aider:
            return Snippet(
                instructions: "Run in your project. The openai/ prefix tells Aider to use an OpenAI-compatible server; a warning about unknown model details is harmless.",
                text: "OPENAI_API_BASE=\(base)/v1 OPENAI_API_KEY=ghoststate aider --model \"openai/\(model)\"")
        case .goose:
            return Snippet(
                instructions: "Start Goose with these settings for one session. (In Goose Desktop: Settings › Models › Configure providers › Add Custom Provider › OpenAI Compatible, with the same address and key.)",
                text: """
                OPENAI_HOST=\(base) \\
                OPENAI_BASE_PATH=v1/chat/completions \\
                OPENAI_API_KEY=ghoststate \\
                GOOSE_PROVIDER=openai \\
                GOOSE_MODEL="\(model)" \\
                goose session
                """)
        case .codex:
            // A profile in its own file (Codex 0.134 and later), so plain `codex` and its config.toml are
            // untouched; only `codex --profile ghoststate` is local.
            return Snippet(
                instructions: "Save this as ~/.codex/ghoststate.config.toml, then run codex --profile ghoststate. Your normal codex and its config.toml are unchanged.",
                text: """
                model_provider = "ghoststate"
                model = "\(model)"

                [model_providers.ghoststate]
                name = "Ghost State"
                base_url = "\(base)/v1"
                wire_api = "responses"
                """, file: "ghoststate.config.toml", newFile: true)
        case .xcode:
            return Snippet(
                instructions: "In Xcode: Settings › Intelligence › Add a Chat Provider › Locally Hosted. Enter the port below and click Add, then choose \(model) from the coding assistant's model menu.",
                text: "Port:  \(port)")
        case .zed:
            return Snippet(
                instructions: "Add this to Zed's settings.json (Zed › Settings › Open Settings), inside the outer { } beside your other settings, with a comma after the setting before it. When Zed asks for the provider's API key, enter ghoststate.",
                text: """
                "language_models": {
                  "openai_compatible": {
                    "Ghost State": {
                      "api_url": "\(base)/v1",
                      "available_models": [
                        { "name": "\(model)", "display_name": "\(model)", "max_tokens": \(contextTokens) }
                      ]
                    }
                  }
                }
                """, file: "settings.json")
        case .vscode:
            return Snippet(
                instructions: "In VS Code 1.122 or later: Command Palette › Chat: Manage Language Models › Add Models › Custom Endpoint, API type Chat Completions. Turn on tool calling for agent mode. (Copilot Business and Enterprise need their bring-your-own-key policy.)",
                text: """
                URL:      \(base)/v1/chat/completions
                API key:  ghoststate
                Model:    \(model)
                Context:  \(contextTokens)
                """)
        case .continueDev:
            return Snippet(
                instructions: "Add this to Continue's config.yaml (in the Continue panel: settings › Open config). If it already has a models: list, add just the entry under it.",
                text: """
                models:
                  - name: \(model) (Ghost State)
                    provider: openai
                    model: \(model)
                    apiBase: \(base)/v1
                    apiKey: ghoststate
                """, file: "config.yaml")
        case .openWebUI:
            return Snippet(
                instructions: "In Open WebUI: Settings › Connections › + › OpenAI-Compatible. If Open WebUI runs in Docker, use the second address. Then Verify Connection and Save.",
                text: """
                URL:      \(base)/v1
                          (Docker: http://host.docker.internal:\(port)/v1)
                API Key:  ghoststate
                Model ID: \(model)
                """)
        case .jan:
            return Snippet(
                instructions: "In Jan: Settings › Model Providers › Add Provider, format OpenAI-compatible. Jan lists the models itself; mark the ones that can call tools.",
                text: """
                Base URL:  \(base)/v1
                API Key:   ghoststate
                """)
        case .raycast:
            return Snippet(
                instructions: "Raycast Pro: Settings › AI › Reveal Providers Config, and add this to providers.yaml. If it already has a providers: list, add just the entry under it.",
                text: """
                providers:
                  - id: ghoststate
                    name: Ghost State
                    base_url: \(base)/v1
                    api_keys:
                      openai: ghoststate
                    models:
                      - id: "\(model)"
                        name: "\(model)"
                        context: \(contextTokens)
                """, file: "providers.yaml")
        case .llm:
            return Snippet(
                instructions: "Adds Ghost State's model to llm; then run llm -m \"\(model)\" \"Hello\".",
                text: "llm openai endpoint add \(base)/v1 -m \"\(model)\" --id \"\(model)\" --key ghoststate --supports-tools")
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
        /// Pictures shown with the text, as JPEG (see ChatImage.prepared).
        public var images: [Data] = []
        public init(role: String, content: String, images: [Data] = []) { self.role = role; self.content = content; self.images = images }

        public var json: JSONValue {
            guard !images.isEmpty else { return ["role": .string(role), "content": .string(content)] }
            let text: [JSONValue] = content.isEmpty ? [] : [["type": "text", "text": .string(content)]]
            return ["role": .string(role), "content": .array(images.map(ChatImage.part) + text)]
        }
    }

    /// How Ghost State's own Chat names itself to the router.
    public static let clientName = "Ghost State Chat"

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
        /// The engine stopped because it reached the token limit, not because the answer was finished.
        public var stoppedAtLimit: Bool?
        /// How long the model thought before its answer began.
        public var thinkingSeconds: Double?
    }

    /// The most a chat answer may run to. Engines differ when none is sent (mlx_lm.server stops at 512),
    /// so a high cap is sent instead; an engine still stops at the end of its context.
    public static let answerTokenLimit = 32768

    public static func stream(model: String, messages: [Message], maxTokens: Int = answerTokenLimit, temperature: Double? = nil,
                              port: Int = ModelRouter.defaultPort, client: String = clientName) -> AsyncThrowingStream<Event, Error> {
        var body: [String: JSONValue] = [
            "model": .string(model), "stream": true, "max_tokens": .number(Double(maxTokens)),
            "stream_options": ["include_usage": true],
            "messages": .array(messages.map(\.json)),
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
                var stoppedAtLimit = false
                var tags = ThinkTags()
                var thought: Date?, answered: Date?
                func say(_ part: (thinking: String, text: String)) {
                    if !part.thinking.isEmpty { if thought == nil { thought = Date() }; continuation.yield(.thinking(part.thinking)) }
                    if !part.text.isEmpty { if answered == nil { answered = Date() }; continuation.yield(.text(part.text)) }
                }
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
                        guard case .array(let choices)? = chunk["choices"], let choice = choices.first else { continue }
                        if choice["finish_reason"]?.stringValue == "length" { stoppedAtLimit = true }
                        guard let delta = choice["delta"] else { continue }
                        for key in ["reasoning_content", "reasoning"] {
                            if let r = delta[key]?.stringValue, !r.isEmpty {
                                if first == nil { first = Date() }
                                chunks += 1
                                say((r, ""))
                            }
                        }
                        if let t = delta["content"]?.stringValue, !t.isEmpty {
                            if first == nil { first = Date() }
                            chunks += 1
                            say(tags.take(t))
                        }
                    }
                    say(tags.finish())
                    let end = Date()
                    let tokens = usage.1 ?? chunks
                    let decode = first.map { end.timeIntervalSince($0) } ?? 0
                    continuation.yield(.done(Stats(promptTokens: usage.0, completionTokens: tokens,
                                                   timeToFirstToken: first.map { $0.timeIntervalSince(t0) },
                                                   seconds: end.timeIntervalSince(t0),
                                                   tokensPerSecond: decode > 0 ? Double(max(0, tokens - 1)) / decode : nil,
                                                   stoppedAtLimit: stoppedAtLimit ? true : nil,
                                                   thinkingSeconds: thought.map { (answered ?? end).timeIntervalSince($0) })))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension ConnectGuide.Tool {
    /// Where this tool shows up when it is installed: programs on PATH, apps, or editor extensions
    /// (folder name prefixes under ~/.vscode/extensions). Scripts (Python, curl) are never "found":
    /// they are always there, so they would crowd out the apps people actually use.
    var footprints: (programs: [String], apps: [String], extensions: [String]) {
        switch self {
        case .claudeCode: (["claude"], [], [])
        case .openCode: (["opencode"], ["OpenCode.app"], [])
        case .aider: (["aider"], [], [])
        case .goose: (["goose"], ["Goose.app"], [])
        case .codex: (["codex"], ["Codex.app"], [])
        case .xcode: ([], ["Xcode.app"], [])
        case .zed: (["zed"], ["Zed.app"], [])
        case .vscode: (["code"], ["Visual Studio Code.app"], [])
        case .continueDev: ([], [], ["continue.continue-"])
        case .cline: ([], [], ["saoudrizwan.claude-dev-"])
        case .roo: ([], [], ["rooveterinaryinc.roo-cline-"])
        case .openWebUI: (["open-webui"], [], [])
        case .jan: ([], ["Jan.app"], [])
        case .raycast: ([], ["Raycast.app"], [])
        case .llm: (["llm"], [], [])
        case .python, .curl: ([], [], [])
        }
    }

    public static func onPath(_ name: String) -> Bool {
        Supervisor.resolve(name, path: ProcessInfo.processInfo.environment["PATH"] ?? "") != nil
    }

    /// Tools installed on this Mac, in gallery order (UX K1).
    public static func detected(home: String = NSHomeDirectory(),
                                program: (String) -> Bool = ConnectGuide.Tool.onPath,
                                exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                                list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }) -> [ConnectGuide.Tool] {
        let extensions = list(home + "/.vscode/extensions") + list(home + "/.cursor/extensions")
        return allCases.filter { tool in
            let f = tool.footprints
            if f.programs.contains(where: program) { return true }
            if tool == .claudeCode, exists(home + "/.claude/local/claude") { return true }
            if f.apps.contains(where: { exists("/Applications/" + $0) || exists(home + "/Applications/" + $0) }) { return true }
            return f.extensions.contains { prefix in extensions.contains { $0.hasPrefix(prefix) } }
        }
    }
}
