import Foundation

/// What to draw, as asked by a tool: OpenAI's fields, and a few more that local models have.
public struct ImageRequest: Sendable, Equatable {
    public var prompt = ""
    /// What to keep out of the picture. Only models with guidance above 1 use it.
    public var negativePrompt: String?
    public var count = 1
    /// Nil: the model's own size, or the given picture's.
    public var width: Int?, height: Int?
    /// The same seed, prompt and settings give the same picture. Nil: a new one each time.
    public var seed: Int?
    public var steps: Int?
    public var guidance: Double?
    /// Pictures to change or draw from, as base64.
    public var pictures: [String] = []
    /// Where to change the first picture (white: change), as base64.
    public var mask: String?
    public var format = "png"
    public var stream = false
    /// Send early views while it draws, and each step.
    public var partialImages = false, progress = false
    /// The picture as a data: address instead of bare base64, for tools that ask for a URL.
    public var asURL = false
    public init() {}

    public struct Refusal: Error, LocalizedError, Equatable { public var message: String; public var errorDescription: String? { message } }
    public static let most = 8

    static func parse(_ json: JSONValue) throws -> ImageRequest {
        var r = ImageRequest()
        r.prompt = json["prompt"]?.stringValue ?? ""
        r.negativePrompt = json["negative_prompt"]?.stringValue
        r.count = whole(json["n"]) ?? 1
        if let size = json["size"]?.stringValue { try r.setSize(size) }
        r.seed = whole(json["seed"]); r.steps = whole(json["steps"])
        r.guidance = json["guidance"]?.numberValue
        r.format = json["output_format"]?.stringValue ?? "png"
        r.stream = json["stream"]?.boolValue == true
        r.partialImages = (whole(json["partial_images"]) ?? 0) > 0
        r.progress = json["progress"]?.boolValue == true
        r.asURL = json["response_format"]?.stringValue == "url"
        // One picture or several, each base64, a data: address, or {"image_url": "data:…"} as OpenAI writes it.
        for key in ["image", "images"] {
            let list: [JSONValue]
            switch json[key] { case .array(let a)?: list = a; case .none, .null?: list = []; case let one?: list = [one] }
            for item in list { r.pictures.append(try picture(item.stringValue ?? item["image_url"]?.stringValue)) }
        }
        if let m = json["mask"], m != .null { r.mask = try picture(m.stringValue ?? m["image_url"]?.stringValue) }
        return try r.checked()
    }

    static func parse(_ form: [Multipart.Part]) throws -> ImageRequest {
        var fields: [String: JSONValue] = [:]
        var pictures: [String] = [], mask: String?
        for p in form {
            switch p.name {
            case "image", "image[]": pictures.append(p.data.base64EncodedString())
            case "mask": mask = p.data.base64EncodedString()
            default:
                let text = String(decoding: p.data, as: UTF8.self)
                switch p.name {
                case "stream", "progress": fields[p.name] = .bool(text == "true")
                case "n", "seed", "steps", "guidance", "partial_images":
                    guard let n = Double(text) else { throw Refusal(message: "\(p.name) must be a number") }
                    fields[p.name] = .number(n)
                default: fields[p.name] = .string(text)
                }
            }
        }
        fields["image"] = .array(pictures.map { .string($0) })
        if let mask { fields["mask"] = .string(mask) }
        return try parse(.object(fields))
    }

    private static func whole(_ v: JSONValue?) -> Int? { v?.numberValue.flatMap { Int(exactly: $0.rounded()) } }

    private mutating func setSize(_ size: String) throws {
        if size == "auto" { return }
        let n = size.lowercased().split(separator: "x").map { Int($0) }
        guard n.count == 2, let w = n[0], let h = n[1], w > 0, h > 0 else { throw Refusal(message: "size must look like \"1024x1024\"") }
        width = w; height = h
    }

    /// The base64 of a picture sent as base64 or a data: address. Never a web address: Ghost State fetches nothing for a request.
    private static func picture(_ text: String?) throws -> String {
        guard var s = text, !s.isEmpty else { throw Refusal(message: "A picture must be base64 or a data: address") }
        if s.hasPrefix("data:"), let comma = s.firstIndex(of: ",") { s = String(s[s.index(after: comma)...]) }
        guard !s.hasPrefix("http"), Data(base64Encoded: s, options: .ignoreUnknownCharacters)?.isEmpty == false else {
            throw Refusal(message: "A picture must be base64 or a data: address, not a link")
        }
        return s
    }

