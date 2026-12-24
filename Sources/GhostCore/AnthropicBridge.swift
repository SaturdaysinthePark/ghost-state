import Foundation

/// Serves Anthropic's Messages API (what Claude Code speaks) on top of the OpenAI-style API every
/// local engine has: requests are translated to chat completions, answers translated back,
/// including tool use and streaming.
public enum AnthropicBridge {

    // MARK: request

    /// Anthropic request → OpenAI chat completion request (model name left for the router to set).
    public static func openAIRequest(from a: JSONValue) -> JSONValue {
        var messages: [JSONValue] = []
        if let system = text(of: a["system"]), !system.isEmpty {
            messages.append(["role": "system", "content": .string(system)])
        }
        if case .array(let list)? = a["messages"] {
            for m in list {
                let role = m["role"]?.stringValue ?? "user"
                guard case .array(let blocks) = normalizedBlocks(m["content"]) else { continue }
                if role == "assistant" {
                    var content = ""
                    var calls: [JSONValue] = []
                    for b in blocks {
                        switch b["type"]?.stringValue {
                        case "text": content += b["text"]?.stringValue ?? ""
                        case "tool_use":
                            let args = (try? String(decoding: GhostJSON.compactEncoder().encode(b["input"] ?? .object([:])), as: UTF8.self)) ?? "{}"
                            calls.append(["id": b["id"] ?? .string(UUID().uuidString), "type": "function",
                                          "function": ["name": b["name"] ?? "", "arguments": .string(args)]])
                        default: break   // thinking blocks are not sent back to local models
                        }
                    }
                    var msg: [String: JSONValue] = ["role": "assistant", "content": calls.isEmpty || !content.isEmpty ? .string(content) : .null]
                    if !calls.isEmpty { msg["tool_calls"] = .array(calls) }
                    messages.append(.object(msg))
                } else {
                    // Tool results become "tool" messages, which must directly follow the assistant's call.
                    var parts: [JSONValue] = []
                    for b in blocks {
                        switch b["type"]?.stringValue {
                        case "tool_result":
                            var result = text(of: b["content"]) ?? ""
                            if b["is_error"]?.boolValue == true { result = "Error: " + result }
                            messages.append(["role": "tool", "tool_call_id": b["tool_use_id"] ?? "", "content": .string(result)])
                        case "text":
                            parts.append(["type": "text", "text": b["text"] ?? ""])
                        case "image":
                            if let src = b["source"], src["type"]?.stringValue == "base64",
                               let media = src["media_type"]?.stringValue, let data = src["data"]?.stringValue {
                                parts.append(["type": "image_url", "image_url": ["url": .string("data:\(media);base64,\(data)")]])
                            }
                        default: break
                        }
                    }
                    if parts.isEmpty { continue }
                    let onlyText = parts.allSatisfy { $0["type"]?.stringValue == "text" }
                    let content: JSONValue = onlyText
                        ? .string(parts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n"))
                        : .array(parts)
                    messages.append(["role": "user", "content": content])
                }
            }
        }
        var out: [String: JSONValue] = ["messages": .array(messages)]
        if let mt = a["max_tokens"] { out["max_tokens"] = mt }
        for key in ["temperature", "top_p", "top_k"] { if let v = a[key] { out[key] = v } }
        if let stop = a["stop_sequences"] { out["stop"] = stop }
        if a["stream"]?.boolValue == true {
            out["stream"] = true
            out["stream_options"] = ["include_usage": true]
        }
        if case .array(let tools)? = a["tools"], !tools.isEmpty {
            out["tools"] = .array(tools.compactMap { t in
                guard let name = t["name"] else { return nil }   // server tools (web search…) have no local equivalent
                return ["type": "function", "function": ["name": name, "description": t["description"] ?? "",
                                                         "parameters": t["input_schema"] ?? ["type": "object"]]]
            })
            switch a["tool_choice"]?["type"]?.stringValue {
            case "any": out["tool_choice"] = "required"
            case "none": out["tool_choice"] = "none"
            case "tool": out["tool_choice"] = ["type": "function", "function": ["name": a["tool_choice"]?["name"] ?? ""]]
            default: break
            }
        }
        return .object(out)
    }

    /// Message content as a list of blocks ("hi" → [{type: text, text: hi}]).
    static func normalizedBlocks(_ content: JSONValue?) -> JSONValue {
        switch content {
        case .string(let s)?: return [["type": "text", "text": .string(s)]]
        case .array(let a)?: return .array(a)
        default: return .array([])
        }
    }

    /// Plain text of a string or a list of text blocks.
    static func text(of v: JSONValue?) -> String? {
        switch v {
        case .string(let s)?: return s
        case .array(let blocks)?: return blocks.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }.joined(separator: "\n")
        default: return nil
        }
    }

