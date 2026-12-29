import Foundation

/// Serves OpenAI's Responses API (what Codex CLI speaks) on top of the chat completions API every
/// local engine has. Requests are translated to chat completions and answers translated back,
/// with tool calls (function and free-form "custom" tools), reasoning text and streaming.
public enum ResponsesBridge {

    // MARK: request

    /// The chat request, and the names of free-form tools (their calls are answered as `custom_tool_call`).
    public struct Translated {
        public var chat: JSONValue
        public var customTools: Set<String>
    }

    /// Responses request → chat completion request (model name left for the router to set).
    public static func chatRequest(from r: JSONValue) -> Translated {
        var system: [String] = []
        if let i = r["instructions"]?.stringValue, !i.isEmpty { system.append(i) }
        var messages: [JSONValue] = []
        var pendingCalls: [JSONValue] = []
        var pendingText = ""

        func flushAssistant() {
            guard !pendingCalls.isEmpty || !pendingText.isEmpty else { return }
            var m: [String: JSONValue] = ["role": "assistant", "content": pendingText.isEmpty && !pendingCalls.isEmpty ? .null : .string(pendingText)]
            if !pendingCalls.isEmpty { m["tool_calls"] = .array(pendingCalls) }
            messages.append(.object(m))
            pendingCalls = []; pendingText = ""
        }

        switch r["input"] {
        case .string(let s)?:
            messages.append(["role": "user", "content": .string(s)])
        case .array(let items)?:
            for item in items {
                let type = item["type"]?.stringValue ?? (item["role"] != nil ? "message" : "")
                switch type {
                case "message":
                    let role = item["role"]?.stringValue ?? "user"
                    let (text, parts) = content(item["content"])
                    if role == "system" || role == "developer" {
                        // Local chat templates accept one system message, first: gather them all there.
                        if !text.isEmpty { system.append(text) }
                    } else if role == "assistant" {
                        pendingText += text
                    } else {
                        flushAssistant()
                        messages.append(["role": "user", "content": parts.allSatisfy({ $0["type"]?.stringValue == "text" })
                                         ? .string(text) : .array(parts)])
                    }
                case "function_call", "custom_tool_call", "local_shell_call":
                    let callID = item["call_id"]?.stringValue ?? item["id"]?.stringValue ?? "call_" + shortID()
                    let name = item["name"]?.stringValue ?? (type == "local_shell_call" ? "local_shell" : "")
                    let args: String
                    if type == "function_call" { args = item["arguments"]?.stringValue ?? "{}" }
                    else if type == "custom_tool_call" { args = encode(["input": item["input"] ?? ""]) }
                    else { args = encode(item["action"] ?? .object([:])) }
                    pendingCalls.append(["id": .string(callID), "type": "function", "function": ["name": .string(name), "arguments": .string(args)]])
                case "function_call_output", "custom_tool_call_output", "local_shell_call_output":
                    flushAssistant()
                    let out: String
                    switch item["output"] {
                    case .string(let s)?: out = s
                    case .array?: out = content(item["output"]).0
                    case let v?: out = encode(v)
                    case nil: out = ""
                    }
                    messages.append(["role": "tool", "tool_call_id": item["call_id"] ?? "", "content": .string(out)])
                default:
                    break   // reasoning and other items are not sent back to local models
                }
            }
        default:
            break
        }
        flushAssistant()
        if !system.isEmpty { messages.insert(["role": "system", "content": .string(system.joined(separator: "\n\n"))], at: 0) }

        var out: [String: JSONValue] = ["messages": .array(messages)]
        if let m = r["max_output_tokens"], m != .null { out["max_tokens"] = m }
        for key in ["temperature", "top_p", "parallel_tool_calls"] { if let v = r[key], v != .null { out[key] = v } }
        if r["stream"]?.boolValue == true {
            out["stream"] = true
            out["stream_options"] = ["include_usage": true]
        }
        var custom: Set<String> = []
        if case .array(let tools)? = r["tools"], !tools.isEmpty {
            let fns: [JSONValue] = tools.compactMap { t in
                guard let name = t["name"]?.stringValue else { return nil }   // hosted tools (web search…) have no local equivalent
                switch t["type"]?.stringValue {
                case "function":
                    return ["type": "function", "function": ["name": .string(name), "description": t["description"] ?? "",
                                                             "parameters": t["parameters"] ?? ["type": "object", "properties": [:]]]]
                case "custom":
                    // A free-form tool (Codex's apply_patch): the model writes plain text, carried as {"input": "…"}.
                    custom.insert(name)
                    var about = t["description"]?.stringValue ?? ""
                    if let g = t["format"]?["definition"]?.stringValue, !g.isEmpty { about += "\n\nThe input must follow this grammar:\n" + g }
                    return ["type": "function", "function": ["name": .string(name), "description": .string(about),
                                                             "parameters": ["type": "object", "required": ["input"],
                                                                            "properties": ["input": ["type": "string", "description": "The tool's raw input text"]]]]]
                default:
                    return nil
                }
            }
            if !fns.isEmpty { out["tools"] = .array(fns) }
            switch r["tool_choice"] {
            case .string(let s)? where ["auto", "none", "required"].contains(s): out["tool_choice"] = .string(s)
            case .object? where r["tool_choice"]?["name"] != nil:
                out["tool_choice"] = ["type": "function", "function": ["name": r["tool_choice"]?["name"] ?? ""]]
            default: break
            }
        }
        if let f = r["text"]?["format"], f["type"]?.stringValue == "json_schema" {
            out["response_format"] = ["type": "json_schema", "json_schema": ["name": f["name"] ?? "answer", "schema": f["schema"] ?? .object([:]),
                                                                             "strict": f["strict"] ?? false]]
        }
        return Translated(chat: .object(out), customTools: custom)
    }

