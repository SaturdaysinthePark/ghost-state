import Foundation

/// One local address for every model: an OpenAI-compatible API (and Anthropic's Messages API, for
/// Claude Code) at http://127.0.0.1:47821. A request names a model; the router starts it on the right
/// engine if it is not already running (stopping another model first, as any start does), then
/// passes the request through, streaming included.
public actor ModelRouter {
    public static let defaultPort = 47821
    let service: GhostService

    public init(service: GhostService) { self.service = service }

    /// Reasoning-effort levels each running model's template accepts, learnt from its first refusal,
    /// keyed by engine and served model name.
    var effortLevels: [String: [String]] = [:]
    func learnEfforts(_ key: String, _ levels: [String]) { effortLevels[key] = levels }

    // MARK: entry

    /// Why a request may not come in, judged by its headers alone; nil when it may.
    public func refusal(_ req: HTTPRequest) async -> HTTPResponse? {
        // Local tools only: the Host must be loopback (blocks DNS rebinding), and browsers are
        // refused (they send Origin), so a web page cannot drive your models.
        // From another device (only when sharing on the network is turned on): the key is required.
        // From this Mac: the Host must be loopback, as before.
        if !req.fromLoopback {
            let cfg = await service.currentConfig()
            guard cfg.routerShareOnNetwork == true, let key = cfg.routerNetworkKey, !key.isEmpty else {
                return openAIError(403, "Ghost State is not shared on the network")
            }
            let sent = req.headers["x-api-key"] ?? (req.headers["authorization"].map { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : $0 } ?? "")
            guard Self.constantTimeEqual(sent, key) else { return openAIError(401, "Send the network key from Ghost State's Connect screen as the API key") }
        } else {
            let host = (req.headers["host"] ?? "").split(separator: ":").first.map(String.init) ?? ""
            // host.docker.internal: apps in Docker Desktop (Open WebUI) reaching this Mac. It only resolves
            // locally, so a web page cannot use it to get around the check.
            guard ["127.0.0.1", "localhost", "host.docker.internal"].contains(host) else { return openAIError(403, "Requests must be addressed to 127.0.0.1") }
        }
        if let origin = req.headers["origin"], !origin.isEmpty, origin != "null" {
            return openAIError(403, "Browser requests are not accepted")
        }
        // Some desktop tools send Origin: null, and so does a web page in a sandboxed frame. For JSON the
        // browser asks first and gets no permission here; it sends a form or plain text without asking.
        if req.headers["origin"] == "null", req.method == "POST", !Self.isJSON(req) {
            return openAIError(403, "Browser requests are not accepted")
        }
        return nil
    }

    /// By the type itself: "text/plain; x=application/json" is plain text, which a web page may send freely.
    static func isJSON(_ req: HTTPRequest) -> Bool {
        let type = (req.headers["content-type"] ?? "").split(separator: ";").first.map(String.init) ?? ""
        return type.trimmingCharacters(in: .whitespaces).lowercased() == "application/json"
    }

    public func handle(_ req: HTTPRequest) async -> HTTPResponse {
        if let refusal = await refusal(req) { return refusal }
        let tool = RequestRecord.tool(userAgent: req.headers["user-agent"], client: req.headers["x-ghoststate-client"])
        let path = req.path.hasPrefix("/v1/") ? String(req.path.dropFirst(3)) : req.path
        let contentType = req.headers["content-type"] ?? ""
        // Transcription uploads a file as a form; everything else is JSON.
        if req.method == "POST", path == "/audio/transcriptions" || path == "/audio/translations" {
            guard contentType.contains("multipart/form-data") else { return openAIError(415, "Send the audio as multipart/form-data") }
            return await AudioRoutes.transcribe(path: path, body: req.body, contentType: contentType, router: self, tool: tool, translate: path == "/audio/translations")
        }
        if req.method == "POST", path == "/images/edits", contentType.contains("multipart/form-data") {
            return await ImageRoutes.edit(form: req.body, contentType: contentType, router: self, tool: tool)
        }
        if req.method == "POST", !Self.isJSON(req) {
            return openAIError(415, "Send JSON with Content-Type: application/json")
        }
        switch (req.method, path) {
        case ("GET", "/health"), ("GET", "/"):
            return .json(["ok": true, "router": true] as JSONValue)
        case ("GET", "/models"):
            return .json(await modelList())
        case ("POST", "/chat/completions"), ("POST", "/completions"), ("POST", "/embeddings"):
            return await forwardOpenAI(path: path, body: req.body, tool: tool)
        case ("POST", "/messages"):
            return await AnthropicBridge.handle(body: req.body, router: self, tool: tool)
        case ("POST", "/responses"):
            return await ResponsesBridge.handle(body: req.body, router: self, tool: tool)
        case ("POST", "/images/generations"), ("POST", "/images/edits"):
            return await ImageRoutes.generate(body: req.body, router: self, tool: tool)
        case ("POST", "/audio/speech"):
            return await AudioRoutes.speak(body: req.body, router: self, tool: tool)
        case ("POST", "/messages/count_tokens"):
            return AnthropicBridge.countTokens(body: req.body)
        default:
            return openAIError(404, "Unknown endpoint \(req.method) \(req.path)")
        }
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    // MARK: models

    /// Runnable language models, plus aliases: what `GET /v1/models` lists.
    func modelList() async -> JSONValue {
        let models = await service.modelList().filter { $0.kind == .text && !$0.engines.isEmpty }
        let cfg = await service.currentConfig()
        var data: [JSONValue] = models.map { m in
            ["id": .string(m.name), "object": "model", "owned_by": "ghoststate", "created": 0]
        }
        for alias in (cfg.routerAliases ?? [:]).keys.sorted() {
            data.append(["id": .string(alias), "object": "model", "owned_by": "ghoststate", "created": 0])
        }
        return ["object": "list", "data": .array(data)]
    }

    /// Finds the model a request names: alias, id, exact name, name ignoring case, or the name an
    /// engine serves it under. Names no model matches (a tool's own default, such as
    /// "claude-sonnet-…") go to the running model, else the default model.
    public func resolve(_ requested: String, tool: String? = nil, kinds: Set<ModelKind> = [.text]) async -> ModelRecord? {
        // The images API is answered by stable-diffusion.cpp and mflux; ComfyUI's models have a page of their own.
        let models = await service.modelList().filter { kinds.contains($0.kind) && !$0.engines.isEmpty && ($0.kind != .image || !ImageModelSet.engines.isDisjoint(with: $0.engines)) }
        let cfg = await service.currentConfig()
        let runs = await service.engines.currentRuns()
        var name = requested
        if let target = cfg.routerAliases?[name] { name = target }
        if let m = models.first(where: { $0.id == name || $0.name == name }) { return m }
        if let m = models.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return m }
        if let r = runs.first(where: { $0.servedModelName == name }), let m = models.first(where: { $0.id == r.modelID }) { return m }
        // A name Ghost State does not have: the tool's own choice first, then the running model, then the default.
        if let tool, let id = cfg.routerToolModels?[tool], let m = models.first(where: { $0.id == id }) { return m }
        // "The running model": the one in memory, not Apple's (which runs alongside).
        // With several, the one used last that can answer this kind of request.
        // A server the person runs comes after those: it may be there for something else.
        for r in runs.filter({ $0.engineID != "apple" && !$0.modelPath.hasPrefix(ModelRecord.servedScheme) }) + runs { if let m = models.first(where: { $0.id == r.modelID }) { return m } }
        if let d = cfg.routerDefaultModelID, let m = models.first(where: { $0.id == d }) { return m }
        // Audio and images: tools ask for "whisper-1" or "gpt-image-1"; any model of that kind will do.
        if !kinds.contains(.text) { return models.first }
        return nil
    }

    /// The running engine for the request's model, starting it when needed.
    /// A request the router could not serve is recorded too, with the tool and why, so Connect's
    /// "Check it works" and Activity can say what went wrong.
    func target(for requested: String, tool: String? = nil, kinds: Set<ModelKind> = [.text]) async throws -> (model: ModelRecord, run: EngineRun) {
        guard let model = await resolve(requested, tool: tool, kinds: kinds) else {
            let e = EngineError.unknownModel(requested.isEmpty ? "(none)" : requested)
            await recordRefused(model: requested, engine: "", tool: tool, status: 404, error: e)
            throw e
        }
        do {
            let run = try await service.ensureRunning(model, tool: tool ?? "A tool")
            return (model, run)
        } catch {
            await recordRefused(model: model.name, engine: "", tool: tool, status: 503, error: error)
            throw error
        }
    }

    /// For a tool: what to do about a name no model has, when nothing is running to answer instead.
    func unknownModelMessage(_ requested: String) async -> String {
        let named = requested.isEmpty ? "The request names no model" : "Ghost State has no model called “\(requested)”"
        let any = await service.modelList().contains { $0.kind == .text && !$0.engines.isEmpty }
        return any ? "\(named), and none is running. Use a name from GET /v1/models, or choose the model for unknown names in Connect."
                   : "\(named), and there is no model on this Mac to answer with. Download one in Ghost State's Discover."
    }

    /// The person's settings for this model, where the request has none of its own.
    func tune(_ request: inout [String: JSONValue], for model: ModelRecord, tool: String) async {
        await service.currentConfig().modelTuning?[model.id]?.fill(&request, tool: tool)
    }

    private func recordRefused(model: String, engine: String, tool: String?, status: Int, error: Error) async {
        let why = error.localizedDescription.split(separator: "\n").first.map(String.init) ?? ""
        await service.recordRequest(RequestRecord(time: Date(), model: model, engine: engine, tool: tool ?? "Unknown", api: "",
                                                  promptTokens: nil, completionTokens: nil, seconds: 0, timeToFirstToken: nil,
                                                  status: status, error: why))
    }

    // MARK: OpenAI pass-through

    /// A meter that stores the request in the history when it ends.
    nonisolated func meter(model: ModelRecord, run: EngineRun, tool: String, api: String) -> RequestMeter {
        let service = self.service
        return RequestMeter(model: model.name, engine: EngineCopy.base(run.engineID), tool: tool, api: api, contextTokens: run.options.contextTokens) { record in
            Task { await service.recordRequest(record) }
        }
    }

    func forwardOpenAI(path: String, body: Data, tool: String = "Unknown") async -> HTTPResponse {
        guard case .object(var json)? = try? JSONDecoder().decode(JSONValue.self, from: body) else {
            return openAIError(400, "The request body is not a JSON object")
        }
        let requested = json["model"]?.stringValue ?? ""
        let target: (model: ModelRecord, run: EngineRun)
        let embeddings = path == "/embeddings"
        do { target = try await self.target(for: requested, tool: tool, kinds: embeddings ? [.embedding] : [.text]) }
        catch EngineError.unknownModel {
            return openAIError(404, embeddings ? "Ghost State has no embedding model. Download a GGUF one in Discover, such as Qwen/Qwen3-Embedding-0.6B-GGUF."
                                               : await unknownModelMessage(requested))
        } catch { return openAIError(503, error.localizedDescription) }
        json["model"] = .string(target.run.servedModelName)
        if !embeddings { await tune(&json, for: target.model, tool: tool) }
        let url = URL(string: target.run.baseURL + path)!
        let stream = json["stream"]?.boolValue == true
        let meter = embeddings ? nil : meter(model: target.model, run: target.run, tool: tool, api: "openai")
        // A reasoning effort the model's template refuses: the nearest it accepts, learnt once and reused.
        let key = target.run.engineID + "|" + target.run.servedModelName
        var body = JSONValue.object(json)
        if let levels = effortLevels[key], let moved = ReasoningEffort.adjusted(body, accepted: levels) { body = moved }
        let sent = body
        let retry: @Sendable (String) async -> JSONValue? = { [weak self] error in
            guard let levels = ReasoningEffort.supported(inError: error), let moved = ReasoningEffort.adjusted(sent, accepted: levels) else { return nil }
            await self?.learnEfforts(key, levels)
            return moved
        }
        return await send(url: url, body: body, stream: stream, engineID: target.run.engineID, meter: meter, credit: ModelCredit.of(target.model.name), retry: retry)
    }

    /// Sends a request to an engine and returns its answer, streamed through when asked.
    /// `retry`, given the engine's refusal, may return a corrected body to send once more.
    func send(url: URL, body: JSONValue, stream: Bool, engineID: String, meter: RequestMeter? = nil, credit: String? = nil,
              retry: (@Sendable (String) async -> JSONValue?)? = nil) async -> HTTPResponse {
        let engines = service.engines
        let credited = credit.map { [ModelCredit.header: $0] } ?? [:]
        await engines.routedRequest(engineID: engineID, started: true)
        if !stream {
            defer { Task { await engines.routedRequest(engineID: engineID, started: false) } }
            do {
                var r = try await HTTPClient.request(url, method: "POST", json: body, timeout: 3600)
                if r.status == 400, let retry, let again = await retry(ReasoningEffort.message(inBody: String(decoding: r.body, as: UTF8.self))) {
                    r = try await HTTPClient.request(url, method: "POST", json: again, timeout: 3600)
                }
                if let meter { if let j = r.json { meter.observe(j) }; meter.finish(status: r.status) }
                return HTTPResponse(status: r.status, headers: ["Content-Type": "application/json"].merging(credited) { $1 }, body: .data(r.body))
            } catch {
                meter?.finish(status: 0)
                return openAIError(502, "The engine did not answer: \(error.localizedDescription)")
            }
        }
        let chunks = Self.rawStream(url: url, body: body, meter: meter, retry: retry) {
            Task { await engines.routedRequest(engineID: engineID, started: false) }
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream", "X-Accel-Buffering": "no"].merging(credited) { $1 },
                            body: .stream(chunks))
    }

    /// The engine's streamed answer, passed through line by line as it arrives.
    /// A refusal (any status but 200) is read whole: `retry` may turn it into a corrected request,
    /// sent once; otherwise the tool gets the engine's own reason, not a bare status.
    static func rawStream(url: URL, body: JSONValue, meter: RequestMeter? = nil, retry: (@Sendable (String) async -> JSONValue?)? = nil,
                          onEnd: @escaping @Sendable () -> Void) -> AsyncStream<Data> {
        AsyncStream { continuation in
            let task = Task {
                var status = 200
                defer { meter?.finish(status: status); onEnd(); continuation.finish() }
                do {
                    var sending: JSONValue? = body
                    var mayRetry = retry != nil
                    while let current = sending {
                        sending = nil
                        var refusal = ""
                        for try await line in HTTPClient.streamLines(url, json: current, timeout: 3600) {
                            if line.hasPrefix("status: ") { status = Int(line.dropFirst(8)) ?? 0; continue }
                            if status != 200 { refusal += line + "\n"; continue }
                            meter?.observe(line: line)
                            continuation.yield(Data((line + "\n" + (line.hasPrefix("data:") ? "\n" : "")).utf8))
                        }
                        guard status != 200 else { break }
                        let reason = ReasoningEffort.message(inBody: refusal)
                        if mayRetry, let retry, let again = await retry(reason) { mayRetry = false; status = 200; sending = again; continue }
                        let text = reason.isEmpty ? "The engine returned HTTP \(status)" : "The engine returned HTTP \(status): \(reason)"
                        let event: JSONValue = ["error": ["message": .string(text), "code": .number(Double(status))]]
                        continuation.yield(Data(("data: " + String(decoding: (try? JSONEncoder().encode(event)) ?? Data(), as: UTF8.self) + "\n\n").utf8))
                    }
                    // The tool hung up: the stream just ends, so a cancelled task is the only sign.
                    if Task.isCancelled, status == 200 { status = RequestRecord.clientClosed }
                } catch {
                    if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                        status = RequestRecord.clientClosed
                        return
                    }
                    status = 0
                    let message = error.localizedDescription.replacingOccurrences(of: "\"", with: "'")
                    continuation.yield(Data("data: {\"error\":{\"message\":\"\(message)\"}}\n\n".utf8))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    nonisolated func openAIError(_ status: Int, _ message: String) -> HTTPResponse {
        .json(["error": ["message": .string(message), "type": "ghoststate_error"]] as JSONValue, status: status)
    }
}