    private func checked() throws -> ImageRequest {
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Refusal(message: "Say what to draw as \"prompt\"") }
        if !(1...Self.most).contains(count) { throw Refusal(message: "n must be 1 to \(Self.most)") }
        if let s = steps, !(1...150).contains(s) { throw Refusal(message: "steps must be 1 to 150") }
        if let s = seed, !(0...Int(Int32.max)).contains(s) { throw Refusal(message: "seed must be 0 to \(Int32.max)") }
        if !["png", "jpeg", "webp"].contains(format) { throw Refusal(message: "output_format must be png, jpeg or webp") }
        return self
    }

    /// Longest side of a picture to change: larger ones are made smaller first, which keeps memory and time in bounds.
    static let longestSide = 1536

    /// The pictures as the engine wants them: upright, not too large, kept lossless so a picture changed
    /// several times doesn't wear out. The result is as large as the first one unless a size is asked for.
    func prepared() throws -> ImageRequest {
        guard !pictures.isEmpty else { return self }
        var r = self, first: (Int, Int)?
        r.pictures = try pictures.map { text in
            guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters), let image = ChatImage.upright(data, longestSide: Self.longestSide),
                  let png = ChatImage.encoded(image, .png) else { throw Refusal(message: "That file isn't a picture macOS can read") }
            if first == nil { first = (image.width, image.height) }
            return png.base64EncodedString()
        }
        if let (w, h) = first {
            if r.width == nil { r.width = w; r.height = h }
            if let mask {
                guard let data = Data(base64Encoded: mask, options: .ignoreUnknownCharacters), let png = ChatImage.mask(data, width: w, height: h) else {
                    throw Refusal(message: "The mask isn't a picture macOS can read")
                }
                r.mask = png.base64EncodedString()
            }
        }
        return r
    }

    /// The same request for stable-diffusion.cpp's own API, with the model's recommended settings where none are given.
    func native(for set: ImageModelSet, seed: Int) -> JSONValue {
        var body: [String: JSONValue] = [
            "prompt": .string(prompt), "seed": .number(Double(seed)), "batch_count": .number(Double(count)), "output_format": .string(format),
            // Kept out of the file: a picture someone shares should not carry its prompt unasked.
            "embed_image_metadata": false,
            "sample_params": ["sample_steps": .number(Double(steps ?? set.steps)), "sample_method": "euler",
                              "guidance": ["txt_cfg": .number(guidance ?? set.guidance)]],
        ]
        if let negativePrompt { body["negative_prompt"] = .string(negativePrompt) }
        if let w = width, let h = height {
            let fit = set.size(w, h)
            body["width"] = .number(Double(fit.width)); body["height"] = .number(Double(fit.height))
        } else {
            body["width"] = 1024; body["height"] = 1024
        }
        // With a mask, only that part is drawn again, from the prompt. Given the picture to look at as well,
        // FLUX.2 klein draws what was there before.
        var shown = pictures
        if let mask, !shown.isEmpty {
            body["mask_image"] = .string(mask); body["init_image"] = .string(shown.removeFirst()); body["strength"] = 1
        }
        if !shown.isEmpty { body["ref_images"] = .array(shown.map { .string($0) }) }
        if partialImages { body["preview"] = "proj" }
        return .object(body)
    }
}

/// One picture job on stable-diffusion.cpp (or mflux, whose server speaks the same way): sent, watched to its end, and cancelled if whoever asked goes away.
struct ImageJob: Sendable {
    enum Update: Sendable, Equatable {
        case stage(String, step: Int?, steps: Int?, elapsed: Double)
        case preview(String, pass: Int, step: Int)
    }
    struct Failure: Error, LocalizedError { var status: Int; var message: String; var errorDescription: String? { message } }

    var base: String
    var interval: Double = 0.25

