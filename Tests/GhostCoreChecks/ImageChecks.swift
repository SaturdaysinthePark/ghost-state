import CoreGraphics
import Foundation
import GhostCore
import ImageIO
import UniformTypeIdentifiers

/// The real adapter's rules on a fake server.
struct FakeImageAdapter: EngineAdapter {
    let id = "sdcpp"
    let displayName = "Fake Images"
    let defaultPort: Int
    var genSeconds = 0.4
    let startupTimeout: Double = 15
    let healthPath = "/sdcpp/v1/capabilities"
    var api: EngineAPI { .images }
    func detect() -> EngineInstall { EngineInstall(installed: true, executablePath: FakeAdapter.binary) }
    func compatibility(with model: ModelRecord) -> Compatibility { SDCppAdapter().compatibility(with: model) }
    func servedModelName(for model: ModelRecord) -> String { model.name }
    func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        LaunchSpec(executable: FakeAdapter.binary, arguments: ["--port", String(port), "--gen-seconds", String(genSeconds)])
    }
}

private let kleinFiles = ["leejet/FLUX.2-klein-4B-GGUF/flux-2-klein-4b-Q4_0.gguf", "unsloth/Qwen3-4B-GGUF/Qwen3-4B-Q4_K_M.gguf",
                          "black-forest-labs/FLUX.2-small-decoder/full_encoder_small_decoder.safetensors"]

/// A helper with an image model, a router in front of it, and the router's address.
private func withImages(genSeconds: Double = 0.4, files: [String] = kleinFiles, extra: [any EngineAdapter] = [], _ body: (ServiceHarness, String) async throws -> Void) async throws {
    let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort()),
                                                     FakeImageAdapter(defaultPort: freePort(), genSeconds: genSeconds)] + extra)
    for f in files { writeFile(h.modelsDir + "/" + f, bytes: 100) }
    _ = await h.service.modelList(refresh: true)
    let router = ModelRouter(service: h.service)
    let server = HTTPServer(port: 0, bodyLimit: 64 << 20) { await router.handle($0) }
    let port = Int(try server.start())
    defer { server.stop(); h.server.stop() }
    try await body(h, "http://127.0.0.1:\(port)/v1")
    for e in await h.service.engines.currentRuns() { _ = try? await h.service.engines.stop(engineID: e.engineID) }
}

private func post(_ url: String, _ body: JSONValue) async throws -> (status: Int, json: JSONValue?) {
    let r = try await HTTPClient.request(URL(string: url)!, method: "POST", json: body, timeout: 30)
    return (r.status, try? JSONDecoder().decode(JSONValue.self, from: r.body))
}

/// A PNG of one colour, see-through on its left half when asked, and the shades of a gray one.
private func png(_ w: Int, _ h: Int, clearLeft: Bool = false) -> Data {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: clearLeft ? w / 2 : 0, y: 0, width: w, height: h))
    let out = NSMutableData(), d = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d)
    return out as Data
}
private func shades(_ data: Data) -> (width: Int, left: UInt8, right: UInt8)? {
    guard let s = CGImageSourceCreateWithData(data as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
    var p = [UInt8](repeating: 9, count: i.width * i.height)
    p.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?
        .draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height)) }
    return (i.width, p[0], p[i.width - 1])
}

/// The fake server's "picture" is the request it was sent.
private func echoed(_ entry: JSONValue?) -> JSONValue? {
    entry?["b64_json"]?.stringValue.flatMap { Data(base64Encoded: $0) }.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
}

