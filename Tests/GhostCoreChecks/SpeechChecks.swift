import Foundation
import GhostCore

/// whisper.cpp's adapter, starting the stand-in engine with the arguments the real one would get.
struct FakeWhisperAdapter: EngineAdapter {
    let real: WhisperCppAdapter
    let id = "whispercpp"
    let displayName = "whisper.cpp"
    let defaultPort: Int
    let startupTimeout: Double = 15
    var healthPath: String { real.healthPath }
    var apiPath: String { real.apiPath }
    var api: EngineAPI { .audio }
    var runsAlongside: Bool { true }
    func detect() -> EngineInstall { real.detect() }
    func compatibility(with model: ModelRecord) -> Compatibility { real.compatibility(with: model) }
    func servedModelName(for model: ModelRecord) -> String { model.name }
    func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec { try real.launchSpec(for: model, port: port, options: options) }
}

private func whisperFile(_ path: String, bytes: Int = 2 << 20) {
    writeFile(path, bytes: bytes)
    if let f = FileHandle(forWritingAtPath: path) { f.write(Data("lmgg".utf8)); try? f.close() }
}

func makeSpeechChecks() -> [Check] { [
    ("whisper: its files are speech models by their first bytes; other .bin files and its voice detector are not", {
        let dir = tempDir()
        whisperFile(dir + "/ggerganov/whisper.cpp/ggml-large-v3-turbo-q5_0.bin"); whisperFile(dir + "/ggerganov/whisper.cpp/ggml-base.en.bin")
        whisperFile(dir + "/x/ggml-silero-v5.bin"); writeFile(dir + "/x/pytorch_model.bin", bytes: 2 << 20)
        let found = Registry.scan(ScanRoots(localDirectories: [], ghostStateModels: dir))
        expectEqual(Set(found.map(\.name)), ["whisper-large-v3-turbo-q5_0", "whisper-base.en"])
        expect(found.allSatisfy { $0.kind == .speech && $0.engines == ["whispercpp"] && $0.source.hasSuffix("ggerganov/whisper.cpp") }, "\(found)")
        // Each language as it should be: English-only models are told so, the others listen for it.
        let engine = WhisperCppAdapter(stateDirectory: URL(fileURLWithPath: tempDir()), executable: "/usr/bin/true")
        for (name, language) in [("whisper-base.en", "en"), ("whisper-large-v3-turbo-q5_0", "auto")] {
            guard let m = found.first(where: { $0.name == name }) else { continue }
            let args = try engine.launchSpec(for: m, port: 1, options: LaunchOptions()).arguments
            expectEqual(args.firstIndex(of: "-l").map { args[$0 + 1] }, language)
        }
        expect(!MLXAudioAdapter().compatibility(with: found[0]).isCompatible, "offered to MLX Audio")
    }),
    ("whisper: Discover lists every size of the model, and only whisper.cpp for it", {
        let repo = HubModel(id: "ggerganov/whisper.cpp", pipelineTag: "automatic-speech-recognition", tags: ["license:mit"])
        expectEqual(EngineManager.standardAdapters().filter { $0.runsHubRepo(repo) }.map(\.id), ["whispercpp"])
        let v = Hub.variants(from: [HubFile(path: "README.md", size: 1), HubFile(path: "ggml-small-q5_1.bin", size: 190), HubFile(path: "ggml-base.bin", size: 148), HubFile(path: "ggml-base-encoder.mlmodelc.zip", size: 9)], repo: repo.id)
        expectEqual(v.map(\.name), ["whisper-base", "whisper-small-q5_1"])
    }),
    ("whisper: transcribes behind a secret path, tidies the text, converts M4A, translates only when it can", {
        let state = URL(fileURLWithPath: tempDir()), port = freePort()
        let engine = FakeWhisperAdapter(real: WhisperCppAdapter(stateDirectory: state, executable: FakeAdapter.binary), defaultPort: port)
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort()), engine])
        whisperFile(h.modelsDir + "/ggml-base.bin")
        _ = await h.service.modelList(refresh: true)
        let router = ModelRouter(service: h.service)
        let server = HTTPServer(port: 0, bodyLimit: 64 << 20) { await router.handle($0) }
        let base = "http://127.0.0.1:\(Int(try server.start()))/v1/audio/"
        defer { server.stop(); h.server.stop() }
        func ask(_ path: String, _ sound: Data, _ fields: [String: String] = [:]) async throws -> (status: Int, body: Data, contentType: String) {
            var form: [Multipart.Part] = [.init(name: "file", headers: "Content-Disposition: form-data; name=\"file\"; filename=\"a\"", data: sound)]
            for (k, v) in fields { Multipart.set(&form, k, v) }
            return try await HTTPClient.post(URL(string: base + path)!, body: Multipart.encode(form, boundary: "b0"), contentType: "multipart/form-data; boundary=b0", timeout: 30)
        }
        let wav = Data("RIFF1234WAVEfmt sound".utf8)
        let r = try await ask("transcriptions", wav, ["model": "whisper-1"])
        let j = try JSONDecoder().decode(JSONValue.self, from: r.body)
        expectEqual(j["text"]?.stringValue, "heard\nyou")
        expect(j["form"]?.stringValue?.contains("WAVEfmt sound") == true, "the recording was changed")
        // Without the secret path there is nothing to call, even the health check.
        for path in ["/health", "/load", "/inference", "/audio/transcriptions"] {
            expectEqual(try await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)\(path)")!).status, 404)
        }
        expectEqual(String(decoding: try await ask("transcriptions", wav, ["response_format": "srt"]).body, as: UTF8.self).hasPrefix("1\n00:00"), true)
        let english = try JSONDecoder().decode(JSONValue.self, from: try await ask("translations", wav).body)
        expect(english["form"]?.stringValue?.contains("name=\"translate\"") == true, "not asked to translate")
        // A turbo model would answer in the original language: refused, with models that can.
        whisperFile(h.modelsDir + "/ggml-large-v3-turbo.bin"); _ = await h.service.modelList(refresh: true)
        let turbo = try await ask("translations", wav, ["model": "whisper-large-v3-turbo"])
        expect(turbo.status == 400 && String(decoding: turbo.body, as: UTF8.self).contains("whisper-small"), "\(turbo.status)")
        // A recording as an iPhone makes them.
        let dir = tempDir()
        let made = try await Exec.run("/usr/bin/afconvert", ["-f", "m4af", "-d", "aac", "/System/Library/Sounds/Ping.aiff", dir + "/ping.m4a"], timeout: 30)
        if made.code == 0, let m4a = FileManager.default.contents(atPath: dir + "/ping.m4a") {
            let c = try JSONDecoder().decode(JSONValue.self, from: try await ask("transcriptions", m4a).body)
            expect(c["form"]?.stringValue?.contains("RIFF") == true, "M4A was not converted")
        }
        let junk = try await ask("transcriptions", Data("this is not a recording at all".utf8))
        expect(junk.status == 400 && String(decoding: junk.body, as: UTF8.self).contains("M4A"), "\(junk.status)")
        for e in await h.service.engines.currentRuns() { _ = try? await h.service.engines.stop(engineID: e.engineID) }
    }),
] }
