import Foundation

/// OpenAI's audio API on the router: `/v1/audio/speech` (read text aloud) and
/// `/v1/audio/transcriptions` and `/v1/audio/translations` (speech to text, and to English text),
/// answered by MLX Audio or whisper.cpp. Requests name a model
/// Ghost State has, or OpenAI's own names ("tts-1", "whisper-1"), which get the first voice or
/// speech model.
enum AudioRoutes {
    static func speak(body: Data, router: ModelRouter, tool: String) async -> HTTPResponse {
        guard case .object(var json)? = try? JSONDecoder().decode(JSONValue.self, from: body) else {
            return router.openAIError(400, "The request body is not a JSON object")
        }
        guard json["input"]?.stringValue?.isEmpty == false else { return router.openAIError(400, "Send the text to read as \"input\"") }
        let target: (model: ModelRecord, run: EngineRun)
        do { target = try await router.target(for: json["model"]?.stringValue ?? "", tool: tool, kinds: [.voice]) }
        catch { return router.openAIError(503, noModel(error, kind: "text-to-speech (voice)")) }
        json["model"] = .string(await router.servedName(target.model, on: target.run))
        // OpenAI's voices ("alloy"…) mean nothing to most local models: leave the model's default.
        if let v = json["voice"]?.stringValue, openAIVoices.contains(v) { json["voice"] = nil }
        let format = json["response_format"]?.stringValue ?? "mp3"
        let data = (try? JSONEncoder().encode(JSONValue.object(json))) ?? body
        return await forward(path: "/audio/speech", body: data, contentType: "application/json", target: target, router: router,
                             tool: tool, fallbackType: "audio/\(format == "mp3" ? "mpeg" : format)")
    }

    static func transcribe(path: String, body: Data, contentType: String, router: ModelRouter, tool: String, translate: Bool = false) async -> HTTPResponse {
        guard let boundary = Multipart.boundary(contentType) else { return router.openAIError(400, "The form has no boundary") }
        var form = Multipart.parse(body, boundary: boundary)
        guard form.contains(where: { $0.name == "file" }) else { return router.openAIError(400, "Send the audio as the \"file\" field") }
        let requested = form.first { $0.name == "model" }.map { String(decoding: $0.data, as: UTF8.self) } ?? ""
        let target: (model: ModelRecord, run: EngineRun)
        // In a task of its own: a client that hangs up stops its transcript, never a model halfway through starting.
        do { target = try await Task { try await router.target(for: requested, tool: tool, kinds: [.speech]) }.value }
        catch { return router.openAIError(503, noModel(error, kind: "speech-to-text")) }
        let whisper = target.run.engineID == "whispercpp"
        if translate {
            guard whisper else { return router.openAIError(400, "Translating speech needs a Whisper model on whisper.cpp. \(target.model.name) runs on MLX Audio, which writes down what is said.") }
            if let why = WhisperCppAdapter.cannotTranslate(target.model.name) { return router.openAIError(400, why) }
            Multipart.set(&form, "translate", "true")
        }
        if whisper, let i = form.firstIndex(where: { $0.name == "file" }), !SpeechAudio.readable(form[i].data) {
            guard let wav = await SpeechAudio.wav(form[i].data) else { return router.openAIError(400, "That recording isn't in a format macOS can read. WAV, MP3, M4A and FLAC work.") }
            form[i].data = wav
        }
        Multipart.set(&form, "model", await router.servedName(target.model, on: target.run))
        // OpenAI answers JSON by default; mlx-audio's own default is a stream of lines.
        if !form.contains(where: { $0.name == "response_format" }) { Multipart.set(&form, "response_format", "json") }
        let format = form.first { $0.name == "response_format" }.map { String(decoding: $0.data, as: UTF8.self) } ?? "json"
        let answer = await forward(path: "/audio/transcriptions", body: Multipart.encode(form, boundary: boundary),
                             contentType: "multipart/form-data; boundary=\(boundary)", target: target, router: router,
                             tool: tool, fallbackType: "application/json")
        return whisper ? tidied(answer, format: format) : answer
    }

    /// whisper.cpp starts each piece of text with a space, ends with a line break and calls plain text HTML.
    static func tidied(_ r: HTTPResponse, format: String) -> HTTPResponse {
        guard r.status == 200, case .data(let data) = r.body else { return r }
        func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n ", with: "\n") }
        if format == "text" { return HTTPResponse(status: 200, headers: ["Content-Type": "text/plain; charset=utf-8"], body: .data(Data(trim(String(decoding: data, as: UTF8.self)).utf8))) }
        if format == "srt" || format == "vtt" { return HTTPResponse(status: 200, headers: r.headers, body: .data(Data((trim(String(decoding: data, as: UTF8.self)) + "\n").utf8))) }
        guard format == "json" || format == "verbose_json", case .object(var json)? = try? JSONDecoder().decode(JSONValue.self, from: data), let text = json["text"]?.stringValue else { return r }
        json["text"] = .string(trim(text))
        return .json(.object(json) as JSONValue)
    }