    /// Text of a content value (string or parts), and the parts in chat form (text and images).
    static func content(_ v: JSONValue?) -> (String, [JSONValue]) {
        switch v {
        case .string(let s)?: return (s, [["type": "text", "text": .string(s)]])
        case .array(let parts)?:
            var text: [String] = [], out: [JSONValue] = []
            for p in parts {
                switch p["type"]?.stringValue {
                case "input_text", "output_text", "text", "summary_text":
                    let t = p["text"]?.stringValue ?? ""
                    text.append(t); out.append(["type": "text", "text": .string(t)])
                case "input_image":
                    if let url = p["image_url"]?.stringValue { out.append(["type": "image_url", "image_url": ["url": .string(url)]]) }
                default: break
                }
            }
            return (text.joined(separator: "\n"), out)
        default: return ("", [])
        }
    }

    static func encode(_ v: JSONValue) -> String {
        (try? String(decoding: GhostJSON.compactEncoder().encode(v), as: UTF8.self)) ?? "{}"
    }
    static func shortID() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24).lowercased()) }

    // MARK: response

    static func responseObject(id: String, model: String, created: Int, status: String, output: [JSONValue],
                               input: Int, outputTokens: Int, reasoning: Int = 0) -> JSONValue {
        ["id": .string(id), "object": "response", "created_at": .number(Double(created)), "status": .string(status),
         "model": .string(model), "output": .array(output), "error": .null, "incomplete_details": .null,
         "parallel_tool_calls": true, "tool_choice": "auto", "tools": [],
         "usage": ["input_tokens": .number(Double(input)), "input_tokens_details": ["cached_tokens": 0],
                   "output_tokens": .number(Double(outputTokens)), "output_tokens_details": ["reasoning_tokens": .number(Double(reasoning))],
                   "total_tokens": .number(Double(input + outputTokens))]]
    }

    static func callItem(callID: String, name: String, arguments: String, custom: Bool, id: String) -> JSONValue {
        if custom {
            let decoded = (try? JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8)))?["input"]?.stringValue ?? arguments
            return ["type": "custom_tool_call", "id": .string(id), "call_id": .string(callID), "name": .string(name),
                    "input": .string(decoded), "status": "completed"]
        }
        return ["type": "function_call", "id": .string(id), "call_id": .string(callID), "name": .string(name),
                "arguments": .string(arguments), "status": "completed"]
    }

    /// Chat completion → Responses response.
    public static func response(from o: JSONValue, model: String, customTools: Set<String>) -> JSONValue {
        let choice: JSONValue? = { if case .array(let c)? = o["choices"] { return c.first }; return nil }()
        let message = choice?["message"]
        var output: [JSONValue] = []
        if let r = message?["reasoning_content"]?.stringValue ?? message?["reasoning"]?.stringValue, !r.isEmpty {
            output.append(["type": "reasoning", "id": .string("rs_" + shortID()), "summary": [],
                           "content": [["type": "reasoning_text", "text": .string(r)]]])
        }
        if let t = message?["content"]?.stringValue, !t.isEmpty {
            output.append(["type": "message", "id": .string("msg_" + shortID()), "status": "completed", "role": "assistant",
                           "content": [["type": "output_text", "text": .string(t), "annotations": []]]])
        }
        if case .array(let calls)? = message?["tool_calls"] {
            for c in calls {
                let name = c["function"]?["name"]?.stringValue ?? ""
                output.append(callItem(callID: c["id"]?.stringValue ?? "call_" + shortID(), name: name,
                                       arguments: c["function"]?["arguments"]?.stringValue ?? "{}",
                                       custom: customTools.contains(name), id: (customTools.contains(name) ? "ctc_" : "fc_") + shortID()))
            }
        }
        let status = choice?["finish_reason"]?.stringValue == "length" ? "incomplete" : "completed"
        var r = responseObject(id: "resp_" + shortID(), model: model, created: Int(Date().timeIntervalSince1970), status: status, output: output,
                               input: Int(o["usage"]?["prompt_tokens"]?.numberValue ?? 0), outputTokens: Int(o["usage"]?["completion_tokens"]?.numberValue ?? 0))
        if status == "incomplete", case .object(var obj) = r { obj["incomplete_details"] = ["reason": "max_output_tokens"]; r = .object(obj) }
        return r
    }

    /// Turns a chat-completion stream into the Responses event stream, one chunk at a time.
    public struct StreamTranslator {
        let model: String
        let customTools: Set<String>
        let id = "resp_" + ResponsesBridge.shortID()
        let created = Int(Date().timeIntervalSince1970)
        var sequence = 0
        var started = false
        /// Finished output items, in order.
        var output: [JSONValue] = []
        var open: Open?
        var text = ""
        var itemID = ""
        /// Tool calls being streamed, by their index in the chat stream.
        var calls: [Int: (id: String, callID: String, name: String, args: String, output: Int)] = [:]
        var callOrder: [Int] = []
        var inputTokens = 0, outputTokens = 0
        var truncated = false
        enum Open: Equatable { case reasoning, message }

        public init(model: String, customTools: Set<String> = []) { self.model = model; self.customTools = customTools }

        mutating func event(_ type: String, _ fields: [String: JSONValue]) -> String {
            var f = fields
            f["type"] = .string(type)
            f["sequence_number"] = .number(Double(sequence))
            sequence += 1
            return "event: \(type)\ndata: \(ResponsesBridge.encode(.object(f)))\n\n"
        }

        mutating func start() -> String {
            started = true
            let r = responseObject(id: id, model: model, created: created, status: "in_progress", output: [], input: 0, outputTokens: 0)
            return event("response.created", ["response": r]) + event("response.in_progress", ["response": r])
        }

        /// Closes the open reasoning or message item.
        mutating func closeText() -> String {
            guard let o = open else { return "" }
            open = nil
            let index = Double(output.count)
            var out = ""
            let item: JSONValue
            switch o {
            case .reasoning:
                out += event("response.reasoning_text.done", ["item_id": .string(itemID), "output_index": .number(index), "content_index": 0, "text": .string(text)])
                item = ["type": "reasoning", "id": .string(itemID), "summary": [], "content": [["type": "reasoning_text", "text": .string(text)]]]
            case .message:
                let part: JSONValue = ["type": "output_text", "text": .string(text), "annotations": []]
                out += event("response.output_text.done", ["item_id": .string(itemID), "output_index": .number(index), "content_index": 0, "text": .string(text)])
                out += event("response.content_part.done", ["item_id": .string(itemID), "output_index": .number(index), "content_index": 0, "part": part])
                item = ["type": "message", "id": .string(itemID), "status": "completed", "role": "assistant", "content": [part]]
            }
            out += event("response.output_item.done", ["output_index": .number(index), "item": item])
            output.append(item)
            text = ""
            return out
        }

        mutating func openText(_ kind: Open) -> String {
            var out = ""
            if open != kind { out += closeText() } else { return "" }
            open = kind
            itemID = (kind == .reasoning ? "rs_" : "msg_") + ResponsesBridge.shortID()
            let index = Double(output.count)
            switch kind {
            case .reasoning:
                out += event("response.output_item.added", ["output_index": .number(index),
                                                            "item": ["type": "reasoning", "id": .string(itemID), "summary": [], "content": []]])
            case .message:
                out += event("response.output_item.added", ["output_index": .number(index),
                                                            "item": ["type": "message", "id": .string(itemID), "status": "in_progress", "role": "assistant", "content": []]])
                out += event("response.content_part.added", ["item_id": .string(itemID), "output_index": .number(index), "content_index": 0,
                                                             "part": ["type": "output_text", "text": "", "annotations": []]])
            }
            return out
        }

        /// Events for one chat chunk (a decoded `data:` payload).
        public mutating func translate(_ chunk: JSONValue) -> String {
            var out = started ? "" : start()
            if let usage = chunk["usage"], usage != .null {
                inputTokens = Int(usage["prompt_tokens"]?.numberValue ?? Double(inputTokens))
                outputTokens = Int(usage["completion_tokens"]?.numberValue ?? Double(outputTokens))
            }
            guard case .array(let choices)? = chunk["choices"], let choice = choices.first else { return out }
            let delta = choice["delta"]
            if let r = delta?["reasoning_content"]?.stringValue ?? delta?["reasoning"]?.stringValue, !r.isEmpty, calls.isEmpty {
                out += openText(.reasoning)
                text += r
                out += event("response.reasoning_text.delta", ["item_id": .string(itemID), "output_index": .number(Double(output.count)),
                                                               "content_index": 0, "delta": .string(r)])
            }
            if let t = delta?["content"]?.stringValue, !t.isEmpty, calls.isEmpty {
                out += openText(.message)
                text += t
                out += event("response.output_text.delta", ["item_id": .string(itemID), "output_index": .number(Double(output.count)),
                                                            "content_index": 0, "delta": .string(t)])
            }
            if case .array(let list)? = delta?["tool_calls"] {
                out += closeText()
                for call in list {
                    let n = Int(call["index"]?.numberValue ?? 0)
                    if calls[n] == nil {
                        let name = call["function"]?["name"]?.stringValue ?? ""
                        let custom = customTools.contains(name)
                        let entry = (id: (custom ? "ctc_" : "fc_") + ResponsesBridge.shortID(),
                                     callID: call["id"]?.stringValue ?? "call_" + ResponsesBridge.shortID(),
                                     name: name, args: "", output: output.count + callOrder.count)
                        calls[n] = entry
                        callOrder.append(n)
                        let added: JSONValue = custom
                            ? ["type": "custom_tool_call", "id": .string(entry.id), "call_id": .string(entry.callID), "name": .string(name), "input": "", "status": "in_progress"]
                            : ["type": "function_call", "id": .string(entry.id), "call_id": .string(entry.callID), "name": .string(name), "arguments": "", "status": "in_progress"]
                        out += event("response.output_item.added", ["output_index": .number(Double(entry.output)), "item": added])
                    }
                    if let args = call["function"]?["arguments"]?.stringValue, !args.isEmpty, let c = calls[n] {
                        calls[n]?.args += args
                        // Free-form tools' input is only known once the JSON wrapper is complete, so only
                        // function calls stream their arguments.
                        if !customTools.contains(c.name) {
                            out += event("response.function_call_arguments.delta", ["item_id": .string(c.id), "output_index": .number(Double(c.output)), "delta": .string(args)])
                        }
                    }
                }
            }
            if choice["finish_reason"]?.stringValue == "length" { truncated = true }
            return out
        }

        /// Closing events, once the engine's stream ends.
        public mutating func finish() -> String {
            var out = started ? "" : start()
            out += closeText()
            for n in callOrder {
                guard let c = calls[n] else { continue }
                let custom = customTools.contains(c.name)
                let args = c.args.isEmpty ? "{}" : c.args
                if !custom {
                    out += event("response.function_call_arguments.done", ["item_id": .string(c.id), "output_index": .number(Double(c.output)), "arguments": .string(args)])
                }
                let item = ResponsesBridge.callItem(callID: c.callID, name: c.name, arguments: args, custom: custom, id: c.id)
                out += event("response.output_item.done", ["output_index": .number(Double(c.output)), "item": item])
                output.append(item)
            }
            var r = responseObject(id: id, model: model, created: created, status: truncated ? "incomplete" : "completed", output: output,
                                   input: inputTokens, outputTokens: outputTokens)
            if truncated, case .object(var obj) = r { obj["incomplete_details"] = ["reason": "max_output_tokens"]; r = .object(obj) }
            out += event(truncated ? "response.incomplete" : "response.completed", ["response": r])
            return out
        }

        /// A failure after the stream began.
        public mutating func fail(_ message: String) -> String {
            var out = started ? "" : start()
            var r = responseObject(id: id, model: model, created: created, status: "failed", output: output, input: inputTokens, outputTokens: outputTokens)
            if case .object(var obj) = r { obj["error"] = ["code": "server_error", "message": .string(message)]; r = .object(obj) }
            out += event("response.failed", ["response": r])
            return out
        }
    }

    // MARK: serving

    static func error(_ status: Int, _ message: String, type: String = "invalid_request_error") -> HTTPResponse {
        .json(["error": ["message": .string(message), "type": .string(type), "code": .null]] as JSONValue, status: status)
    }

    static func handle(body: Data, router: ModelRouter, tool: String = "Unknown") async -> HTTPResponse {
        guard let request = try? JSONDecoder().decode(JSONValue.self, from: body), case .object = request else {
            return error(400, "The request body is not a JSON object")
        }
        let requested = request["model"]?.stringValue ?? ""
        let target: (model: ModelRecord, run: EngineRun)
        do { target = try await router.target(for: requested, tool: tool) }
        catch EngineError.unknownModel { return Self.error(404, await router.unknownModelMessage(requested), type: "invalid_request_error") }
        catch { return Self.error(503, error.localizedDescription, type: "server_error") }
        let translated = chatRequest(from: request)
        guard case .object(var chat) = translated.chat else { return error(400, "Bad request") }
        chat["model"] = .string(target.run.servedModelName)
        await router.tune(&chat, for: target.model, tool: tool)
        let url = URL(string: target.run.baseURL + "/chat/completions")!
        let engines = router.service.engines
        let engineID = target.run.engineID
        let meter = router.meter(model: target.model, run: target.run, tool: tool, api: "responses")
        let custom = translated.customTools
        await engines.routedRequest(engineID: engineID, started: true)

        if request["stream"]?.boolValue != true {
            defer { Task { await engines.routedRequest(engineID: engineID, started: false) } }
            do {
                let r = try await HTTPClient.request(url, method: "POST", json: .object(chat), timeout: 3600)
                if let j = r.json { meter.observe(j) }
                meter.finish(status: r.status)
                guard r.status == 200, let json = r.json else {
                    return error(502, "The engine returned HTTP \(r.status): \(String(decoding: r.body.prefix(300), as: UTF8.self))", type: "server_error")
                }
                return .json(response(from: json, model: requested, customTools: custom))
            } catch {
                meter.finish(status: 0)
                return Self.error(502, "The engine did not answer: \(error.localizedDescription)", type: "server_error")
            }
        }

        let upstream = JSONValue.object(chat)
        let events = AsyncStream<Data> { continuation in
            let task = Task {
                var translator = StreamTranslator(model: requested, customTools: custom)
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
                            if status != 200 { continuation.yield(Data(translator.fail("The engine returned HTTP \(status)").utf8)); return }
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
                    continuation.yield(Data(translator.fail(error.localizedDescription).utf8))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream", "X-Accel-Buffering": "no"], body: .stream(events))
    }
}
