import Foundation
import GhostCore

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
private func withImages(genSeconds: Double = 0.4, files: [String] = kleinFiles, _ body: (ServiceHarness, String) async throws -> Void) async throws {
    let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort()),
                                                     FakeImageAdapter(defaultPort: freePort(), genSeconds: genSeconds)])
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

/// The fake server's "picture" is the request it was sent.
private func echoed(_ entry: JSONValue?) -> JSONValue? {
    entry?["b64_json"]?.stringValue.flatMap { Data(base64Encoded: $0) }.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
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
            for m in set.models { expectEqual(ImageModelSet.of(file: m.path)?.id, set.id) }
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
        func form() -> Data {
            Multipart.encode([.init(name: "prompt", headers: "Content-Disposition: form-data; name=\"prompt\"", data: Data("make it blue".utf8)),
                              .init(name: "image", headers: "Content-Disposition: form-data; name=\"image\"; filename=\"a.png\"\r\nContent-Type: image/png", data: Data("PNGDATA".utf8))], boundary: "b0")
        }
        try await withImages { _, base in
            let r = try await HTTPClient.post(URL(string: base + "/images/edits")!, body: form(), contentType: "multipart/form-data; boundary=b0", timeout: 30)
            expectEqual(r.status, 200)
            guard case .array(let data)? = try JSONDecoder().decode(JSONValue.self, from: r.body)["data"] else { return expect(false, "no data") }
            let sent = echoed(data.first)
            expectEqual(sent?["ref_images"], .array([.string(Data("PNGDATA".utf8).base64EncodedString())]))
            expect(sent?["width"] == nil, "the size should be the picture's own")
        }
        try await withImages(files: ["a/z_image_turbo-Q4_K.gguf", "a/ae.safetensors", kleinFiles[1]]) { _, base in
            let r = try await HTTPClient.post(URL(string: base + "/images/edits")!, body: form(), contentType: "multipart/form-data; boundary=b0", timeout: 30)
            expectEqual(r.status, 400)
            expect(String(decoding: r.body, as: UTF8.self).contains("words only"), String(decoding: r.body, as: UTF8.self))
        }
    }),
    ("images: with no image model, the answer says what to get", {
        try await withImages(files: []) { _, base in
            let r = try await post(base + "/images/generations", ["prompt": "a fox"])
            expectEqual(r.status, 404)
            expect(r.json?["error"]?["message"]?.stringValue?.contains("FLUX.2 klein 4B") == true, "\(r)")
        }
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