/// A stand-in for the mflux package: a "model" that takes four steps and draws its own arguments.
private let fakeMFlux = [
    "mlx/__init__.py": "", "mlx/core.py": "def eval(*a): pass\ndef clear_cache(): pass\ndef set_cache_limit(n): pass\n", "mlx/utils.py": "def tree_flatten(x): return []\n",
    "mflux/__init__.py": "", "mflux/models/__init__.py": "", "mflux/models/common/__init__.py": "",
    "mflux/models/common/config.py": "class ModelConfig:\n    ideogram4_6_dev = staticmethod(lambda: 'dev')\n",
    "mflux/models/ideogram4_6/__init__.py": #"""
    import time, json
    class Picture:
        def __init__(self, text): self.text = text
        def save(self, out, kind): out.write(self.text.encode())
    class Result:
        def __init__(self, text): self.image = Picture(text)
    class Callbacks:
        def __init__(self): self.all = []
        def register(self, c): self.all.append(c)
    class Config: num_inference_steps = 4
    class Base:
        def __init__(self, model_path, model_config): self.callbacks = Callbacks(); self.prompt_cache = {}
        def generate_image(self, **k):
            if k["prompt"] == "fail": raise ValueError("out of paint")
            for t in range(4):
                time.sleep(0.15)
                for c in self.callbacks.all: c.call_in_loop(t, k["seed"], k["prompt"], None, Config, None)
            return Result(json.dumps(dict(k, cls=type(self).__name__)))
    class Ideogram46(Base): pass
    class Ideogram46Edit(Base): pass
    """#,
]

/// A folder laid out as mflux saves a model.
private func mfluxModel(_ folder: String) {
    for f in ["transformer/0.safetensors", "transformer/config.json", "vae/0.safetensors", "vae/config.json", "text_encoder/0.safetensors", "text_encoder/config.json"] { writeFile(folder + "/" + f, bytes: 10) }
}

/// mflux as the helper runs it, on the stand-in package (so without the -I that shuts a changed Python path out).
struct FakeMFluxAdapter: EngineAdapter {
    let id = "mflux"
    let displayName = "mflux"
    let defaultPort: Int
    let packages: String
    let real: MFluxAdapter
    let startupTimeout: Double = 20
    let healthPath = "/sdcpp/v1/capabilities"
    var api: EngineAPI { .images }
    var requestKey: String? { real.requestKey }
    func detect() -> EngineInstall { real.detect() }
    func compatibility(with model: ModelRecord) -> Compatibility { real.compatibility(with: model) }
    func servedModelName(for model: ModelRecord) -> String { model.name }
    func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        var spec = try real.launchSpec(for: model, port: port, options: options)
        spec.arguments.removeAll { $0 == "-I" }
        spec.environment["PYTHONPATH"] = packages
        return spec
    }
}

func makeImageChecks() -> [Check] { [
    ("images: a model's file names its set, and near relatives that need other settings do not", {
        expectEqual(ImageModelSet.of(file: "/x/flux-2-klein-4b-Q4_0.gguf")?.id, "flux2-klein-4b")
        expectEqual(ImageModelSet.of(file: "/x/z_image_turbo-Q4_K.gguf")?.id, "z-image-turbo")
        for other in ["flux-2-klein-base-4b-Q4_0.gguf", "flux-2-klein-9b-Q4_0.gguf", "z_image-Q4_K.gguf", "Qwen3-4B-Q4_K_M.gguf"] {
            expect(ImageModelSet.of(file: other) == nil, other)
        }
        // Every file Ghost State downloads is one its own rules accept.
        for set in ImageModelSet.all {
            for m in set.models { expectEqual((m.path.isEmpty ? ImageModelSet.of(folder: m.repo) : ImageModelSet.of(file: m.path))?.id, set.id) }
            for p in set.parts { expect(p.file.bytes > 0 && set.missing(for: fakeModel()).contains(p), p.file.name) }
        }
        let klein = ImageModelSet.all[0]
        expect(klein.size(1000, 1000) == (1008, 1008) && klein.size(9, 99_999) == (256, 2048), "\(klein.size(1000, 1000)) \(klein.size(9, 99_999))")
    }),
    ("images: the engine asks for the parts it lacks, then starts with all three files", {
        let dir = tempDir()
        writeFile(dir + "/" + kleinFiles[0], bytes: 100)
        func model() -> ModelRecord? {
            Registry.scan(ScanRoots(localDirectories: [], ghostStateModels: dir)).first { $0.name.contains("klein") }
        }
        let engine = SDCppAdapter(home: tempDir())
        expectEqual(model()?.kind, .image)
        guard let bare = model(), case .incompatible(let why) = engine.compatibility(with: bare) else { return expect(false, "started without its parts") }
        expect(why.contains("text encoder") && why.contains("full_encoder_small_decoder.safetensors"), why)
        for f in kleinFiles.dropFirst() { writeFile(dir + "/" + f, bytes: 50) }
        guard let whole = model() else { return expect(false, "model lost") }
        expect(engine.compatibility(with: whole).isCompatible, "refused with every part here")
        expect(!ComfyUIAdapter().compatibility(with: whole).isCompatible, "offered to ComfyUI, which does not look in this folder")
        let args = try engine.launchSpec(for: whole, port: 8101, options: LaunchOptions()).arguments
        for (flag, file) in zip(["--diffusion-model", "--llm", "--vae"], kleinFiles) {
            expect(args.firstIndex(of: flag).map { args[$0 + 1].hasSuffix(file) } == true, "\(flag) in \(args)")
        }
        expectEqual(whole.companions.imagePartBytes, 100)
        // The text encoder is an ordinary language model too, and stays one.
        expectEqual(Registry.scan(ScanRoots(localDirectories: [], ghostStateModels: dir)).first { $0.name.contains("Qwen3") }?.kind, .text)
    }),
    ("images: OpenAI's generations API draws, with the model's own settings unless told otherwise", {
        try await withImages { h, base in
            let r = try await post(base + "/images/generations", ["model": "gpt-image-1", "prompt": "a fox", "n": 2, "size": "1000x600", "seed": 7])
            expectEqual(r.status, 200)
            guard case .array(let data)? = r.json?["data"], data.count == 2 else { return expect(false, "\(r)") }
            expectEqual(data[1]["seed"]?.numberValue, 8)
            let sent = echoed(data[0])
            expectEqual(sent?["width"]?.numberValue, 1008); expectEqual(sent?["height"]?.numberValue, 608)
            expectEqual(sent?["sample_params"]?["sample_steps"]?.numberValue, 4)
            expectEqual(sent?["embed_image_metadata"], .bool(false))
            let own = try await post(base + "/images/generations", ["prompt": "a fox", "steps": 9, "response_format": "url"])
            guard case .array(let one)? = own.json?["data"] else { return expect(false, "\(own)") }
            expect(one.first?["url"]?.stringValue?.hasPrefix("data:image/png;base64,") == true, "no data: address")
            let failed = try await post(base + "/images/generations", ["prompt": "fail"])
            expectEqual(failed.status, 500)
            expectEqual(failed.json?["error"]?["message"]?.stringValue, "out of paint")
            for (bad, body) in [("prompt", ["n": 1]), ("size", ["prompt": "x", "size": "big"]), ("n must", ["prompt": "x", "n": 99]), ("link", ["prompt": "x", "image": "https://example.com/a.png"])] as [(String, JSONValue)] {
                let r = try await post(base + "/images/generations", body)
                expect(r.status == 400 && r.json?["error"]?["message"]?.stringValue?.contains(bad) == true, "\(bad): \(r)")
            }
            try await Task.sleep(nanoseconds: 200_000_000)
            let seen = try await h.client.requests(hours: 1)
            expect(seen.contains { $0.api == "images" && $0.status == 200 }, "not in Activity")
        }
    }),
    ("images: a streamed picture sends its steps, early views, then the picture", {
        try await withImages(genSeconds: 1.2) { _, base in
            var types: [String] = [], last: JSONValue?
            for try await line in HTTPClient.streamLines(URL(string: base + "/images/generations")!, json: ["prompt": "a fox", "stream": true, "partial_images": 2, "progress": true, "seed": 3], timeout: 30) where line.hasPrefix("data: ") {
                last = try? JSONDecoder().decode(JSONValue.self, from: Data(line.dropFirst(6).utf8))
                types.append(last?["type"]?.stringValue ?? "?")
            }
            expect(types.contains("image_generation.progress") && types.contains("image_generation.partial_image"), "\(types)")
            expectEqual(types.last, "image_generation.completed")
            expectEqual(types.filter { $0 == "image_generation.completed" }.count, 1)
            expectEqual(last?["seed"]?.numberValue, 3)
        }
    }),
    ("images: the Images screen's own client follows a drawing to the picture, and passes on why one failed", {
        try await withImages(genSeconds: 1) { _, base in
            let port = URL(string: base)!.port!
            var steps = 0, early = 0, seeds: [Int] = []
            for try await e in RouterImages.stream(RouterImages.body(model: "flux-2-klein-4b-Q4_0", prompt: "a fox", count: 2, width: 512, height: 512, steps: nil, seed: 5, picture: nil), port: port) {
                switch e {
                case .progress(_, let step, _): if step != nil { steps += 1 }
                case .preview: early += 1
                case .picture(_, let seed): seeds.append(seed)
                }
            }
            expect(steps > 0, "no steps"); expectEqual(seeds, [5, 6])
            var why = ""
            do { for try await _ in RouterImages.stream(["prompt": "fail"], port: port) {} } catch { why = error.localizedDescription }
            expectEqual(why, "out of paint")
            do { for try await _ in RouterImages.stream(["prompt": ""], port: port) {} } catch { why = error.localizedDescription }
            expect(why.contains("Say what to draw"), why)
        }
    }),
    ("images: pictures are kept with their settings, under names Finder can sort", {
        let store = PictureStore(folder: URL(fileURLWithPath: tempDir() + "/pictures"))
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let p = MadePicture(prompt: "A fox/../ reading: “news” in a very long Paris café scene that goes on", model: "m", width: 512, height: 512, steps: 4, seed: 7, seconds: 2, created: when)
        let a = try store.save(Data("one".utf8), p)
        var q = p; q.id = "b"; q.created = when.addingTimeInterval(1)
        let b = try store.save(Data("two".utf8), q)
        expect(a.file != b.file && a.file.contains("A fox reading news in a very long Paris") && !a.file.contains("/"), "\(a.file) \(b.file)")
        expectEqual(store.all().map(\.id), ["b", p.id])
        expectEqual(try Data(contentsOf: store.url(store.all()[1])), Data("one".utf8))
        try FileManager.default.removeItem(at: store.url(a))
        expectEqual(store.all().map(\.id), ["b"])
    }),
    ("images: what a model still needs, and a line for Terminal that survives quotes", {
        let dir = tempDir(), klein = ImageModelSet.all[0]
        expectEqual(klein.filesToGet(klein.models[0], in: [dir]).count, 3)
        writeFile(dir + "/" + kleinFiles[1], bytes: 10)
        expectEqual(ImageModelSet.all[1].filesToGet(ImageModelSet.all[1].models[0], in: [dir]).map(\.name), ["z_image_turbo-Q4_K.gguf", "ae.safetensors"])   // the text encoder is shared
        writeFile(dir + "/x/flux-2-klein-4b-Q8_0.gguf", bytes: 10)
        expectEqual(klein.filesToGet(klein.models[0], in: [dir]).map(\.name), ["full_encoder_small_decoder.safetensors"])   // another version of it will do
        let line = RouterImages.curl(["prompt": "the fox's den", "n": 1], port: 47821)
        expect(line.contains(#"the fox'\''s den"#) && line.contains("/v1/images/generations"), line)
    }),
    ("images: hanging up cancels the drawing", {
        try await withImages(genSeconds: 20) { h, base in
            let task = Task {
                for try await _ in HTTPClient.streamLines(URL(string: base + "/images/generations")!, json: ["prompt": "a fox", "stream": true, "progress": true], timeout: 30) {}
            }
            var log = ""
            for i in 0..<60 {
                try await Task.sleep(nanoseconds: 100_000_000)
                if i == 15 { task.cancel() }
                log = await h.service.engines.logs(engineID: "sdcpp")
                if log.contains("cancelled") { break }
            }
            expect(log.contains("cancelled"), "still drawing: \(log)")
        }
    }),
    ("images: the edits API sends the picture along; a model that only draws from words refuses it", {
        func form(_ picture: Data = png(640, 320), mask: Data? = nil) -> Data {
            Multipart.encode([.init(name: "prompt", headers: "Content-Disposition: form-data; name=\"prompt\"", data: Data("make it blue".utf8)),
                              .init(name: "image", headers: "Content-Disposition: form-data; name=\"image\"; filename=\"a.png\"\r\nContent-Type: image/png", data: picture)]
                + (mask.map { [.init(name: "mask", headers: "Content-Disposition: form-data; name=\"mask\"; filename=\"m.png\"", data: $0)] } ?? []), boundary: "b0")
        }
        try await withImages { _, base in
            let r = try await HTTPClient.post(URL(string: base + "/images/edits")!, body: form(), contentType: "multipart/form-data; boundary=b0", timeout: 30)
            expectEqual(r.status, 200)
            guard case .array(let data)? = try JSONDecoder().decode(JSONValue.self, from: r.body)["data"] else { return expect(false, "no data") }
            let sent = echoed(data.first)
            guard case .array(let refs)? = sent?["ref_images"] else { return expect(false, "no picture sent") }
            expectEqual(refs.count, 1)
            // The result is the picture's own size, and never larger than the engine can take.
            expect(sent?["width"]?.numberValue == 640 && sent?["height"]?.numberValue == 320, "\(String(describing: sent?["width"]))")
            let big = try await HTTPClient.post(URL(string: base + "/images/edits")!, body: form(png(4000, 2000), mask: png(400, 200, clearLeft: true)), contentType: "multipart/form-data; boundary=b0", timeout: 30)
            guard case .array(let d2)? = try JSONDecoder().decode(JSONValue.self, from: big.body)["data"], let shrunk = echoed(d2.first) else { return expect(false, "no data") }
            expect(shrunk["width"]?.numberValue == 1536 && shrunk["height"]?.numberValue == 768, "\(String(describing: shrunk["width"]))")
            // OpenAI's mask is see-through where the picture may change; the engine's is white there.
            let mask = shrunk["mask_image"]?.stringValue.flatMap { Data(base64Encoded: $0) }.flatMap(shades)
            expect(mask?.width == 1536 && mask?.left == 255 && mask?.right == 0, "\(String(describing: mask))")
            expect(shrunk["ref_images"] == nil && shrunk["init_image"] != nil, "a masked picture should not also be a reference")
            let text = try await HTTPClient.post(URL(string: base + "/images/edits")!, body: form(Data("not a picture".utf8)), contentType: "multipart/form-data; boundary=b0", timeout: 30)
            expect(text.status == 400 && String(decoding: text.body, as: UTF8.self).contains("isn't a picture"), "\(text.status)")
        }
        try await withImages(files: ["a/z_image_turbo-Q4_K.gguf", "a/ae.safetensors", kleinFiles[1]]) { _, base in
            let r = try await HTTPClient.post(URL(string: base + "/images/edits")!, body: form(), contentType: "multipart/form-data; boundary=b0", timeout: 30)
            expectEqual(r.status, 400)
            expect(String(decoding: r.body, as: UTF8.self).contains("words only"), String(decoding: r.body, as: UTF8.self))
        }
    }),
    ("images: a bigger model only ComfyUI runs is neither chosen nor started for the images API", {
        let comfy = FakeAdapter(id: "comfyui", displayName: "Fake Comfy", defaultPort: freePort())
        try await withImages(extra: [comfy]) { h, base in
            writeFile(h.modelsDir + "/flux1-dev-Q8_0.gguf", bytes: 90_000)
            _ = await h.service.modelList(refresh: true)
            let r = try await post(base + "/images/generations", ["model": "gpt-image-1", "prompt": "a fox"])
            expectEqual(r.status, 200)
            let named = try await post(base + "/images/generations", ["model": "flux1-dev-Q8_0", "prompt": "a fox"])
            expectEqual(named.status, 409)
            expectEqual(await h.service.engines.currentRuns().map(\.engineID), ["sdcpp"])
        }
    }),
    ("mflux: its server draws, changes pictures, reports failures, stops when asked, and answers only Ghost State", {
        let packages = tempDir(), port = freePort()
        for (file, text) in fakeMFlux {
            let url = URL(fileURLWithPath: packages + "/" + file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let engine = FakeMFluxAdapter(defaultPort: port, packages: packages, real: MFluxAdapter(stateDirectory: URL(fileURLWithPath: tempDir()), python: "/usr/bin/python3"))
        try await withImages(files: [], extra: [engine]) { h, base in
            mfluxModel(h.modelsDir + "/VisualInference/Ideogram-4.6-dev-MLX-5bit")
            _ = await h.service.modelList(refresh: true)
            let r = try await post(base + "/images/generations", ["prompt": "a sign", "n": 2, "seed": 5, "size": "1000x1000"])
            guard case .array(let data)? = r.json?["data"], data.count == 2 else { return expect(false, "\(r)") }
            let drawn = echoed(data[1])
            expectEqual(drawn?["cls"]?.stringValue, "Ideogram46"); expectEqual(drawn?["seed"]?.numberValue, 6)
            expectEqual(drawn?["num_inference_steps"]?.numberValue, 12); expectEqual(drawn?["width"]?.numberValue, 992)
            let changed = try await post(base + "/images/edits", ["prompt": "bluer", "image": .string(png(640, 320).base64EncodedString())])
            guard case .array(let edited)? = changed.json?["data"] else { return expect(false, "\(changed)") }
            expectEqual(echoed(edited.first)?["cls"]?.stringValue, "Ideogram46Edit")
            let failed = try await post(base + "/images/generations", ["prompt": "fail"])
            expect(failed.status == 500 && failed.json?["error"]?["message"]?.stringValue == "out of paint", "\(failed)")
            let masked = try await post(base + "/images/edits", ["prompt": "x", "image": .string(png(64, 64).base64EncodedString()), "mask": .string(png(64, 64).base64EncodedString())])
            expectEqual(masked.status, 400)
            // Hanging up stops it between steps.
            let task = Task { for try await _ in RouterImages.stream(["prompt": "slow", "n": 8], port: URL(string: base)!.port!) {} }
            try await Task.sleep(nanoseconds: 700_000_000); task.cancel()
            var log = ""
            for _ in 0..<30 { log = await h.service.engines.logs(engineID: "mflux"); if log.contains("cancelled") { break }; try await Task.sleep(nanoseconds: 100_000_000) }
            expect(log.contains("cancelled"), log)
            // Without the key, or from a web page, nothing.
            var plain = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/sdcpp/v1/capabilities")!)
            expectEqual((try await URLSession.shared.data(for: plain).1 as? HTTPURLResponse)?.statusCode, 401)
            plain.setValue("https://example.com", forHTTPHeaderField: "Origin")
            expectEqual((try await URLSession.shared.data(for: plain).1 as? HTTPURLResponse)?.statusCode, 403)
        }
    }),
    ("mflux: a folder it saved is one image model, and its parts are not models of their own", {
        let dir = tempDir()
        mfluxModel(dir + "/VisualInference/Ideogram-4.6-dev-MLX-5bit"); mfluxModel(dir + "/someone/FIBO-2-mflux-q4")
        let found = Registry.scan(ScanRoots(localDirectories: [], ghostStateModels: dir))
        expectEqual(Set(found.map(\.name)), ["VisualInference/Ideogram-4.6-dev-MLX-5bit", "someone/FIBO-2-mflux-q4"])
        expect(found.allSatisfy { $0.kind == .image }, "\(found.map(\.kind))")
        let mflux = MFluxAdapter(stateDirectory: URL(fileURLWithPath: tempDir()), python: "/usr/bin/python3")
        guard let ideogram = found.first(where: { $0.name.contains("Ideogram") }), let fibo = found.first(where: { $0.name.contains("FIBO") }) else { return }
        expect(mflux.compatibility(with: ideogram).isCompatible && !mflux.compatibility(with: fibo).isCompatible, "known settings only")
        let set = ImageModelSet.of(ideogram)
        expect(set?.restricted == true && set?.filesToGet(set!.models[0], in: [dir]).isEmpty == true, "\(String(describing: set?.name))")
        let spec = try mflux.launchSpec(for: ideogram, port: 1, options: LaunchOptions())
        expect(spec.environment["HF_HUB_OFFLINE"] == "1" && !spec.arguments.contains { $0.contains(mflux.requestKey ?? "?") }, "the key is on the command line, or it may download")
    }),
    ("discover: image models go to image engines, with their other files; ones nothing here runs say so", {
        func repo(_ id: String, _ task: String?, tags: [String], library: String? = nil) -> HubModel { var m = HubModel(id: id, pipelineTag: task, tags: tags); m.libraryName = library; return m }
        let klein = repo("unsloth/FLUX.2-klein-4B-GGUF", "image-to-image", tags: ["gguf"], library: "ggml"), qwen = repo("unsloth/Qwen-Image-2.1-GGUF", "text-to-image", tags: ["gguf"])
        let ideogram = repo("VisualInference/Ideogram-4.6-dev-MLX-5bit", "image-to-image", tags: ["mlx", "mflux"], library: "mlx"), fibo = repo("mflux-community/fibo2-mflux-q4", "text-to-image", tags: ["mflux"], library: "mflux")
        func runs(_ m: HubModel) -> [String] { EngineManager.standardAdapters().filter { $0.runsHubRepo(m) }.map(\.id) }
        expectEqual(runs(klein), ["sdcpp"]); expectEqual(runs(ideogram), ["mflux"]); expectEqual(runs(qwen), []); expectEqual(runs(fibo), [])
        for m in [qwen, fibo] { if case .no(let why) = m.runnable { expect(why.contains("image model"), why) } else { expect(false, "\(m.id) offered") } }
        // A model that looks at pictures is still a language model.
        expect(runs(repo("unsloth/Qwen3-VL-8B-GGUF", "image-text-to-text", tags: ["gguf"])).contains("llamacpp"), "vision model lost")
        let files = [HubFile(path: "README.md", size: 1), HubFile(path: "assets/a.png", size: 9), HubFile(path: "text_encoder/0.safetensors", size: 5), HubFile(path: "transformer/0.safetensors", size: 7), HubFile(path: "vae/0.safetensors", size: 2)]
        let v = Hub.variants(from: files, repo: ideogram.id)
        expect(v.count == 1 && v[0].format == "mflux" && v[0].files.count == 4, "\(v)")
    }),
    ("images: with no image model, the answer says what to get", {
        try await withImages(files: []) { _, base in
            let r = try await post(base + "/images/generations", ["prompt": "a fox"])
            expectEqual(r.status, 404)
            expect(r.json?["error"]?["message"]?.stringValue?.contains("FLUX.2 klein 4B") == true, "\(r)")
        }
    }),
    ("registry: a file's header is read again only when the file changes", {
        let dir = tempDir(), path = dir + "/M-Q4_K_M.gguf"
        func words() -> Int? { Registry.scan(ScanRoots(localDirectories: [dir])).first?.vocabSize }
        writeTensorGGUF(path, vocab: 20, tensors: [("w", randomBytes(64, seed: 1))])
        expectEqual(words(), 20); expectEqual(words(), 20)
        try await Task.sleep(nanoseconds: 20_000_000)
        writeTensorGGUF(path, vocab: 30, tensors: [("w", randomBytes(64, seed: 1))])
        expectEqual(words(), 30)
    }),
    ("releases: a project that builds many times a day is offered now and then; others at once", {
        let sd = SDCppAdapter(home: tempDir()).release, prism = PrismMLRelease.source(home: tempDir())
        expect(!sd.worthUpdating(from: "master-1278-f5917dd", to: "master-1290-abc"), "offered 12 builds on")
        expect(sd.worthUpdating(from: "master-1278-f5917dd", to: "master-1338-abc"), "not offered 60 builds on")
        expect(prism.worthUpdating(from: "prism-b1-old", to: "prism-b2-abc") && !prism.worthUpdating(from: nil, to: "x"), "prism")
        let json = #"[{"tag_name":"master-1278-f5917dd","assets":[{"name":"sd-master-f5917dd-bin-Linux-Ubuntu-24.04-x86_64.zip","browser_download_url":"https://x/l.zip","size":1},{"name":"sd-master-f5917dd-bin-Darwin-macOS-26.7.3-arm64.zip","browser_download_url":"https://x/m.zip","size":2,"digest":"sha256:ab"}]}]"#
        expectEqual(sd.parse(Data(json.utf8))?.url.lastPathComponent, "m.zip")
    }),
] }