    /// The finished pictures as base64, in order.
    func run(_ body: JSONValue, update: @Sendable (Update) -> Void = { _ in }) async throws -> [String] {
        let sent = try await HTTPClient.request(URL(string: base + "/sdcpp/v1/img_gen")!, method: "POST", json: body, timeout: 60)
        guard sent.status == 202 || sent.status == 200, let id = sent.json?["id"]?.stringValue, let job = URL(string: base + "/sdcpp/v1/jobs/" + id) else {
            throw Failure(status: sent.status == 429 ? 429 : sent.status == 400 ? 400 : 502, message: Self.message(sent.json) ?? "The engine refused the request (HTTP \(sent.status))")
        }
        do {
            var shown = "", lost = 0
            while true {
                try await Task.sleep(nanoseconds: UInt64(interval * 1e9))
                // Drawing keeps the Mac busy: one slow answer is not the end of the job.
                guard let r = try? await HTTPClient.request(job, timeout: 30), r.status == 200, let j = r.json else {
                    try Task.checkCancellation()
                    lost += 1
                    if lost >= 5 { throw Failure(status: 502, message: "The engine stopped before the picture was done. Its output on the Engines screen says why.") }
                    continue
                }
                lost = 0
                if let p = j["progress"] {
                    let sampling = p["unit"]?.stringValue == "steps"
                    update(.stage(p["stage"]?.stringValue ?? "", step: sampling ? p["completed"]?.numberValue.map { Int($0) } : nil,
                                  steps: sampling ? p["total"]?.numberValue.map { Int($0) } : nil, elapsed: (p["elapsed_ms"]?.numberValue ?? 0) / 1000))
                }
                if let v = j["preview"], let image = v["b64_json"]?.stringValue {
                    let pass = Int(v["pass"]?.numberValue ?? 1), step = Int(v["step"]?.numberValue ?? 0)
                    if shown != "\(pass)/\(step)" { shown = "\(pass)/\(step)"; update(.preview(image, pass: pass, step: step)) }
                }
                switch j["status"]?.stringValue {
                case "completed":
                    guard case .array(let images)? = j["result"]?["images"], !images.isEmpty else { throw Failure(status: 502, message: "The engine returned no picture") }
                    return images.compactMap { $0["b64_json"]?.stringValue }
                case "failed": throw Failure(status: 500, message: Self.message(j) ?? "The picture could not be made")
                case "cancelled": throw CancellationError()
                default: break
                }
            }
        } catch {
            // Whoever asked has gone, or it cannot be followed: don't leave it drawing.
            if Task.isCancelled || error is CancellationError {
                let stop = URL(string: job.absoluteString + "/cancel")!
                await Task.detached { _ = try? await HTTPClient.request(stop, method: "POST", timeout: 5) }.value
                throw CancellationError()
            }
            throw error
        }
    }

    static func message(_ json: JSONValue?) -> String? {
        json?["error"]?["message"]?.stringValue ?? json?["error"]?.stringValue ?? json?["message"]?.stringValue
    }
}