    // MARK: response

    static func stopReason(_ finish: String?) -> String {
        switch finish {
        case "length": return "max_tokens"
        case "tool_calls", "function_call": return "tool_use"
        default: return "end_turn"
        }
    }

    /// OpenAI chat completion → Anthropic message.
    public static func anthropicResponse(from o: JSONValue, model: String) -> JSONValue {
        let choice: JSONValue? = { if case .array(let c)? = o["choices"] { return c.first }; return nil }()
        let message = choice?["message"]
        var content: [JSONValue] = []
        if let t = message?["content"]?.stringValue, !t.isEmpty { content.append(["type": "text", "text": .string(t)]) }
        if case .array(let calls)? = message?["tool_calls"] {
            for c in calls {
                let args = c["function"]?["arguments"]?.stringValue ?? "{}"
                let input = (try? JSONDecoder().decode(JSONValue.self, from: Data(args.utf8))) ?? .object([:])
                content.append(["type": "tool_use", "id": c["id"] ?? .string("toolu_" + UUID().uuidString.prefix(12).lowercased()),
                                "name": c["function"]?["name"] ?? "", "input": input])
            }
        }
        return ["id": .string("msg_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24).lowercased()),
                "type": "message", "role": "assistant", "model": .string(model), "content": .array(content),
                "stop_reason": .string(stopReason(choice?["finish_reason"]?.stringValue)), "stop_sequence": .null,
                "usage": ["input_tokens": o["usage"]?["prompt_tokens"] ?? 0, "output_tokens": o["usage"]?["completion_tokens"] ?? 0]]
    }

    /// Turns an OpenAI chat-completion stream into Anthropic's event stream, one chunk at a time.
    public struct StreamTranslator {
        let model: String
        var started = false
        var index = -1
        /// The open content block: "text", or a tool call's index in the OpenAI stream.
        var open: Open?
        var stop = "end_turn"
        var inputTokens = 0, outputTokens = 0
        enum Open: Equatable { case text, tool(Int) }

        public init(model: String) { self.model = model }

        static func event(_ name: String, _ data: JSONValue) -> String {
            let json = (try? String(decoding: GhostJSON.compactEncoder().encode(data), as: UTF8.self)) ?? "{}"
            return "event: \(name)\ndata: \(json)\n\n"
        }

        mutating func start() -> String {
            started = true
            return Self.event("message_start", ["type": "message_start", "message": [
                "id": .string("msg_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24).lowercased()),
                "type": "message", "role": "assistant", "model": .string(model), "content": [],
                "stop_reason": .null, "stop_sequence": .null, "usage": ["input_tokens": 0, "output_tokens": 0]]])
        }

        mutating func close() -> String {
            guard open != nil else { return "" }
            open = nil
            return Self.event("content_block_stop", ["type": "content_block_stop", "index": .number(Double(index))])
        }

        /// Events for one OpenAI chunk (a decoded `data:` payload).
        public mutating func translate(_ chunk: JSONValue) -> String {
            var out = started ? "" : start()
            if let usage = chunk["usage"], usage != .null {
                inputTokens = Int(usage["prompt_tokens"]?.numberValue ?? Double(inputTokens))
                outputTokens = Int(usage["completion_tokens"]?.numberValue ?? Double(outputTokens))
            }
            guard case .array(let choices)? = chunk["choices"], let choice = choices.first else { return out }
            let delta = choice["delta"]
            if let t = delta?["content"]?.stringValue, !t.isEmpty {
                if open != .text {
                    out += close()
                    index += 1; open = .text
                    out += Self.event("content_block_start", ["type": "content_block_start", "index": .number(Double(index)),
                                                              "content_block": ["type": "text", "text": ""]])
                }
                out += Self.event("content_block_delta", ["type": "content_block_delta", "index": .number(Double(index)),
                                                          "delta": ["type": "text_delta", "text": .string(t)]])
            }
            if case .array(let calls)? = delta?["tool_calls"] {
                for call in calls {
                    let n = Int(call["index"]?.numberValue ?? 0)
                    if open != .tool(n) {
                        out += close()
                        index += 1; open = .tool(n)
                        out += Self.event("content_block_start", ["type": "content_block_start", "index": .number(Double(index)),
                            "content_block": ["type": "tool_use",
                                              "id": call["id"] ?? .string("toolu_" + UUID().uuidString.prefix(12).lowercased()),
                                              "name": call["function"]?["name"] ?? "", "input": .object([:])]])
                    }
                    if let args = call["function"]?["arguments"]?.stringValue, !args.isEmpty {
                        out += Self.event("content_block_delta", ["type": "content_block_delta", "index": .number(Double(index)),
                                                                  "delta": ["type": "input_json_delta", "partial_json": .string(args)]])
                    }
                }
            }
            if let finish = choice["finish_reason"]?.stringValue { stop = stopReason(finish) }
            return out
        }

        /// Closing events, once the engine's stream ends.
        public mutating func finish() -> String {
            var out = started ? "" : start()
            out += close()
            out += Self.event("message_delta", ["type": "message_delta",
                                                "delta": ["stop_reason": .string(stop), "stop_sequence": .null],
                                                "usage": ["input_tokens": .number(Double(inputTokens)), "output_tokens": .number(Double(outputTokens))]])
            out += Self.event("message_stop", ["type": "message_stop"])
            return out
        }
    }

    // MARK: serving

    static func error(_ status: Int, _ type: String, _ message: String) -> HTTPResponse {
        .json(["type": "error", "error": ["type": .string(type), "message": .string(message)]] as JSONValue, status: status)
    }

    static func handle(body: Data, router: ModelRouter, tool: String = "Unknown") async -> HTTPResponse {
        guard let request = try? JSONDecoder().decode(JSONValue.self, from: body), case .object = request else {
            return error(400, "invalid_request_error", "The request body is not a JSON object")
        }
        let requested = request["model"]?.stringValue ?? ""
        let target: (model: ModelRecord, run: EngineRun)
        do { target = try await router.target(for: requested, tool: tool) }
        catch EngineError.unknownModel { return Self.error(404, "not_found_error", await router.unknownModelMessage(requested)) }
        catch { return Self.error(503, "overloaded_error", error.localizedDescription) }
        guard case .object(var openAI) = openAIRequest(from: request) else { return error(400, "invalid_request_error", "Bad request") }
        openAI["model"] = .string(target.run.servedModelName)
        await router.tune(&openAI, for: target.model, tool: tool)
        let url = URL(string: target.run.baseURL + "/chat/completions")!
        let engines = router.service.engines
        let engineID = target.run.engineID
        let meter = router.meter(model: target.model, run: target.run, tool: tool, api: "anthropic")
        await engines.routedRequest(engineID: engineID, started: true)

        if request["stream"]?.boolValue != true {
            defer { Task { await engines.routedRequest(engineID: engineID, started: false) } }
            do {
                let r = try await HTTPClient.request(url, method: "POST", json: .object(openAI), timeout: 3600)
                if let j = r.json { meter.observe(j) }
                meter.finish(status: r.status)
                guard r.status == 200, let json = r.json else {
                    return error(502, "api_error", "The engine returned HTTP \(r.status): \(String(decoding: r.body.prefix(300), as: UTF8.self))")
                }
                return .json(anthropicResponse(from: json, model: requested))
            } catch {
                meter.finish(status: 0)
                return Self.error(502, "api_error", "The engine did not answer: \(error.localizedDescription)")
            }
        }

        let upstream = JSONValue.object(openAI)   // a constant, so the streaming task does not share a var
        let events = AsyncStream<Data> { continuation in
            let task = Task {
                var translator = StreamTranslator(model: requested)
                var status = 200
                defer {
                    meter.finish(status: status)
                    Task { await engines.routedRequest(engineID: engineID, started: false) }
                    continuation.finish()
                }
                do {
                    for try await line in HTTPClient.streamLines(url, json: upstream, timeout: 3600) {
                        if line.hasPrefix("status: ") {
                            status = Int(line.dropFirst(8)) ?? 0
                            if status != 200 {
                                continuation.yield(Data(StreamTranslator.event("error", ["type": "error", "error": [
                                    "type": "api_error", "message": .string("The engine returned HTTP \(status)")]]).utf8))
                                return
                            }
                            continue
                        }
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let chunk = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) else { continue }
                        meter.observe(chunk)
                        let out = translator.translate(chunk)
                        if !out.isEmpty { continuation.yield(Data(out.utf8)) }
                    }
                    continuation.yield(Data(translator.finish().utf8))
                } catch {
                    status = 0
                    continuation.yield(Data(StreamTranslator.event("error", ["type": "error", "error": [
                        "type": "api_error", "message": .string(error.localizedDescription)]]).utf8))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream", "X-Accel-Buffering": "no"], body: .stream(events))
    }

    /// Claude Code asks for token counts before sending; an estimate (about 4 characters a token) is enough.
    static func countTokens(body: Data) -> HTTPResponse {
        let chars = String(decoding: body, as: UTF8.self).count
        return .json(["input_tokens": .number(Double(max(1, chars / 4)))] as JSONValue)
    }
}