    static let openAIVoices: Set<String> = ["alloy", "ash", "ballad", "coral", "echo", "fable", "nova", "onyx", "sage", "shimmer", "verse"]

    static func noModel(_ error: Error, kind: String) -> String {
        if case EngineError.unknownModel = error { return "Ghost State has no \(kind) model. Download one in Discover, such as mlx-community/Kokoro-82M-bf16 (voice) or ggerganov/whisper.cpp (speech-to-text)." }
        return error.localizedDescription
    }

    static func forward(path: String, body: Data, contentType: String, target: (model: ModelRecord, run: EngineRun),
                        router: ModelRouter, tool: String, fallbackType: String) async -> HTTPResponse {
        let engines = router.service.engines
        let engineID = target.run.engineID
        await engines.routedRequest(engineID: engineID, started: true)
        defer { Task { await engines.routedRequest(engineID: engineID, started: false) } }
        let meter = router.meter(model: target.model, run: target.run, tool: tool, api: "audio")
        do {
            let r = try await HTTPClient.post(URL(string: target.run.baseURL + path)!, body: body, contentType: contentType, timeout: 1800)
            meter.finish(status: r.status)
            let type = r.contentType.hasPrefix("application/octet-stream") ? fallbackType : r.contentType
            return HTTPResponse(status: r.status, headers: ["Content-Type": type], body: .data(r.body))
        } catch {
            meter.finish(status: Task.isCancelled ? RequestRecord.clientClosed : 0)
            return router.openAIError(502, "The speech engine stopped before answering (\(error.localizedDescription)). Its output in Ghost State's Engines screen says why.")
        }
    }
}

extension ModelRouter {
    /// Transcribing a long recording takes minutes: it stops when nobody waits for it any more.
    public static let hangUpCancels: @Sendable (HTTPRequest) -> Bool = { $0.path.hasPrefix("/v1/audio/") }

    /// The name to send the engine for `model`: a server for many models (MLX Audio) is given each
    /// model by its adapter's own name for it, not just the one it started with.
    func servedName(_ model: ModelRecord, on run: EngineRun) async -> String {
        if run.modelID == model.id { return run.servedModelName }
        return await service.engines.adapter(run.engineID)?.servedModelName(for: model) ?? model.path
    }
}

/// Just enough multipart/form-data to change a form's text fields and pass its file through.
public enum Multipart {
    public struct Part: Equatable, Sendable {
        public var name: String
        public var headers: String      // the part's header lines, as sent
        public var data: Data
        public init(name: String, headers: String, data: Data) { self.name = name; self.headers = headers; self.data = data }
    }

    public static func boundary(_ contentType: String) -> String? {
        guard let r = contentType.range(of: "boundary=") else { return nil }
        var b = String(contentType[r.upperBound...])
        if let semi = b.firstIndex(of: ";") { b = String(b[..<semi]) }
        b = b.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return b.isEmpty ? nil : b
    }

    public static func parse(_ body: Data, boundary: String) -> [Part] {
        let delimiter = Data("--\(boundary)".utf8)
        let headerEnd = Data("\r\n\r\n".utf8)
        var parts: [Part] = []
        var cursor = body.startIndex
        guard let first = body.range(of: delimiter, in: cursor..<body.endIndex) else { return [] }
        cursor = first.upperBound
        while cursor < body.endIndex {
            // "--" after a delimiter ends the form.
            if body[cursor...].starts(with: Data("--".utf8)) { break }
            if body[cursor...].starts(with: Data("\r\n".utf8)) { cursor += 2 }
            guard let hEnd = body.range(of: headerEnd, in: cursor..<body.endIndex),
                  let next = body.range(of: Data("\r\n".utf8) + delimiter, in: hEnd.upperBound..<body.endIndex) else { break }
            let headers = String(decoding: body[cursor..<hEnd.lowerBound], as: UTF8.self)
            let name = headers.range(of: #"name="([^"]*)""#, options: .regularExpression).map {
                String(headers[$0].dropFirst(6).dropLast())
            } ?? ""
            parts.append(Part(name: name, headers: headers, data: Data(body[hEnd.upperBound..<next.lowerBound])))
            cursor = next.upperBound
        }
        return parts
    }

    public static func set(_ parts: inout [Part], _ name: String, _ value: String) {
        if let i = parts.firstIndex(where: { $0.name == name }) { parts[i].data = Data(value.utf8); return }
        parts.append(Part(name: name, headers: "Content-Disposition: form-data; name=\"\(name)\"", data: Data(value.utf8)))
    }

    public static func encode(_ parts: [Part], boundary: String) -> Data {
        var out = Data()
        for p in parts {
            out += Data("--\(boundary)\r\n\(p.headers)\r\n\r\n".utf8)
            out += p.data
            out += Data("\r\n".utf8)
        }
        out += Data("--\(boundary)--\r\n".utf8)
        return out
    }
}