/// OpenAI's images API on the router: `/v1/images/generations` and `/v1/images/edits`, answered by the
/// image model on this Mac. A tool's own model name ("gpt-image-1") gets the first image model.
enum ImageRoutes {
    static func generate(body: Data, router: ModelRouter, tool: String) async -> HTTPResponse {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: body), case .object = json else {
            return router.openAIError(400, "The request body is not a JSON object")
        }
        do { return await answer(try ImageRequest.parse(json).prepared(), model: json["model"]?.stringValue ?? "", router: router, tool: tool) }
        catch { return router.openAIError(400, error.localizedDescription) }
    }

    static func edit(form body: Data, contentType: String, router: ModelRouter, tool: String) async -> HTTPResponse {
        guard let boundary = Multipart.boundary(contentType) else { return router.openAIError(400, "The form has no boundary") }
        let form = Multipart.parse(body, boundary: boundary)
        let model = form.first { $0.name == "model" }.map { String(decoding: $0.data, as: UTF8.self) } ?? ""
        do {
            let request = try ImageRequest.parse(form).prepared()
            guard !request.pictures.isEmpty else { return router.openAIError(400, "Send the picture to change as the \"image\" field") }
            return await answer(request, model: model, router: router, tool: tool)
        } catch { return router.openAIError(400, error.localizedDescription) }
    }

    static func answer(_ request: ImageRequest, model: String, router: ModelRouter, tool: String) async -> HTTPResponse {
        // A model named outright that only ComfyUI runs: say so, rather than draw with another or start ComfyUI.
        if let named = await router.service.modelList().first(where: { $0.kind == .image && ($0.id == model || $0.name.caseInsensitiveCompare(model) == .orderedSame) }),
           ImageModelSet.engines.isDisjoint(with: named.engines) {
            let engine = Files.isDirectory(atPath: named.path) ? MFluxAdapter().compatibility(with: named) : SDCppAdapter().compatibility(with: named)
            if case .incompatible(let why) = engine { return router.openAIError(409, "\(named.name) can't be used here. \(why)") }
            return router.openAIError(409, "\(named.name) needs \(Files.isDirectory(atPath: named.path) ? "mflux" : "stable-diffusion.cpp"): install it on the Engines screen.")
        }
        let target: (model: ModelRecord, run: EngineRun)
        do { target = try await router.target(for: model, tool: tool, kinds: [.image]) }
        catch EngineError.unknownModel {
            return router.openAIError(404, "Ghost State has no image model it can run. Download one, such as \(ImageModelSet.all[0].name), and stable-diffusion.cpp on the Engines screen.")
        } catch { return router.openAIError(503, error.localizedDescription) }
        guard let set = ImageModelSet.of(target.model), target.run.engineID == set.engine else {
            return router.openAIError(409, "\(target.model.name) is running on another engine. Stop it, and the next request starts it on the right one.")
        }
        guard request.pictures.isEmpty || set.edits else {
            return router.openAIError(400, "\(set.name) draws from words only. FLUX.2 klein 4B also changes pictures.")
        }
        guard request.mask == nil || set.engine == "sdcpp" else {
            return router.openAIError(400, "\(set.name) changes whole pictures, not a marked part of one. Say what to change in the prompt instead.")
        }
        let seed = request.seed ?? Int.random(in: 0...Int(Int32.max) - ImageRequest.most)
        let body = request.native(for: set, seed: seed)
        let job = ImageJob(base: "http://127.0.0.1:\(target.run.port)")
        let engines = router.service.engines, engineID = target.run.engineID
        let meter = router.meter(model: target.model, run: target.run, tool: tool, api: "images")
        await engines.routedRequest(engineID: engineID, started: true)
        let ended: @Sendable (Int) -> Void = { status in
            meter.finish(status: status)
            Task { await engines.routedRequest(engineID: engineID, started: false) }
        }
        // The picture, and the seed that makes it again.
        @Sendable func entry(_ image: String, _ i: Int) -> [String: JSONValue] {
            var e: [String: JSONValue] = ["seed": .number(Double(seed + i))]
            if request.asURL { e["url"] = .string("data:image/\(request.format);base64,\(image)") } else { e["b64_json"] = .string(image) }
            return e
        }
        if !request.stream {
            do {
                let images = try await job.run(body)
                ended(200)
                return .json(["created": .number(Date().timeIntervalSince1970.rounded()), "output_format": .string(request.format),
                              "data": .array(images.enumerated().map { .object(entry($1, $0)) })] as JSONValue)
            } catch {
                let failure = error as? ImageJob.Failure
                ended(error is CancellationError ? RequestRecord.clientClosed : failure?.status ?? 502)
                return router.openAIError(failure?.status ?? 502, error.localizedDescription)
            }
        }
        let events = AsyncStream<Data> { continuation in
            @Sendable func send(_ type: String, _ fields: [String: JSONValue]) {
                let data = (try? JSONEncoder().encode(JSONValue.object(fields.merging(["type": .string(type)]) { a, _ in a }))) ?? Data()
                continuation.yield(Data("event: \(type)\ndata: ".utf8) + data + Data("\n\n".utf8))
            }
            let task = Task {
                do {
                    let images = try await job.run(body) { update in
                        switch update {
                        case .preview(let image, let pass, let step):
                            if request.partialImages {
                                send("image_generation.partial_image", ["b64_json": .string(image), "partial_image_index": .number(Double(step)), "image_index": .number(Double(pass - 1))])
                            }
                        case .stage(let stage, let step, let steps, let elapsed):
                            guard request.progress else { return }
                            var f: [String: JSONValue] = ["stage": .string(stage), "elapsed": .number(elapsed)]
                            if let step, let steps { f["step"] = .number(Double(step)); f["steps"] = .number(Double(steps)) }
                            send("image_generation.progress", f)
                        }
                    }
                    for (i, image) in images.enumerated() {
                        send("image_generation.completed", entry(image, i).merging(["image_index": .number(Double(i)), "output_format": .string(request.format)]) { a, _ in a })
                    }
                    ended(200)
                } catch {
                    let gone = error is CancellationError || Task.isCancelled
                    ended(gone ? RequestRecord.clientClosed : (error as? ImageJob.Failure)?.status ?? 502)
                    if !gone { send("error", ["error": ["message": .string(error.localizedDescription), "type": "ghoststate_error"]]) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream", "X-Accel-Buffering": "no"], body: .stream(events))
    }
}
