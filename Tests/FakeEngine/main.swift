import Foundation
import GhostCore

// A stand-in for an inference engine, used by the checks.
//   --port N            listen on 127.0.0.1:N
//   --ready-after S     /health returns 503 for S seconds (simulates loading a model)
//   --exit-after S      exit S seconds after start with --exit-code (simulates a crash)
//   --exit-code C       exit code for --exit-after (default 1)
//   --fail-at-start     print an error and exit 2 before listening (simulates a bad flag)
//   --fail-message TEXT the line --fail-at-start prints (default: an unknown model format)
//   --tokens N          completion_tokens reported by /v1/chat/completions (default 100)
//   --gen-seconds S     time taken to "generate" (default 0.2)
//   --efforts L,L       reasoning_effort levels the "chat template" accepts; others get llama.cpp's 400

func arg(_ name: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: name), i + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[i + 1]
}
setvbuf(stdout, nil, _IOLBF, 0)
let port = UInt16(arg("--port") ?? "0") ?? 0
let readyAfter = Double(arg("--ready-after") ?? "0") ?? 0
let tokens = Int(arg("--tokens") ?? "100") ?? 100
let genSeconds = Double(arg("--gen-seconds") ?? "0.2") ?? 0.2
let started = Date()
let efforts = arg("--efforts")?.split(separator: ",").map(String.init)

if CommandLine.arguments.contains("--fail-at-start") {
    print("fake-engine: error: " + (arg("--fail-message") ?? "unknown model format, cannot load"))
    exit(2)
}
if let s = arg("--exit-after").flatMap(Double.init) {
    let code = Int32(arg("--exit-code") ?? "1") ?? 1
    DispatchQueue.global().asyncAfter(deadline: .now() + s) { print("fake-engine: crashing with \(code)"); exit(code) }
}

let server = HTTPServer(port: port) { req in
    switch (req.method, req.path) {
    case ("GET", "/health"):
        return Date().timeIntervalSince(started) >= readyAfter
            ? .json(["status": "ok"]) : .error(503, "loading model")
    case ("POST", "/v1/chat/completions") where efforts != nil && {
            let e = (try? JSONDecoder().decode(JSONValue.self, from: req.body))?["reasoning_effort"]?.stringValue
            return e != nil && !efforts!.contains(e!)
        }():
        let e = (try? JSONDecoder().decode(JSONValue.self, from: req.body))?["reasoning_effort"]?.stringValue ?? ""
        let message = "reasoning_effort \"\(e)\" is not supported by the chat template, supported levels: " + efforts!.joined(separator: ", ")
        return .json(["error": ["code": 400, "message": .string(message), "type": "invalid_request_error"]] as JSONValue, status: 400)
    case ("POST", "/v1/audio/speech"):
        // Echo what was asked, as "audio".
        let j = try? JSONDecoder().decode(JSONValue.self, from: req.body)
        let text = "RIFF|\(j?["model"]?.stringValue ?? "")|\(j?["input"]?.stringValue ?? "")|voice=\(j?["voice"]?.stringValue ?? "-")"
        return HTTPResponse(status: 200, headers: ["Content-Type": "audio/wav"], body: .data(Data(text.utf8)))
    case ("POST", "/v1/audio/transcriptions"):
        // The form as text, so the check can see which fields arrived.
        let body = String(decoding: req.body, as: UTF8.self)
        return .json(["text": .string("heard"), "form": .string(body)] as JSONValue)
    case ("POST", "/v1/chat/completions") where String(decoding: req.body, as: UTF8.self).contains("\"stream\":true"):
        // Stream: first token after half the time, then the rest, then usage, then [DONE].
        let stream = AsyncStream<String> { c in
            Task {
                try? await Task.sleep(nanoseconds: UInt64(genSeconds / 2 * 1e9))
                for i in 0..<10 {
                    c.yield(#"{"choices":[{"delta":{"content":"tok\#(i) "}}]}"#)
                    try? await Task.sleep(nanoseconds: UInt64(genSeconds / 20 * 1e9))
                }
                c.yield(#"{"choices":[],"usage":{"prompt_tokens":700,"completion_tokens":\#(tokens)}}"#)
                c.yield("[DONE]")
                c.finish()
            }
        }
        return .init(status: 200, body: .events(stream))
    case ("POST", "/v1/chat/completions") where String(decoding: req.body, as: UTF8.self).contains("\"tools\""):
        // Asked with tools: call the first one, with a camelCase argument.
        let request = (try? JSONDecoder().decode(JSONValue.self, from: req.body)) ?? .null
        var name = "tool"
        if case .array(let tools)? = request["tools"], let n = tools.first?["function"]?["name"]?.stringValue { name = n }
        let body: JSONValue = ["choices": [["message": ["content": "", "tool_calls": [["id": "call_1", "type": "function",
            "function": ["name": .string(name), "arguments": #"{"filePath":"/tmp/a.txt"}"#]]]], "finish_reason": "tool_calls"]],
            "usage": ["prompt_tokens": 50, "completion_tokens": 7], "model": request["model"] ?? .null]
        return .json(body)
    case ("POST", "/v1/chat/completions"):
        try? await Task.sleep(nanoseconds: UInt64(genSeconds * 1e9))
        let request = (try? JSONDecoder().decode(JSONValue.self, from: req.body)) ?? .null
        let body: JSONValue = ["choices": [["message": ["content": "def f(): pass"], "finish_reason": "stop"]],
                               "usage": ["prompt_tokens": 10, "completion_tokens": .number(Double(tokens))], "model": request["model"] ?? .null]
        return .json(body)
    default:
        return .error(404, "not found")
    }
}
do {
    let bound = try server.start()
    print("fake-engine: listening on \(bound)")
} catch {
    print("fake-engine: cannot listen: \(error)")
    exit(3)
}
dispatchMain()
