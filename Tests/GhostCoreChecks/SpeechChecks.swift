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
    var genSeconds: Double = 0.2
    func detect() -> EngineInstall { real.detect() }
    func compatibility(with model: ModelRecord) -> Compatibility { real.compatibility(with: model) }
    func servedModelName(for model: ModelRecord) -> String { model.name }
    func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        var spec = try real.launchSpec(for: model, port: port, options: options)
        spec.arguments += ["--gen-seconds", String(genSeconds)]
        return spec
    }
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
    ("transcripts: a recording is kept before it is transcribed, timed, saved as subtitles, and stopped by hanging up", {
        let dir = tempDir(), store = TranscriptStore(folder: URL(fileURLWithPath: dir + "/transcripts"))
        // Three seconds: silence, then a tone, as 16-bit stereo WAV.
        var pcm = Data()
        for i in 0..<48_000 { let v = Int16(i < 24_000 ? 0 : 9000 * sin(Double(i) / 8)); withUnsafeBytes(of: v.littleEndian) { pcm += Data($0) + Data($0) } }
        func le(_ v: UInt32, _ n: Int) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0.prefix(n)) } }
        var wav = Data("RIFF".utf8)
        wav += le(UInt32(36 + pcm.count), 4); wav += Data("WAVEfmt ".utf8)
        for (v, n) in [(16, 4), (1, 2), (2, 2), (16_000, 4), (64_000, 4), (4, 2), (16, 2)] as [(UInt32, Int)] { wav += le(v, n) }
        wav += Data("data".utf8); wav += le(UInt32(pcm.count), 4); wav += pcm
        try wav.write(to: URL(fileURLWithPath: dir + "/a.wav"))
        let t = try await store.add(URL(fileURLWithPath: dir + "/a.wav"), title: "Chat: Dana/Sam", created: Date(timeIntervalSince1970: 1_800_000_000))
        expect(abs(t.length - 3) < 0.05 && t.levels.count == 30, "\(t.length) \(t.levels.count)")
        expect(t.levels[3] < 20 && t.levels[22] > 200, "\(t.levels)")
        expect(t.file.hasSuffix("Chat Dana Sam.m4a") && !t.done, t.file)
        for (name, why) in [("junk.mp3", "can't read"), ("none.wav", "can't read")] {
            if name == "junk.mp3" { writeFile(dir + "/junk.mp3", bytes: 5000) }
            do { _ = try await store.add(URL(fileURLWithPath: dir + "/" + name), title: "x"); expect(false, "kept \(name)") } catch { expect(error.localizedDescription.contains(why), error.localizedDescription) }
        }
        expectEqual(try FileManager.default.contentsOfDirectory(atPath: store.folder.path).count, 2)   // nothing left of the two that failed

        for slow in [false, true] {
            let engine = FakeWhisperAdapter(real: WhisperCppAdapter(stateDirectory: URL(fileURLWithPath: tempDir()), executable: FakeAdapter.binary), defaultPort: freePort(), genSeconds: slow ? 20 : 0.1)
            let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort()), engine])
            whisperFile(h.modelsDir + "/ggml-base.bin"); whisperFile(h.modelsDir + "/ggml-base.en.bin")
            _ = await h.service.modelList(refresh: true)
            let router = ModelRouter(service: h.service)
            let server = HTTPServer(port: 0, bodyLimit: 64 << 20, hangUpCancels: ModelRouter.hangUpCancels) { await router.handle($0) }
            let port = Int(try server.start())
            defer { server.stop(); h.server.stop() }
            if slow {
                let task = Task { try await RouterSpeech.transcribe(t, in: store, model: "whisper-base", port: port) }
                for _ in 0..<100 where await h.service.engines.currentRuns().isEmpty { try await Task.sleep(nanoseconds: 100_000_000) }
                try await Task.sleep(nanoseconds: 700_000_000)
                task.cancel()
                var status: Int?
                for _ in 0..<40 where status == nil { try await Task.sleep(nanoseconds: 100_000_000); status = await h.service.requests(hours: 1).first?.status }
                expectEqual(status, RequestRecord.clientClosed)
            } else {
                let done = try await RouterSpeech.transcribe(t, in: store, model: "whisper-base", port: port)
                expectEqual(done.lines.map(\.text), ["Bonjour,", "les amis.", "Ça va ?"]); expectEqual(done.sentences.map(\.text), ["Bonjour, les amis.", "Ça va ?"]); expectEqual(done.language, "fr"); expect(done.done, "not done")
                expectEqual(done.srt, "1\n00:00:00,000 --> 00:00:01,500\nBonjour,\n\n2\n00:00:01,500 --> 00:00:01,800\nles amis.\n\n3\n00:00:02,250 --> 00:00:03,000\nÇa va ?\n")
                expect(done.vtt.hasPrefix("WEBVTT\n\n00:00:00.000 --> 00:00:01.500\nBonjour,"), done.vtt)
                expectEqual([0, 1.9, 2.3].map { Transcript.line(at: $0, in: done.sentences) }, [0, 0, 1])
                try store.save(done)
                expectEqual(store.all().first?.lines, done.lines)
                do { _ = try await RouterSpeech.transcribe(t, in: store, model: "whisper-base.en", english: true, port: port); expect(false, "translated by a model that can't") } catch { expect(error.localizedDescription.contains("knows English only"), error.localizedDescription) }
                // The recording gone in Finder: a late answer doesn't bring back half of it.
                try FileManager.default.removeItem(at: store.url(t)); try store.save(done)
                expect(store.all().isEmpty, "came back")
                _ = try await store.add(URL(fileURLWithPath: dir + "/a.wav"), title: "Chat: Dana/Sam", created: t.created)
            }
            for e in await h.service.engines.currentRuns() { _ = try? await h.service.engines.stop(engineID: e.engineID) }
        }
    }),
] }
