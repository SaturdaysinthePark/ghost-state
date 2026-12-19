import CryptoKit
import Foundation
import GhostCore

/// A stand-in for huggingface.co: search, file listing, and downloads with Range support.
/// Repositories under "gated/" need the token "secret".
final class FakeHub: @unchecked Sendable {
    let files: [String: Data]          // "owner/repo/path" → content
    let server: HTTPServer
    let port: Int
    let requests = LockedBox<[String]>([])
    var base: URL { URL(string: "http://127.0.0.1:\(port)")! }

    init(files: [String: Data], corrupt: Set<String> = [], slow: Set<String> = [], readme: String? = nil) throws {
        self.files = files
        let requests = self.requests
        server = HTTPServer(port: 0) { req in
            requests.update { $0.append("\(req.method) \(req.path) auth=\(req.headers["authorization"] != nil)") }
            let p = req.path
            if p.hasSuffix("/raw/main/README.md") {
                return readme.map { HTTPResponse(status: 200, headers: ["Content-Type": "text/plain"], body: .data(Data($0.utf8))) } ?? .error(404, "none")
            }
            if p == "/api/models" {
                return .json([["id": "o/Tiny-GGUF", "downloads": 10, "likes": 2, "pipeline_tag": "text-generation"],
                              ["id": "gated/Locked-GGUF", "downloads": 5, "gated": "manual"]] as JSONValue)
            }
            if p.hasPrefix("/api/models/"), p.hasSuffix("/tree/main") {
                let repo = String(p.dropFirst("/api/models/".count).dropLast("/tree/main".count))
                let entries: [JSONValue] = files.filter { $0.key.hasPrefix(repo + "/") }.sorted { $0.key < $1.key }.map { key, data in
                    let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    return ["type": "file", "path": .string(String(key.dropFirst(repo.count + 1))), "size": .number(Double(data.count)),
                            "lfs": ["oid": .string(sha), "size": .number(Double(data.count))]]
                }
                return .json(JSONValue.array(entries))
            }
            if let r = p.range(of: "/resolve/main/") {
                let repo = String(p[p.index(after: p.startIndex)..<r.lowerBound])
                let key = repo + "/" + p[r.upperBound...]
                if repo.hasPrefix("gated/"), req.headers["authorization"] != "Bearer secret" { return .error(401, "gated") }
                guard var data = files[key] else { return .error(404, "no file") }
                if slow.contains(key) { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                if corrupt.contains(key) { data[0] ^= 0xFF }
                if let range = req.headers["range"], range.hasPrefix("bytes="), let start = Int(range.dropFirst(6).dropLast()) {
                    return HTTPResponse(status: 206, headers: ["Content-Type": "application/octet-stream"], body: .data(data.subdata(in: start..<data.count)))
                }
                return HTTPResponse(status: 200, headers: ["Content-Type": "application/octet-stream"], body: .data(data))
            }
            return .error(404, "not found")
        }
        port = Int(try server.start())
    }
}

func makeHubChecks() -> [Check] { [
    ("hub: a dropped connection is tried again; other errors are not", {
        let tries = LockedBox(0)
        try await Hub.retryingDrops(tries: 3, isCancelled: { false }) {
            tries.update { $0 += 1 }
            if tries.get() < 2 { throw URLError(.networkConnectionLost) }
        }
        expectEqual(tries.get(), 2)
        let other = LockedBox(0)
        do {
            try await Hub.retryingDrops(tries: 3, isCancelled: { false }) { other.update { $0 += 1 }; throw URLError(.badURL) }
        } catch {}
        expectEqual(other.get(), 1)
    }),
    ("hub: README summaries leave out code blocks and empty links", {
        let md = "This model was converted to MLX format from [small](), a speech recognition model by OpenAI.\n\n```\ngit clone https://github.com/ml-explore/mlx-examples.git\npip install -r requirements.txt\n```\n"
        let s = Hub.summary(of: md)
        expect(s.hasPrefix("This model was converted to MLX format from small,"), s)
        expect(!s.contains("git clone") && !s.contains("[small]"), s)
    }),
    ("hub: an original Transformers release says so, and its base name finds its GGUF and MLX versions", {
        var orig = HubModel(id: "meta-models/Muse-Glimmer-1.5-30B", pipelineTag: "image-text-to-text", tags: ["transformers", "safetensors"])
        orig.libraryName = "transformers"
        guard case .no(let why) = orig.runnable else { expect(false, "should not run"); return }
        expect(why.contains("original full-precision release") && !why.contains("ComfyUI"), "reason, with what Ghost State runs kept apart")
        expectEqual(orig.baseName, "Muse-Glimmer-1.5-30B")
        expectEqual(HubModel(id: "meta-models/Muse-Glimmer-1.5-30B-GGUF").baseName, "Muse-Glimmer-1.5-30B")
        expectEqual(HubModel(id: "x/Qwen3-8B-MLX-4bit").baseName, "Qwen3-8B")
        // A bundled DFlash drafter comes along with the model; it is not a quality choice.
        let files = [HubFile(path: "Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf", size: 15_690_000_000),
                     HubFile(path: "dflash-Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf", size: 1_880_000_000),
                     HubFile(path: "mmproj-Muse-Glimmer-1.5-30B-INT4.gguf", size: 1_660_000_000)]
        let v = Hub.variants(from: files)
        expectEqual(v.map(\.name), ["Muse-Glimmer-1.5-30B-INT4-Q4_K"])
        expectEqual(v.first?.files.count, 3)
    }),
    ("hub: search, files and download choices", {
        let hub = try FakeHub(files: [
            "o/Tiny-GGUF/Tiny-Q4_K_M.gguf": randomBytes(3000, seed: 1),
            "o/Tiny-GGUF/Tiny-Q8_0.gguf": randomBytes(5000, seed: 2),
            "o/Tiny-GGUF/big/Tiny-BF16-00001-of-00002.gguf": randomBytes(6000, seed: 3),
            "o/Tiny-GGUF/big/Tiny-BF16-00002-of-00002.gguf": randomBytes(6000, seed: 4),
            "o/Tiny-GGUF/mmproj-Tiny-F16.gguf": randomBytes(500, seed: 5),
            "o/Tiny-GGUF/mmproj-Tiny-F32.gguf": randomBytes(900, seed: 6),
            "o/Tiny-GGUF/README.md": Data("hi".utf8),
            "o/Tiny-GGUF/Tiny-Repair-LoRA-F16.gguf": randomBytes(100, seed: 9),
        ])
        defer { hub.server.stop() }
        let found = try await Hub.search("tiny", base: hub.base)
        expectEqual(found.map(\.id), ["o/Tiny-GGUF", "gated/Locked-GGUF"])
        expectEqual(found.map(\.gated), [false, true])
        let files = try await Hub.files(repo: "o/Tiny-GGUF", base: hub.base)
        expectEqual(files.count, 8)
        let variants = Hub.variants(from: files)
        expectEqual(variants.map(\.name), ["Tiny-Q4_K_M", "Tiny-Q8_0", "Tiny-BF16"])
        expectEqual(variants.map(\.quant), ["Q4_K_M", "Q8_0", "BF16"])
        expectEqual(variants[2].files.count, 3)                                   // two shards + projector
        expect(variants.allSatisfy { $0.files.last?.path == "mmproj-Tiny-F16.gguf" }, "smallest projector added")
        expectEqual(variants[0].totalBytes, 3500)
    }),
    ("hub: downloads verify checksums, resume, and refuse corrupt data", {
        let a = randomBytes(200_000, seed: 7), b = randomBytes(1000, seed: 8)
        let hub = try FakeHub(files: ["o/R/A.gguf": a, "o/R/B.gguf": b, "o/R/C.gguf": b], corrupt: ["o/R/C.gguf"])
        defer { hub.server.stop() }
        let dir = tempDir()
        let files = try await Hub.files(repo: "o/R", base: hub.base)
        // Half of A is already here from an interrupted download.
        FileManager.default.createFile(atPath: dir + "/A.gguf.partial", contents: a.prefix(100_000))
        let last = LockedBox<Int64>(0)
        let paths = try await Hub.download(repo: "o/R", files: files.filter { $0.path != "C.gguf" }, to: dir, base: hub.base, token: nil,
                                           progress: { done, _ in last.set(done) })
        expectEqual(paths.map { ($0 as NSString).lastPathComponent }, ["A.gguf", "B.gguf"])
        expectEqual(FileManager.default.contents(atPath: dir + "/A.gguf"), a)
        expect(!FileManager.default.fileExists(atPath: dir + "/A.gguf.partial"), "partial renamed")
        expectEqual(last.get(), 201_000)
        expect(hub.requests.get().contains { $0.contains("A.gguf") }, "A requested")
        // Already complete: nothing is fetched again.
        let before = hub.requests.get().count
        _ = try await Hub.download(repo: "o/R", files: files.filter { $0.path == "B.gguf" }, to: dir, base: hub.base, token: nil)
        expectEqual(hub.requests.get().count, before)
        // Corrupt data is caught by the checksum and discarded.
        do {
            _ = try await Hub.download(repo: "o/R", files: files.filter { $0.path == "C.gguf" }, to: dir, base: hub.base, token: nil)
            expect(false, "corrupt file accepted")
        } catch let e as HubError { expectEqual(e, .checksumMismatch("C.gguf")) }
        expect(!FileManager.default.fileExists(atPath: dir + "/C.gguf") && !FileManager.default.fileExists(atPath: dir + "/C.gguf.partial"), "nothing kept")
    }),
    ("hub: gated models need a token, which is sent only when asked for", {
        let data = randomBytes(100, seed: 9)
        let hub = try FakeHub(files: ["gated/Locked-GGUF/L.gguf": data, "o/Open/O.gguf": data])
        defer { hub.server.stop() }
        let gated = [HubFile(path: "L.gguf", size: 100, sha256: nil)]
        do { _ = try await Hub.download(repo: "gated/Locked-GGUF", files: gated, to: tempDir(), base: hub.base, token: nil); expect(false, "no token") }
        catch let e as HubError { expectEqual(e, .needsAccess("gated/Locked-GGUF")) }
        let dir = tempDir()
        _ = try await Hub.download(repo: "gated/Locked-GGUF", files: gated, to: dir, base: hub.base, token: "secret")
        expectEqual(FileManager.default.contents(atPath: dir + "/L.gguf"), data)
        // Public files never carry the token.
        _ = try await Hub.download(repo: "o/Open", files: [HubFile(path: "O.gguf", size: 100)], to: tempDir(), base: hub.base, token: "secret")
        expect(hub.requests.get().filter { $0.contains("O.gguf") }.allSatisfy { $0.hasSuffix("auth=false") }, "\(hub.requests.get())")
        expectEqual(Hub.storedToken(environment: ["HF_TOKEN": "x"], home: tempDir()), "x")
        expectEqual(Hub.storedToken(environment: [:], home: tempDir()), nil)
    }),
    ("api: hub choices with fit, and a download job that adds the model", {
        let hub = try FakeHub(files: ["o/Tiny-GGUF/Tiny-Q4_K_M.gguf": GGUFBytes.model()])
        defer { hub.server.stop() }
        let own = tempDir()
        let dir = URL(fileURLWithPath: tempDir())
        let service = try GhostService(stateDirectory: dir, adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                       roots: ScanRoots(ghostStateModels: own), healthInterval: 0.1, hubBase: hub.base)
        let server = HTTPServer(port: 0) { await service.handle($0) }
        let port = Int(try server.start())
        defer { server.stop() }
        let client = GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: await service.authToken())
        expectEqual(try await client.hubSearch("tiny").first?.id, "o/Tiny-GGUF")
        let choices = try await client.hubVariants(repo: "o/Tiny-GGUF")
        expectEqual(choices.first?.variant.name, "Tiny-Q4_K_M")
        // The verdict depends on this machine's free memory (CI machines have little), so check
        // the estimate is attached and sized from the download; verdicts have their own check.
        expectEqual(choices.first?.fit.weightsBytes, choices.first?.variant.totalBytes)
        expect(!(choices.first?.fit.message ?? "").isEmpty, "fit message")
        expectEqual(choices.first?.downloaded, false)
        let job = try await client.hubDownload(repo: "o/Tiny-GGUF", variant: "Tiny-Q4_K_M")
        let done = try await client.job(job.id, wait: true)
        expectEqual(done.status, .done)
        expectEqual(done.progress, 1)
        expect(FileManager.default.fileExists(atPath: own + "/o/Tiny-GGUF/Tiny-Q4_K_M.gguf"), "in ~/.ghoststate/models/OWNER/REPO")
        let listed = try await client.models()
        expect(listed.contains { $0.name == "Tiny-Q4_K_M" && $0.engines == ["fa"] }, "listed and runnable")
        expectEqual(try await client.hubVariants(repo: "o/Tiny-GGUF").first?.downloaded, true)
        do { _ = try await client.hubVariants(repo: "../etc"); expect(false, "bad repo accepted") } catch {}
    }),
    ("api: downloads queue one at a time, can be cancelled, and can start the model when done", {
        let hub = try FakeHub(files: ["o/A-GGUF/A-Q4_K_M.gguf": GGUFBytes.model(), "o/B-GGUF/B-Q4_K_M.gguf": GGUFBytes.model(),
                                      "o/C-GGUF/C-Q4_K_M.gguf": GGUFBytes.model()],
                              slow: ["o/A-GGUF/A-Q4_K_M.gguf"])
        defer { hub.server.stop() }
        let own = tempDir()
        let service = try GhostService(stateDirectory: URL(fileURLWithPath: tempDir()), adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                       roots: ScanRoots(ghostStateModels: own), healthInterval: 0.1, hubBase: hub.base)
        let server = HTTPServer(port: 0) { await service.handle($0) }
        let port = Int(try server.start())
        defer { server.stop() }
        let client = GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: await service.authToken())
        let a = try await client.hubDownload(repo: "o/A-GGUF", variant: "A-Q4_K_M")
        try await Task.sleep(nanoseconds: 200_000_000)
        let b = try await client.hubDownload(repo: "o/B-GGUF", variant: "B-Q4_K_M")     // queued, not refused
        try await Task.sleep(nanoseconds: 300_000_000)
        expectEqual(try await client.job(b.id).waiting, true)
        do { _ = try await client.hubDownload(repo: "o/B-GGUF", variant: "B-Q4_K_M"); expect(false, "duplicate accepted") } catch {}
        try await client.cancel(jobID: b.id)
        let cancelled = try await client.job(b.id, wait: true)
        expectEqual(cancelled.status, .failed)
        expectEqual(cancelled.error, "Cancelled")
        expectEqual(try await client.job(a.id, wait: true).status, .done)
        let c = try await client.hubDownload(repo: "o/C-GGUF", variant: "C-Q4_K_M", startWhenDone: true)
        let cDone = try await client.job(c.id, wait: true)
        expectEqual(cDone.status, .done)
        expectEqual(cDone.result?["started"], "C-Q4_K_M")
        expectEqual(await service.engines.currentRuns().map(\.modelName), ["C-Q4_K_M"])
        for r in await service.engines.currentRuns() { _ = try? await service.engines.stop(engineID: r.engineID) }
    }),
    ("api: queued downloads can be reordered, paused and resumed", {
        let names = ["A", "B", "C", "D"]
        var files: [String: Data] = [:]
        for n in names { files["o/\(n)-GGUF/\(n)-Q4_K_M.gguf"] = GGUFBytes.model() }
        files["o/E-GGUF/E-Q4_K_M.gguf"] = GGUFBytes.model()
        let hub = try FakeHub(files: files, slow: ["o/A-GGUF/A-Q4_K_M.gguf", "o/E-GGUF/E-Q4_K_M.gguf"])
        defer { hub.server.stop() }
        let own = tempDir()
        let service = try GhostService(stateDirectory: URL(fileURLWithPath: tempDir()), adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                       roots: ScanRoots(ghostStateModels: own), healthInterval: 0.1, hubBase: hub.base)
        let server = HTTPServer(port: 0) { await service.handle($0) }
        let port = Int(try server.start())
        defer { server.stop() }
        let client = GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: await service.authToken())
        var ids: [String: String] = [:]
        for n in names {
            ids[n] = try await client.hubDownload(repo: "o/\(n)-GGUF", variant: "\(n)-Q4_K_M").id
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        expectEqual(try await client.job(ids["A"]!).position, 0)
        expectEqual(try await client.job(ids["D"]!).position, 3)
        try await client.moveDownload(ids["D"]!, to: 0)          // asks for the front; lands just after the running one
        try await client.pauseDownload(ids["C"]!)
        expectEqual(try await client.job(ids["D"]!).position, 1)
        expectEqual(try await client.job(ids["C"]!).paused, true)
        do { try await client.moveDownload(ids["A"]!, to: 3); expect(false, "running download moved") } catch {}
        let d = try await client.job(ids["D"]!, wait: true), b = try await client.job(ids["B"]!, wait: true)
        expect(d.finished! <= b.finished!, "D went before B")
        let c = try await client.job(ids["C"]!)
        expectEqual(c.status, .running); expectEqual(c.waiting, true)   // paused: skipped, still queued
        try await client.resumeDownload(ids["C"]!)
        expectEqual(try await client.job(ids["C"]!, wait: true).status, .done)
        // Pausing the one downloading now stops the transfer; resuming finishes it from what arrived.
        let e = try await client.hubDownload(repo: "o/E-GGUF", variant: "E-Q4_K_M")
        try await Task.sleep(nanoseconds: 400_000_000)
        try await client.pauseDownload(e.id)
        try await Task.sleep(nanoseconds: 1_800_000_000)
        let paused = try await client.job(e.id)
        expectEqual(paused.status, .running); expectEqual(paused.paused, true); expectEqual(paused.waiting, true)
        expect(!FileManager.default.fileExists(atPath: own + "/o/E-GGUF/E-Q4_K_M.gguf"), "not finished while paused")
        try await client.resumeDownload(e.id)
        expectEqual(try await client.job(e.id, wait: true).status, .done)
        expect(FileManager.default.fileExists(atPath: own + "/o/E-GGUF/E-Q4_K_M.gguf"), "finished after resume")
    }),
    ("hub: an MLX repository is one download, and lands as a model folder MLX runs", {
        let files: [String: Data] = ["o/Tiny-MLX-4bit/config.json": Data(#"{"model_type":"qwen3","num_hidden_layers":2}"#.utf8),
                                     "o/Tiny-MLX-4bit/model.safetensors": randomBytes(4000, seed: 11),
                                     "o/Tiny-MLX-4bit/tokenizer.json": Data("{}".utf8),
                                     "o/Tiny-MLX-4bit/.gitattributes": Data("x".utf8),
                                     "o/Tiny-MLX-4bit/sample.png": randomBytes(50, seed: 12)]
        let hub = try FakeHub(files: files)
        defer { hub.server.stop() }
        let listed = try await Hub.files(repo: "o/Tiny-MLX-4bit", base: hub.base)
        let v = Hub.variants(from: listed, repo: "o/Tiny-MLX-4bit")
        expectEqual(v.count, 1)
        expectEqual(v.first?.format, "mlx")
        expectEqual(v.first?.name, "Tiny-MLX-4bit")
        expectEqual(v.first?.quant, "4-bit")
        expectEqual(v.first?.files.map(\.path), ["config.json", "model.safetensors", "tokenizer.json"])   // no images, no .gitattributes
        let own = tempDir()
        let service = try GhostService(stateDirectory: URL(fileURLWithPath: tempDir()), adapters: [MLXAdapter()],
                                       roots: ScanRoots(ghostStateModels: own), healthInterval: 0.1, hubBase: hub.base)
        let server = HTTPServer(port: 0) { await service.handle($0) }
        let port = Int(try server.start())
        defer { server.stop() }
        let client = GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: await service.authToken())
        let choices = try await client.hubVariants(repo: "o/Tiny-MLX-4bit")
        expectEqual(choices.first?.variant.format, "mlx")
        let job = try await client.hubDownload(repo: "o/Tiny-MLX-4bit", variant: "Tiny-MLX-4bit")
        expectEqual(try await client.job(job.id, wait: true).status, .done)
        let model = try await client.models().first { $0.name == "o/Tiny-MLX-4bit" }
        expectEqual(model?.format, .safetensors)
        expectEqual(model?.path, own + "/o/Tiny-MLX-4bit")
        if let m = model, case .compatible = MLXAdapter().compatibility(with: m) {} else { expect(false, "MLX can run the folder") }
        expectEqual(try await client.hubVariants(repo: "o/Tiny-MLX-4bit").first?.downloaded, true)
    }),
    ("hub: facts from names, README summaries, recommended quantization", {
        let f = HubModel(id: "unsloth/Qwen3-Coder-30B-A3B-Instruct-GGUF", tags: ["gguf"]).facts
        expectEqual(f.billions, 30); expectEqual(f.activeBillions, 3); expectEqual(f.publisher, "unsloth")
        expectEqual(f.capabilities, [.coding])
        expectEqual(HubFacts.parameters(in: "gemma-3-270m-it").0, 0.27)
        expectEqual(HubFacts.parameters(in: "Mixtral-8x7B-v0.1").0, 56)
        expectEqual(HubFacts.parameters(in: "Llama-3.1-8B-Instruct").0, 8)
        expectEqual(HubModel(id: "x/Qwen2.5-VL-7B-Instruct-GGUF", pipelineTag: "image-text-to-text").facts.capabilities, [.vision])
        expectEqual(HubModel(id: "x/DeepSeek-R1-Distill-Qwen-14B-GGUF").facts.capabilities, [.reasoning])
        expectEqual(f.likelyFits(memoryBytes: 36 << 30), true)
        expectEqual(HubModel(id: "x/Big-235B-A22B").facts.likelyFits(memoryBytes: 36 << 30), false)
        let md = "---\nlicense: mit\n---\n# Title\n\n![badge](x.png)\n\nThis model is a **small** coder tuned from [Qwen](https://q) for fast local use on laptops.\n\n## Usage\n\n```\nrun it\n```\n"
        expectEqual(Hub.summary(of: md), "This model is a small coder tuned from Qwen for fast local use on laptops.")
        let flito = "---\nlicense: x\n---\n\n# FLiTo\n\n[Paper](https://arxiv.org) <!-- TODO(release): arXiv URL --> ·\n[Project page](https://p) ·\n[Code](https://c)\n\nFLiTo is a fast one-step image-to-3D model that runs on a MacBook in seconds.\n"
        expectEqual(Hub.summary(of: flito), "FLiTo is a fast one-step image-to-3D model that runs on a MacBook in seconds.")
        func choice(_ name: String, _ quant: String, _ gb: Int64, _ v: FitEstimate.Verdict) -> HubChoice {
            var fit = FitEstimate.estimate(model: ModelRecord(id: "h", name: name, path: "", sizeBytes: gb << 30, format: .gguf, quant: quant,
                                                              source: "", sourceKind: .local, engines: [], notes: "", kind: .text),
                                           contextTokens: 4096, memory: SystemStats.memory(), freedByStopping: 0)
            fit.verdict = v
            return HubChoice(variant: HubVariant(name: name, quant: quant, files: [HubFile(path: name + ".gguf", size: gb << 30)]), fit: fit, downloaded: false)
        }
        expectEqual(Hub.recommended([choice("Q3", "Q3_K_M", 3, .fits), choice("Q4", "Q4_K_M", 4, .fits), choice("Q8", "Q8_0", 8, .fits)]), "Q4")
        expectEqual(Hub.recommended([choice("Q3", "Q3_K_M", 3, .fits), choice("Q4", "Q4_K_M", 4, .tight), choice("F16", "F16", 16, .tooBig)]), "Q3")
        expectEqual(Hub.recommended([choice("Q4", "Q4_K_M", 4, .tight), choice("Q8", "Q8_0", 8, .tooBig)]), "Q4")
        expectEqual(Hub.recommended([choice("Q8", "Q8_0", 8, .tooBig)]), nil)
    }),
    ("updates: versions compare numerically, pre-releases sort lower", {
        expect(UpdateCheck.isNewer("v0.10.0", than: "0.9.1"), "0.10 > 0.9")
        expect(UpdateCheck.isNewer("0.1.0", than: "0.1.0-dev"), "release > dev")
        expect(!UpdateCheck.isNewer("0.1.0-dev", than: "0.1.0"), "dev < release")
        expect(!UpdateCheck.isNewer("v0.1.0", than: "0.1.0"), "same")
        expect(UpdateCheck.isNewer("1.0", than: "0.99.99"), "major")
    }),
] }

/// A small valid GGUF model file, as bytes.
enum GGUFBytes {
    static func model() -> Data {
        let path = tempDir() + "/m.gguf"
        writeTensorGGUF(path, arch: "llama", vocab: 10, tensors: [("w", randomBytes(64, seed: 1))])
        return FileManager.default.contents(atPath: path)!
    }
}
