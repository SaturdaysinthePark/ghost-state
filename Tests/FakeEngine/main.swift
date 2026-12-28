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
//   --lists NAME        /v1/models lists this one model, and only that name is answered
//   --no-health         there is no /health
//   --ignore-term       does not quit when asked to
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

if CommandLine.arguments.contains("--ignore-term") { signal(SIGTERM, SIG_IGN) }
if CommandLine.arguments.contains("--fail-at-start") {
    print("fake-engine: error: " + (arg("--fail-message") ?? "unknown model format, cannot load"))
    exit(2)
}
if let s = arg("--exit-after").flatMap(Double.init) {
    let code = Int32(arg("--exit-code") ?? "1") ?? 1
    DispatchQueue.global().asyncAfter(deadline: .now() + s) { print("fake-engine: crashing with \(code)"); exit(code) }
}

/// stable-diffusion.cpp's picture jobs: four steps over --gen-seconds, then one "picture" per batch_count,
/// which is the request itself so a check can read what arrived.
let pictureJobs = LockedBox<[String: (body: JSONValue, started: Date, cancelled: Bool)]>([:])

/// As whisper.cpp's --request-path: everything is under it, and nothing is anywhere else.
let under = arg("--request-path")

let server = HTTPServer(port: port, bodyLimit: 16 << 20) { req in
    var req = req
    if let under {
        guard req.path.hasPrefix(under + "/") else { return .error(404, "not here") }
        req.path = String(req.path.dropFirst(under.count))
        if req.path == "/audio/transcriptions" {
            // whisper.cpp's own untidy way, with the form and arguments for the check to read.
            let form = String(decoding: req.body, as: UTF8.self)
            if form.contains("\r\n\r\nsrt\r\n") { return HTTPResponse(status: 200, headers: ["Content-Type": "application/x-subrip"], body: .data(Data("1\n00:00 --> 00:01\n heard\n\n".utf8))) }
            if form.contains("\r\n\r\nverbose_json\r\n") {
                try? await Task.sleep(nanoseconds: UInt64(genSeconds * 1e9))
                return .json(["text": " Bonjour.\n Ça va ?\n", "language": "french", "duration": 3, "segments": [["id": 0, "start": 0, "end": 1.5, "text": " Bonjour"], ["id": 1, "start": 1.5, "end": 1.6, "text": " "], ["id": 3, "start": 1.5, "end": 1.8, "text": ", les amis."], ["id": 2, "start": 2.25, "end": 3, "text": " Ça va ?"]]] as JSONValue)
            }
            return .json(["text": " heard\n you\n", "form": .string(form), "args": .string(CommandLine.arguments.joined(separator: " "))] as JSONValue)
        }
    }
    if req.path.hasPrefix("/sdcpp/v1/jobs/") {
        let parts = req.path.split(separator: "/").map(String.init)
        guard let job = pictureJobs.get()[parts[3]] else { return .error(404, "no such job") }
        if parts.last == "cancel" { print("fake-engine: cancelled"); pictureJobs.update { $0[parts[3]]?.cancelled = true } }
        let ran = Date().timeIntervalSince(job.started), step = min(4, Int(ran / genSeconds * 4))
        let done = ran >= genSeconds, prompt = job.body["prompt"]?.stringValue ?? ""
        var out: [String: JSONValue] = ["id": .string(parts[3]), "status": .string(job.cancelled ? "cancelled" : !done ? "generating" : prompt == "fail" ? "failed" : "completed"),
            "progress": ["stage": .string(done ? "encoding" : "sampling"), "completed": .number(Double(step)), "total": 4, "unit": "steps", "elapsed_ms": .number(ran * 1000)]]
        if step > 0, job.body["preview"] != nil { out["preview"] = ["pass": 1, "step": .number(Double(step)), "b64_json": .string("early\(step)")] }
        if done, prompt == "fail" { out["error"] = ["code": "generation_failed", "message": "out of paint"] }
        if done, prompt != "fail" {
            let echo = ((try? JSONEncoder().encode(job.body)) ?? Data()).base64EncodedString()
            let n = Int(job.body["batch_count"]?.numberValue ?? 1)
            out["result"] = ["images": .array((0..<n).map { ["index": .number(Double($0)), "b64_json": .string(echo)] })]
        }
        return .json(JSONValue.object(out))
    }
    switch (req.method, req.path) {
    case ("GET", "/sdcpp/v1/capabilities"): return .json(["model": ["name": "fake"]] as JSONValue)
    case ("POST", "/sdcpp/v1/img_gen"):
        let id = "job_" + UUID().uuidString
        let body = (try? JSONDecoder().decode(JSONValue.self, from: req.body)) ?? .null
        pictureJobs.update { $0[id] = (body, Date(), false) }
        return .json(["id": .string(id), "status": "queued"] as JSONValue, status: 202)
    case ("GET", "/health") where CommandLine.arguments.contains("--no-health"): return .error(404, "not found")
    case ("GET", "/v1/models") where arg("--lists") != nil: return .json(["data": [["id": .string(arg("--lists")!)]]] as JSONValue)
    case ("POST", "/v1/chat/completions") where arg("--lists").map({ (try? JSONDecoder().decode(JSONValue.self, from: req.body))?["model"]?.stringValue != $0 }) == true:
        return .json(["error": ["message": "no such model"]] as JSONValue, status: 400)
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
