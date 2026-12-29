import Foundation
import GhostCore

func makeWave4Checks() -> [Check] { [
    ("duplicates: identical files in different places, not links, the one in use kept", {
        let t = tempDir()
        let a = randomBytes(40_000, seed: 3), b = randomBytes(40_000, seed: 4)
        for (path, data) in [(t + "/hf/M-Q4_K_M.gguf", a), (t + "/lms/M-Q4_K_M.gguf", a), (t + "/own/M-Q4_K_M.gguf", a),
                             (t + "/other/N-Q4_K_M.gguf", b)] {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: path, contents: data)
        }
        try FileManager.default.createDirectory(atPath: t + "/links", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: t + "/links/M-Q4_K_M.gguf", withDestinationPath: t + "/hf/M-Q4_K_M.gguf")
        try FileManager.default.linkItem(atPath: t + "/lms/M-Q4_K_M.gguf", toPath: t + "/links/hard.gguf")
        func rec(_ id: String, _ path: String) -> ModelRecord {
            ModelRecord(id: id, name: "M", path: path, sizeBytes: 40_000, format: .gguf, quant: "Q4_K_M", source: "", sourceKind: .local,
                        engines: [], notes: "", kind: .text)
        }
        let models = [rec("hf", t + "/hf/M-Q4_K_M.gguf"), rec("lms", t + "/lms/M-Q4_K_M.gguf"), rec("own", t + "/own/M-Q4_K_M.gguf"),
                      rec("sym", t + "/links/M-Q4_K_M.gguf"), rec("hard", t + "/links/hard.gguf"), rec("n", t + "/other/N-Q4_K_M.gguf")]
        let groups = Duplicates.find(models, inUse: ["lms"], ownFolder: t + "/own", minBytes: 1000)
        expectEqual(groups.count, 1)
        expectEqual(groups.first?.modelIDs.count, 3)                // links are one copy each, not more
        expectEqual(groups.first?.modelIDs.first, "lms")            // in use: kept
        expectEqual(groups.first?.modelIDs.dropFirst().first, "own") // then Ghost State's own folder
        expectEqual(groups.first?.reclaimableBytes, 80_000)
        expectEqual(Duplicates.find(models, minBytes: 1_000_000).count, 0)
    }),
    ("fit: a measured run replaces the formula, adjusted for context", {
        let m = ModelRecord(id: "m", name: "M", path: "", sizeBytes: 10 << 30, format: .gguf, quant: "Q4_K_M", source: "", sourceKind: .local,
                            engines: [], notes: "", kind: .text)
        let mem = MemoryInfo(totalBytes: 36 << 30, availableBytes: 30 << 30)
        let plain = FitEstimate.estimate(model: m, contextTokens: 16384, memory: mem, freedByStopping: 0, measured: [])
        let measured = FitEstimate.estimate(model: m, contextTokens: 16384, memory: mem, freedByStopping: 0,
                                            measured: [MemoryMeasurement(modelID: "m", engineID: "e", contextTokens: 16384, bytes: 12 << 30, date: Date())], engineID: "e")
        expectEqual(plain.totalBytes == measured.totalBytes, false)
        expectEqual(measured.totalBytes, 12 << 30)
        expect(measured.message.hasPrefix("Used 12.0 GB"), measured.message)
        let bigger = FitEstimate.estimate(model: m, contextTokens: 32768, memory: mem, freedByStopping: 0,
                                          measured: [MemoryMeasurement(modelID: "m", engineID: "e", contextTokens: 16384, bytes: 12 << 30, date: Date())], engineID: "e")
        expectEqual(bigger.totalBytes, (12 << 30) + Int64(16384) * 128 * 1024)   // unknown layout: the rough per-token figure
        // Measured above the formula, with little free: too big for now.
        let tooBig = FitEstimate.estimate(model: m, contextTokens: 16384, memory: MemoryInfo(totalBytes: 36 << 30, availableBytes: 10 << 30),
                                          freedByStopping: 0,
                                          measured: [MemoryMeasurement(modelID: "m", engineID: "e", contextTokens: 16384, bytes: 19 << 30, date: Date())], engineID: "e")
        expectEqual(tooBig.verdict, .tooBig)
        expect(tooBig.message.hasPrefix("Used 19.0 GB"), tooBig.message)
    }),
] }

func makeLinkChecks() -> [Check] { [
    ("discover: pasted links and owner/name open a repository; other formats say why they can't run", {
        expectEqual(HubModel.repo(fromInput: "https://huggingface.co/apple/FLiTo"), "apple/FLiTo")
        expectEqual(HubModel.repo(fromInput: "  huggingface.co/unsloth/Qwen3-0.6B-GGUF/tree/main  "), "unsloth/Qwen3-0.6B-GGUF")
        expectEqual(HubModel.repo(fromInput: "https://hf.co/Qwen/Qwen3-8B?library=gguf"), "Qwen/Qwen3-8B")
        expectEqual(HubModel.repo(fromInput: "apple/FLiTo"), "apple/FLiTo")
        expectEqual(HubModel.repo(fromInput: "https://huggingface.co/datasets/allenai/objaverse"), nil)
        expectEqual(HubModel.repo(fromInput: "qwen3 coder"), nil)
        expectEqual(HubModel.repo(fromInput: "https://example.com/a/b"), nil)
        var flito = HubModel(id: "apple/FLiTo", pipelineTag: "image-to-3d", tags: ["ml-flito", "mlx", "3d"]); flito.libraryName = "ml-flito"
        guard case .no(let why) = flito.runnable else { expect(false, "FLiTo should not be runnable"); return }
        expect(why.hasPrefix("This is an image to 3D model for the ml-flito library."), why)
        var mlx = HubModel(id: "mlx-community/Qwen3-8B-4bit", pipelineTag: "text-generation", tags: ["mlx"]); mlx.libraryName = "mlx"
        expectEqual(mlx.runnable, .mlx)
        var trellis = HubModel(id: "x/Qwen-LookAtMyQuant", pipelineTag: "text-generation", tags: ["mlx"]); trellis.libraryName = "trellis"
        if case .no = trellis.runnable {} else { expect(false, "another tool's MLX-tagged files are not runnable") }
        expectEqual(HubModel(id: "x/y-GGUF", tags: ["gguf"]).runnable, .gguf)
    }),
    ("engine choice: saved, else fastest measured, else Splash, else the first", {
        let m = ModelRecord(id: "m", name: "M", path: "/m.gguf", sizeBytes: 1, format: .gguf, quant: "", source: "", sourceKind: .local,
                            engines: ["llamacpp", "splash"], notes: "", kind: .text)
        expectEqual(EngineChoice.preferred(for: m, saved: nil, benchmarks: []), "splash")
        let b = [BenchmarkResult(engineID: "llamacpp", modelID: "m", tokensPerSecond: 85, tokens: 1, seconds: 1, date: Date()),
                 BenchmarkResult(engineID: "splash", modelID: "m", tokensPerSecond: 60, tokens: 1, seconds: 1, date: Date())]
        expectEqual(EngineChoice.preferred(for: m, saved: nil, benchmarks: b), "llamacpp")          // measured faster wins
        expectEqual(EngineChoice.preferred(for: m, saved: ["m": "splash"], benchmarks: b), "splash")  // the person's choice wins
        expectEqual(EngineChoice.preferred(for: m, saved: ["m": "mlx"], benchmarks: []), "splash")     // a choice that cannot run it is ignored
        var mlxFolder = m; mlxFolder.format = .safetensors; mlxFolder.engines = ["splash", "mlx"]
        expectEqual(EngineChoice.preferred(for: mlxFolder, saved: nil, benchmarks: []), "mlx")
        var named = m; named.name = "mlx-community/Qwen3-0.6B-4bit"
        expectEqual(SplashAdapter().servedModelName(for: named), "local/mlx-community-qwen3-0.6b-4bit")
        var plain = m; plain.engines = ["llamacpp", "lmstudio"]
        expectEqual(EngineChoice.preferred(for: plain, saved: nil, benchmarks: []), "llamacpp")
    }),
    ("opencode: adds Ghost State as a provider, keeps the rest, updates, removes, leaves commented files alone", {
        let home = tempDir()
        let oc = OpenCodeConfig(home: home)
        expectEqual(oc.status(), .absent)
        try oc.add(models: ["A", "B"], port: 47821, contextTokens: 32768)
        expectEqual(oc.status(), .added(models: ["A", "B"]))
        // Someone else's settings are kept.
        try Data(#"{"model":"anthropic/x","theme":"dark","provider":{"other":{"name":"Other"}}}"#.utf8).write(to: oc.url)
        expectEqual(oc.status(), .notAdded)
        try oc.add(models: ["A", "B", "C"], port: 47821, contextTokens: 16384)
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: oc.url))
        expectEqual(json["model"], "anthropic/x")
        expectEqual(json["theme"], "dark")
        expectEqual(json["provider"]?["other"]?["name"], "Other")
        expectEqual(json["provider"]?["ghoststate"]?["options"]?["baseURL"], "http://127.0.0.1:47821/v1")
        expectEqual(json["provider"]?["ghoststate"]?["models"]?["C"]?["limit"]?["context"], 16384)
        expect(FileManager.default.fileExists(atPath: oc.url.path + ".ghoststate-backup"), "backup of the original")
        try oc.remove()
        let after = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: oc.url))
        expectEqual(after["provider"]?["ghoststate"], nil)
        expectEqual(after["provider"]?["other"]?["name"], "Other")
        // A file with comments is not rewritten.
        try Data("// mine\n{\"model\": \"x\"}".utf8).write(to: oc.url)
        if case .unreadable = oc.status() {} else { expect(false, "comments not detected") }
        do { try oc.add(models: ["A"], port: 47821, contextTokens: 32768); expect(false, "commented file rewritten") } catch {}
        expectEqual(String(decoding: try Data(contentsOf: oc.url), as: UTF8.self), "// mine\n{\"model\": \"x\"}")
    }),
    ("start preview: speed measured, observed, or estimated from this Mac's other models", {
        func model(_ id: String, _ params: String, _ gb: Double) -> ModelRecord {
            ModelRecord(id: id, name: id, path: "/m/\(id).gguf", sizeBytes: Int64(gb * 1e9), format: .gguf, quant: "Q4_K_M",
                        source: "", sourceKind: .local, engines: ["llamacpp"], notes: "", kind: .text, parameters: params)
        }
        let dense = model("dense8", "8B", 5), moe = model("moe30", "30B-A3B", 18), fresh = model("new", "4B", 2.5)
        expectEqual(SpeedEstimate.activeBytes(moe), Int64(18e9 * 3 / 30))
        let bench = [BenchmarkResult(engineID: "llamacpp", modelID: "dense8", tokensPerSecond: 40, tokens: 400, seconds: 10, date: Date()),
                     BenchmarkResult(engineID: "splash", modelID: "moe30", tokensPerSecond: 999, tokens: 400, seconds: 1, date: Date())]
        let measured = SpeedEstimate.estimate(model: dense, engineID: "llamacpp", models: [dense, moe, fresh], benchmarks: bench, requests: [])
        expectEqual(measured?.source, .measured); expectEqual(measured?.low, 40)
        // 40 tok/s × 5 GB = 200 GB/s here; a 2.5 GB model: about 80 tok/s. Splash's speculative figure is ignored.
        let est = SpeedEstimate.estimate(model: fresh, engineID: "llamacpp", models: [dense, moe, fresh], benchmarks: bench, requests: [])
        expectEqual(est?.source, .estimated)
        expect((est?.low ?? 0) < 80 && (est?.high ?? 0) > 80, "\(String(describing: est))")
        expectEqual(SpeedEstimate.estimate(model: fresh, engineID: "splash", models: [dense, fresh], benchmarks: bench, requests: []), nil)
        let reqs = (0..<4).map { i in RequestRecord(time: Date(), model: "new", engine: "llamacpp", tool: "t", api: "openai", promptTokens: 1,
                                                     completionTokens: 101, seconds: 2, timeToFirstToken: 1, status: 200) }
        expectEqual(SpeedEstimate.estimate(model: fresh, engineID: "llamacpp", models: [fresh], benchmarks: [], requests: reqs)?.source, .observed)
    }),
    ("app memory: grouped by app bundle, categorised, and what to suggest quitting", {
        expectEqual(AppMemory.outerBundle(of: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"),
                    "/Applications/Google Chrome.app")
        expectEqual(AppMemory.outerBundle(of: "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"), nil)
        expectEqual(AppMemory.outerBundle(of: "/usr/libexec/trustd"), nil)
        // Root processes (lsiagentd, WindowServer, security agents) cannot be read directly: their
        // figures come from `top`, which runs as root, and they are named under background processes.
        let others = AppMemory.parseTop("""
        Processes: 845 total
        PID    MEM
        543    2334M
        417    1621M+
        8134   634M-
        93     12K
        77     1.5G
        """)
        expectEqual(others[543], 2334 << 20); expectEqual(others[417], 1621 << 20); expectEqual(others[8134], 634 << 20)
        expectEqual(others[93], 12 << 10); expectEqual(others[77], 3 << 29)
        let snap = AppMemory.snapshot(otherUsers: [1: 900 << 20])            // launchd: root, unreadable to us
        let launchd = snap.first { $0.name == "launchd" }
        expectEqual(launchd?.bytes, 900 << 20); expectEqual(launchd?.category, .background)
        expectEqual(AppMemory.biggestBackground(snap, limit: 1).first?.name, snap.filter { $0.category == .background }.first?.name)
        // Overview's "macOS and apps": macOS itself is the wired memory a running model's pinned weights do not account for.
        let gib: UInt64 = 1 << 30
        let idleMac = MemoryInfo(totalBytes: 36 * gib, availableBytes: 12 * gib, wiredBytes: 6 * gib)
        expectEqual(idleMac.systemSplit(systemBytes: 24 * gib, modelWeightsBytes: 0).macOS, 6 * gib)
        expectEqual(idleMac.systemSplit(systemBytes: 24 * gib, modelWeightsBytes: 0).apps, 18 * gib)
        let loaded = MemoryInfo(totalBytes: 36 * gib, availableBytes: 2 * gib, wiredBytes: 26 * gib)
        expectEqual(loaded.systemSplit(systemBytes: 14 * gib, modelWeightsBytes: 20 * gib).macOS, 6 * gib)
        expectEqual(loaded.systemSplit(systemBytes: 4 * gib, modelWeightsBytes: 20 * gib).macOS, 4 * gib)   // never more than the column
        expectEqual(AppMemory.category(bundleID: "com.microsoft.Word", declared: nil, path: "/Applications/Microsoft Word.app"), .office)
        expectEqual(AppMemory.category(bundleID: "com.google.Chrome", declared: "public.app-category.productivity", path: "/x"), .browsers)
        expectEqual(AppMemory.category(bundleID: "x.y", declared: "public.app-category.developer-tools", path: "/x"), .developer)
        let live = AppMemory.snapshot()
        expect(!live.isEmpty && zip(live, live.dropFirst()).allSatisfy { $0.bytes >= $1.bytes }, "live snapshot, biggest first")
        func app(_ id: String, _ gb: Double) -> AppUsage {
            AppUsage(name: id, bundleID: id, bundlePath: "/Applications/\(id).app", category: .other, bytes: UInt64(gb * 1_073_741_824), processCount: 1, mainPID: 1)
        }
        let now = Date()
        let c: [QuitAdvice.Candidate] = [
            .init(app: app("chrome", 6), lastActive: now.addingTimeInterval(-60)),      // used a minute ago: kept
            .init(app: app("word", 2), lastActive: now.addingTimeInterval(-3600)),
            .init(app: app("teams", 1.5), lastActive: nil),
            .init(app: app("slack", 1), lastActive: nil),
            .init(app: app("tiny", 0.1), lastActive: nil),                               // too small to matter
            .init(app: app("terminal", 3), lastActive: nil),                             // in front
            .init(app: app("notes", 2.5), lastActive: nil),                              // the person keeps it
        ]
        expectEqual(QuitAdvice.suggest(c, frontmost: "terminal", keep: ["notes"], now: now).map(\.name), ["word", "teams", "slack"])
        // Just enough to cover 2.5 GB at 80%: Word (1.6) + Teams (1.2).
        expectEqual(QuitAdvice.suggest(c, frontmost: "terminal", keep: ["notes"], need: UInt64(2.5 * 1_073_741_824), share: 0.8, now: now).map(\.name), ["word", "teams"])
        // Figures that add up to more than is in use are scaled down, within limits.
        let mem = MemoryInfo(totalBytes: 36 << 30, availableBytes: 12 << 30, wiredBytes: 4 << 30)
        expectEqual(QuitAdvice.reclaimShare(memory: mem, apps: [app("a", 40)]), 0.5)
        expectEqual(QuitAdvice.reclaimShare(memory: mem, apps: [app("a", 4)]), 0.85)
    }),
    ("errors: engine logs become plain advice; Hugging Face statuses are explained", {
        expect(EngineError.hint(log: "ggml_metal: failed to allocate buffer of size 4.2 GB")?.hasPrefix("Not enough memory") == true, "memory")
        expect(EngineError.hint(log: "error: unknown model architecture: 'qwen9'")?.contains("architecture") == true, "architecture")
        let proj = "E mtmd_init_from_file: error: load_hparams: unknown projector type: muse-glimmer-1.5\nE srv server_run_i: exiting due to model loading error"
        expect(EngineError.hint(log: proj, engine: "llama.cpp")?.contains("vision") == true, "projector")
        expectEqual(EngineError.keyLine(log: proj)?.contains("unknown projector type"), true)
        let pe = EngineError.exitedDuringStartup(engine: "llama.cpp", code: 1, log: proj).localizedDescription
        expect(pe.contains("exited during startup (code 1).") && pe.contains("Its error: E mtmd_init"), "context: \(pe)")
        expectEqual(EngineError.reason(log: proj), .visionPartUnsupported)
        expectEqual(EngineError.reason(log: "unknown model architecture: 'x'"), .engineTooOld)
        expectEqual(EngineError.reason(log: "out of memory"), .outOfMemory)
        expect(FailureReason.visionPartUnsupported.offersVisionOff && FailureReason.visionPartUnsupported.offersEngineUpdate, "vision: both fixes")
        expect(!FailureReason.engineTooOld.offersVisionOff && FailureReason.engineTooOld.offersEngineUpdate, "architecture: update only")
        expect(!FailureReason.outOfMemory.offersEngineUpdate && !FailureReason.outOfMemory.offersVisionOff, "memory: neither")
        expectEqual(EngineError.hint(log: "all fine"), nil)
        let e = EngineError.exitedDuringStartup(engine: "llama.cpp", code: 1, log: "out of memory")
        expect(e.localizedDescription.hasPrefix("Not enough memory"), "advice first: \(e.localizedDescription)")
        expect(HubError.http(429, "/x").localizedDescription.contains("limiting"), "429")
        expect(HubError.http(0, "/x").localizedDescription.contains("internet"), "offline")
    }),
    ("engine versions: the helper's payload decodes the way the app reads it", {
        let json = """
        {"versions":[{"checked":"2026-12-19T19:12:29.748Z","engine_id":"llamacpp","installed":"1.2.0","latest":"1.2.0","method":"homebrew","update_available":false},
        {"checked":"2026-12-19T19:12:29.685Z","engine_id":"lmstudio","method":"self","note":"LM Studio updates itself.","update_available":false}]}
        """
        struct Body: Decodable { var versions: [EngineVersion] }
        let body = try? GhostJSON.decoder().decode(Body.self, from: Data(json.utf8))
        expectEqual(body?.versions.map(\.engineID), ["llamacpp", "lmstudio"])
        expectEqual(body?.versions.first?.installed, "1.2.0")
    }),
    ("jobs: a failed start carries why, which engine and which model; other failures carry nothing", {
        let jobs = JobManager()
        let log = "E mtmd_init_from_file: error: load_hparams: unknown projector type: muse-glimmer-1.5"
        let failing = try await jobs.submit(kind: "start", label: "Start M on llama.cpp") {
            throw StartFailure(underlying: .exitedDuringStartup(engine: "llama.cpp", code: 1, log: log), engineID: "llamacpp", modelID: "m1")
        }
        let done = await jobs.wait(for: failing.id)
        expectEqual(done?.failure?.reason, .visionPartUnsupported)
        expectEqual(done?.failure?.engineID, "llamacpp")
        expectEqual(done?.failure?.modelID, "m1")
        expect(done?.error?.contains("exited during startup") == true, "the message is the engine's own")
        let plain = try await jobs.submit(kind: "start", label: "Start M") { throw EngineError.requestFailed("nope") }
        let plainDone = await jobs.wait(for: plain.id)
        expect(plainDone?.failure == nil, "no reason for an unrelated failure")
        let fine = try await jobs.submit(kind: "start", label: "Start M") { ["ok": true] }
        let fineDone = await jobs.wait(for: fine.id)
        expect(fineDone?.failure == nil, "a job that worked has none")
    }),
    ("jobs: a failed start through the service reaches the client with its reason, engine and model", {
        try await RouterHarness.with(fakeArguments: ["--fail-at-start", "--fail-message", "unknown projector type: muse-glimmer-9"]) { r in
            let models = try await r.h.client.models()
            guard let model = models.first(where: { $0.name == "Tiny-Q4_K_M" }) else { expect(false, "no Tiny model"); return }
            let started = try await r.h.client.start(engineID: "fa", modelID: model.id)
            let done = try await r.h.client.job(started.id, wait: true)
            expectEqual(done.status, .failed)
            expectEqual(done.failure?.reason, .visionPartUnsupported)
            expectEqual(done.failure?.engineID, "fa")
            expectEqual(done.failure?.modelID, model.id)
            expect(done.error?.contains("cannot read this model's vision") == true, done.error ?? "nil")
        }
    }),
    ("router: a model whose picture part the engine can't read starts without it for a tool, and says why when started by hand", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort(), picturesFail: true)])
        defer { h.server.stop() }
        guard let model = try await h.client.models().first(where: { $0.name == "Tiny-Q4_K_M" }) else { expect(false, "no Tiny model"); return }
        for _ in 0..<2 {   // the second time it knows
            let run = try await h.service.ensureRunning(model)
            expectEqual(run.modelID, model.id)
            _ = try await h.service.engines.stop(engineID: "fa")
        }
        let failed = try await h.client.state().jobs.filter { $0.status == .failed }
        expect(failed.isEmpty, "no failure shown")
        let byHand = try await h.client.job(try await h.client.start(engineID: "fa", modelID: model.id).id, wait: true)
        expectEqual(byHand.failure?.reason, .visionPartUnsupported)
    }),
    ("requests: a tool that hangs up is cancelled, not failed; an engine error still is", {
        func rec(_ status: Int) -> RequestRecord {
            RequestRecord(time: Date(), model: "m", engine: "e", tool: "OpenCode", api: "openai", promptTokens: nil, completionTokens: nil,
                          seconds: 35, timeToFirstToken: nil, status: status)
        }
        expect(rec(499).cancelledByClient && !rec(499).failed, "499 is a cancel")
        expect(rec(0).failed && rec(500).failed && !rec(200).failed, "errors fail, success does not")
        expect(!rec(200).cancelledByClient, "200 is not a cancel")
    }),
    ("requests: an answer cut off because the window filled is 'context full'; a set max_tokens is not", {
        func run(context: Int?, prompt: Int, completion: Int, finish: String) -> RequestRecord? {
            let box = LockedBox<RequestRecord?>(nil)
            let m = RequestMeter(model: "m", engine: "llamacpp", tool: "OpenCode", api: "openai", contextTokens: context) { box.set($0) }
            m.observe(line: #"data: {"choices":[{"delta":{"content":"a"}}]}"#)
            m.observe(line: #"data: {"choices":[{"delta":{},"finish_reason":"\#(finish)"}],"usage":{"prompt_tokens":\#(prompt),"completion_tokens":\#(completion)}}"#)
            m.finish(status: 200)
            return box.get()
        }
        expectEqual(run(context: 16384, prompt: 15951, completion: 437, finish: "length")?.status, RequestRecord.contextFull)
        expectEqual(run(context: 32768, prompt: 9000, completion: 4096, finish: "length")?.status, 200)   // hit max_tokens, window not full
        expectEqual(run(context: nil, prompt: 15951, completion: 437, finish: "length")?.status, 200)     // window unknown: not claimed
        expectEqual(run(context: 16384, prompt: 15951, completion: 400, finish: "stop")?.status, 200)     // finished by itself
        expect(run(context: 16384, prompt: 15951, completion: 437, finish: "length")?.failed == true, "context full is a problem")
    }),
    ("muse inference: serves the .pte folder for what is wanted; refuses models without one; installs with uv", {
        let dir = tempDir()
        let text = dir + "/models--meta-models--Muse-Glimmer-1.5-30B-ExecuTorch/snapshots/abc/metal-int4-text"
        let vision = dir + "/models--meta-models--Muse-Glimmer-1.5-30B-ExecuTorch/snapshots/abc/metal-int4-text-vision"
        for d in [text, vision] {
            try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: URL(fileURLWithPath: d + "/model.pte"))
        }
        let snapshot = dir + "/models--meta-models--Muse-Glimmer-1.5-30B-ExecuTorch/snapshots/abc"
        let model = ModelRecord(id: "m", name: "meta-models/Muse-Glimmer-1.5-30B-ExecuTorch", path: snapshot, sizeBytes: 1, format: .other,
                                quant: "", source: "", sourceKind: .huggingface, engines: [], notes: "", kind: .text)
        let a = MuseInferenceAdapter()
        expect(a.compatibility(with: model).isCompatible, "a .pte snapshot is compatible")
        let withImages = try a.launchSpec(for: model, port: 8095, options: LaunchOptions(contextTokens: 32768, vision: true))
        expectEqual(withImages.arguments, ["serve", "--model", vision, "--host", "127.0.0.1", "--port", "8095", "--context", "32768"])
        let textOnly = try a.launchSpec(for: model, port: 8095, options: LaunchOptions(vision: false))
        expect(textOnly.arguments.contains(text) && !textOnly.arguments.contains(vision), "vision off serves the text variant")
        var gguf = model; gguf.path = tempDir(); gguf.format = .gguf
        expect(!a.compatibility(with: gguf).isCompatible, "a GGUF is not for Muse Inference")
        expectEqual(a.servedModelName(for: model), "glimmer_1_5")
        expectEqual(a.install?.command ?? [], ["uv", "tool", "install", "muse-inference"])
        expect(EngineManager.standardAdapters().contains { $0.id == "muse" }, "registered")
    }),
    ("muse models: Discover recognises the repo, offers only the Mac variants, and the library finds them downloaded", {
        var repo = HubModel(id: "meta-models/Muse-Glimmer-1.5-30B-ExecuTorch", pipelineTag: "image-text-to-text")
        repo.tags = ["executorch", "muse-inference", "image-text-to-text"]
        expect(repo.runnable == .muse, "tagged executorch + muse-inference")
        var plain = HubModel(id: "x/Other-ExecuTorch", pipelineTag: "image-text-to-text"); plain.tags = ["executorch"]
        expect(plain.runnable != .muse, "executorch alone is not Muse")
        func f(_ p: String, _ n: Int64 = 100) -> HubFile { HubFile(path: p, size: n) }
        let files = [f("README.md"), f("tokenizer.json"), f("cuda-int4-text/model.pte"), f("native-int4/model.ptn"),
                     f("metal-int4-text/model.pte", 9_000), f("metal-int4-text/provenance/provenance.json"),
                     f("metal-int4-text-vision/model.pte", 18_000), f("metal-int4-text-vision/pos_embed.bin", 10)]
        let variants = Hub.variants(from: files, repo: repo.id)
        expectEqual(variants.map(\.name), ["metal-int4-text", "metal-int4-text-vision"])
        expectEqual(variants.last?.files.map(\.path), ["metal-int4-text-vision/model.pte", "metal-int4-text-vision/pos_embed.bin"])
        expectEqual(variants.last?.totalBytes, 18_010)
        expect(variants.last?.label.contains("reads images") == true && variants.first?.label.contains("text only") == true, "labels")
        expectEqual(Hub.localPath("metal-int4-text-vision/model.pte"), "metal-int4-text-vision/model.pte")   // keeps its folder

        let root = tempDir()
        let folder = root + "/meta-models/Muse-Glimmer-1.5-30B-ExecuTorch"
        try FileManager.default.createDirectory(atPath: folder + "/metal-int4-text-vision", withIntermediateDirectories: true)
        try Data(count: 4096).write(to: URL(fileURLWithPath: folder + "/metal-int4-text-vision/model.pte"))
        let found = Registry.scan(ScanRoots(ghostStateModels: root))
        let muse = found.first { $0.name == "meta-models/Muse-Glimmer-1.5-30B-ExecuTorch" }
        expectEqual(muse?.path, folder)
        expectEqual(muse?.kind, .text)
        expectEqual(muse?.format, .other)
        expectEqual(muse.map { MuseInferenceAdapter().compatibility(with: $0).isCompatible }, true)
    }),
    ("discover: each engine declares what it runs, and 'Runs on' comes from that", {
        func runs(_ m: HubModel) -> Set<String> { Set(EngineManager.standardAdapters().filter { $0.runsHubRepo(m) }.map(\.id)) }
        var gguf = HubModel(id: "o/Tiny-GGUF", pipelineTag: "text-generation"); gguf.tags = ["gguf"]
        var mlx = HubModel(id: "mlx-community/Tiny-4bit", pipelineTag: "text-generation"); mlx.libraryName = "mlx"
        var voice = HubModel(id: "mlx-community/Kokoro-82M-bf16", pipelineTag: "text-to-speech"); voice.libraryName = "mlx"
        var muse = HubModel(id: "meta-models/Muse-Glimmer-1.5-30B-ExecuTorch", pipelineTag: "image-text-to-text"); muse.tags = ["executorch", "muse-inference"]
        let nothing = HubModel(id: "o/Diffusion", pipelineTag: "text-to-image")
        expectEqual(runs(gguf), ["llamacpp", "splash", "magnitude"])
        expectEqual(runs(mlx), ["mlx", "omlx", "rapidmlx", "splash"])
        var sees = mlx; sees.tags = ["image-text-to-text"]
        expect(runs(sees).contains("mlx-vlm"), "models with vision")
        expectEqual(runs(voice), ["mlx-audio"])
        expectEqual(runs(muse), ["muse"])
        expectEqual(runs(nothing), [])
    }),
    ("links: ghoststate:// navigates and asks, and rejects anything else", {
        expectEqual(GhostLink(URL(string: "ghoststate://discover?repo=unsloth/Qwen3-0.6B-GGUF")!), .discover(query: nil, repo: "unsloth/Qwen3-0.6B-GGUF"))
        expectEqual(GhostLink(URL(string: "ghoststate://discover?q=qwen3%20coder")!), .discover(query: "qwen3 coder", repo: nil))
        expectEqual(GhostLink(URL(string: "ghoststate://discover?repo=../../etc")!), .discover(query: nil, repo: nil))
        expectEqual(GhostLink(URL(string: "ghoststate://start?model=Tiny-Q4_K_M")!), .start(model: "Tiny-Q4_K_M"))
        expectEqual(GhostLink(URL(string: "ghoststate://start")!), nil)
        expectEqual(GhostLink(URL(string: "ghoststate://Activity")!), .screen("activity"))
        expectEqual(GhostLink(URL(string: "ghoststate://trash?model=x")!), nil)
        expectEqual(GhostLink(URL(string: "https://example.com/discover")!), nil)
    }),
] }

func makeSuiteChecks() -> [Check] { [
    ("coding suite: finds the code, passes good code, fails bad code, and sandboxes it", {
        expectEqual(CodingSuite.code(in: "Here:\n```python\ndef f():\n    return 1\n```\nDone."), "def f():\n    return 1")
        expectEqual(CodingSuite.code(in: "<think>\n```python\nimport os\n```\n</think>\n```py\nx = 2\n```"), "x = 2")   // never code from the reasoning
        expectEqual(CodingSuite.code(in: "```\nx = 3\n"), "x = 3")                                                  // unclosed fence
        let fib = CodingSuite.tasks.first { $0.id == "fib" }!
        let good = "def fib(n):\n    a, b = 0, 1\n    for _ in range(n):\n        a, b = b, a + b\n    return a"
        let (ok, _) = await CodingSuite.check(code: good, tests: fib.tests)
        expect(ok, "correct fib passes")
        let (bad, detail) = await CodingSuite.check(code: "def fib(n):\n    return n", tests: fib.tests)
        expect(!bad && detail.contains("AssertionError"), detail)
        // The sandbox: no writing outside the scratch folder.
        let target = NSHomeDirectory() + "/ghoststate-sandbox-probe-\(UUID().uuidString)"
        let (wrote, _) = await CodingSuite.check(code: "open('\(target)', 'w').write('x')", tests: "")
        expect(!wrote && !FileManager.default.fileExists(atPath: target), "write outside the sandbox was blocked")
        try? FileManager.default.removeItem(atPath: target)
        let (loop, why) = await CodingSuite.check(code: "while True: pass", tests: "")
        expect(!loop && why.contains("15 seconds"), why)
    }),
] }

func makeRecipeChecks() -> [Check] { [
    ("recipes: the example in docs/RECIPES.md is a recipe Ghost State loads, matching the built-in FLiTo", {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let doc = try String(contentsOf: root.appendingPathComponent("docs/RECIPES.md"), encoding: .utf8)
        guard let open = doc.range(of: "```json\n"), let close = doc.range(of: "\n```", range: open.upperBound..<doc.endIndex) else {
            expect(false, "no JSON example in docs/RECIPES.md"); return
        }
        let recipe = try JSONDecoder().decode(AppRecipe.self, from: Data(doc[open.upperBound..<close.lowerBound].utf8))
        expectEqual(recipe.id, AppRecipes.flito.id); expectEqual(recipe.start, AppRecipes.flito.start)
        expectEqual(recipe.setup, AppRecipes.flito.setup); expectEqual(recipe.kind, AppRecipes.flito.kind)
    }),
    ("splash: runs only the GGUF architectures it lists (read from its install, else the known list)", {
        let archs = SplashAdapter.architectures(splash: Files.isFile(atPath: "/opt/homebrew/bin/splash") ? "/opt/homebrew/bin/splash" : nil)
        expect(archs.contains("qwen4exp") && archs.contains("qwen35moe"), "\(archs.sorted())")
        expect(!archs.contains("qwen3"), "Qwen3 is llama.cpp's")
        // Without an install to read, the built-in list (Splash 1.8) stands: no Muse-Glimmer. Splash 1.9
        // added it, so an installed 1.9 is read as able to run it.
        let known = SplashAdapter.architectures(splash: nil)
        expect(known.contains("qwen35moe") && !known.contains("muse-glimmer") && !known.contains("qwen3"), "\(known.sorted())")
    }),
    ("splash: the draft it can't find is read from its startup error", {
        let log = "error: cannot prepare /x/Qwen3.6-35B-A3B-UD-Q4_K_XL.gguf: cannot resolve incoai/Qwen3.6-35B-A3B-DFlash2: no draft was given"
        expectEqual(GhostService.missingDraft(in: log), "incoai/Qwen3.6-35B-A3B-DFlash2")
        expectEqual(GhostService.missingDraft(in: "error: out of memory"), nil)
    }),
    ("fit: Splash holds at most its budget and reads the rest from disk, so a big model is tight, not too big", {
        var m = fakeModel("Big-Q4_K_M"); m.sizeBytes = 30_000_000_000
        let mem = MemoryInfo(totalBytes: 36_000_000_000, availableBytes: 10_000_000_000, wiredBytes: 0, compressedBytes: 0,
                             swapUsedBytes: 0, swapTotalBytes: 0, pressure: .normal)
        let held = FitEstimate.estimate(model: m, contextTokens: 16384, memory: mem, freedByStopping: 0)
        expectEqual(held.verdict, .tooBig)                         // llama.cpp holds it all: more than is free
        let streamed = FitEstimate.estimate(model: m, contextTokens: 16384, memory: mem, freedByStopping: 0, streamsWeights: true)
        expectEqual(streamed.verdict, .tight)                      // Splash: macOS squeezes others, the rest from disk
        expectEqual(streamed.totalBytes, 27_000_000_000)           // three quarters of memory
        expect((streamed.streamedBytes ?? 0) > 0 && streamed.message.contains("from disk"), "says what it reads from disk")
        // A limit is in Splash's gigabytes (1024³ bytes): 7 GB holds 7.5 billion bytes, which fits in 10 with room to spare.
        var capped = LaunchOptions(contextTokens: 16384); capped.memoryLimitGB = 7
        let c = FitEstimate.estimate(model: m, contextTokens: 16384, options: capped, memory: mem, freedByStopping: 0, streamsWeights: true)
        expectEqual(c.verdict, .fits); expectEqual(c.totalBytes, 7 << 30)
    }),
    ("helper: outdated when its program file changed since it started, not otherwise", {
        let exe = tempDir() + "/ghoststated"
        try Data("v1".utf8).write(to: URL(fileURLWithPath: exe))
        let info = HelperInfo(port: 1, pid: 1, version: "x", executable: exe, executableModified: Files.modificationTime(atPath: exe))
        expectEqual(info.isOutdated(comparedWith: exe), false)
        try await Task.sleep(nanoseconds: 1_100_000_000)
        try Data("v2".utf8).write(to: URL(fileURLWithPath: exe))          // an update replaced it
        expectEqual(info.isOutdated(comparedWith: exe), true)
        expectEqual(info.isOutdated(comparedWith: tempDir() + "/other"), false)   // another program's helper is left alone
        expectEqual(HelperInfo(port: 1, pid: 1, version: "x").isOutdated(comparedWith: exe), false)   // older helpers don't say
    }),
    ("engine updates: versions compared by number; each engine's own update command", {
        expect(EngineUpdates.isNewer("1.2.0", than: "1.1.1"), "1.2.0 > 1.1.1")
        expect(EngineUpdates.isNewer("0.32.10", than: "0.32.2"), "numbers, not text")
        expect(!EngineUpdates.isNewer("v1.8.2", than: "1.8.2_1"), "v prefix and Homebrew revision ignored")
        expect(!EngineUpdates.isNewer("1.1.1", than: "1.2.0"), "older is not newer")
        // A tap formula's latest version comes from the tap's repository, not brew's local copy (Splash 1.9).
        expectEqual(EngineUpdates.tapFormulaURLs("incoai/tap/splash").map(\.absoluteString),
                    ["https://raw.githubusercontent.com/incoai/homebrew-tap/HEAD/Formula/splash.rb",
                     "https://raw.githubusercontent.com/incoai/homebrew-tap/HEAD/splash.rb"])
        expectEqual(EngineUpdates.tapFormulaURLs("llama.cpp"), [])
        let splashRB = """
        class Splash < Formula
          desc "Local inference server"
          satisfy(build_env: false) { OS.mac? && MacOS.full_version >= "26.4" }
          url "https://github.com/incoai/splash/releases/download/1.9.0/splash-1.9.0-arm64-macos26.tar.gz"
          sha256 "abc"
          bottle do
            root_url "https://github.com/incoai/splash/releases/download/1.9.0"
          end
        end
        """
        expectEqual(EngineUpdates.formulaVersion(splashRB), "1.9.0")
        expectEqual(EngineUpdates.formulaVersion("  url \"https://x.org/a.tar.gz\"\n  version \"2.1\"\n"), "2.1")
        expectEqual(EngineUpdates.formulaVersion("  url \"https://github.com/o/r/archive/refs/tags/v0.4.12.tar.gz\"\n"), "0.4.12")
        expectEqual(EngineUpdates.command(for: LlamaCppAdapter(onPath: { "/b/" + $0 })), ["brew", "upgrade", "llama.cpp"])
        expectEqual(EngineUpdates.command(for: MLXAdapter()), ["uv", "tool", "upgrade", "mlx-lm"])
        expectEqual(EngineUpdates.command(for: AppleOnDeviceAdapter()), nil)   // updates with macOS
        let lms = await EngineUpdates.check(AppleOnDeviceAdapter(executable: "/nonexistent"))
        expectEqual(lms.method, "self"); expectEqual(lms.updateAvailable, false)
    }),
    ("apple on-device: chat requests become instructions and a prompt; errors are explained", {
        let body: JSONValue = ["model": "apple-on-device", "temperature": 0.2, "max_tokens": 100, "stream": true, "stream_options": ["include_usage": true],
                               "messages": [["role": "system", "content": "Be brief."], ["role": "developer", "content": "Use British spelling."],
                                            ["role": "user", "content": "Hi"], ["role": "assistant", "content": "Hello!"],
                                            ["role": "user", "content": [["type": "text", "text": "What colour is the sky?"]]]]]
        guard let c = AppleOnDevice.conversation(from: body) else { expect(false, "not parsed"); return }
        expectEqual(c.instructions, "Be brief.\n\nUse British spelling.")
        expect(c.prompt.hasSuffix("User: What colour is the sky?") && c.prompt.contains("Assistant: Hello!"), c.prompt)
        expectEqual(c.temperature, 0.2); expectEqual(c.maxTokens, 100); expectEqual(c.stream, true); expectEqual(c.includeUsage, true)
        expectEqual(AppleOnDevice.conversation(from: ["messages": [["role": "user", "content": "Hi"]]])?.prompt, "Hi")
        expectEqual(AppleOnDevice.conversation(from: ["messages": []]), nil)
        struct E: Error, CustomStringConvertible { var description: String }
        expectEqual(AppleOnDevice.explain(E(description: "exceededContextWindowSize"), contextTokens: 8192).status, 400)
        expect(AppleOnDevice.explain(E(description: "Detected content likely to be unsafe"), contextTokens: 8192).message.contains("declined"), "unsafe → declined")
        let a = AppleOnDeviceAdapter(executable: "/nonexistent")
        if case .compatible = a.compatibility(with: AppleOnDevice.record(contextTokens: 8192)) {} else { expect(false, "runs its own model") }
        expectEqual(a.detect().installed, false)   // no server program there
    }),
    ("app recipe: installs from git, lists its checkpoint, starts its web app, stops", {
        let fm = FileManager.default
        // The "code": a git repository with a setup script.
        let src = tempDir()
        try Data("echo set up > ready.txt\n".utf8).write(to: URL(fileURLWithPath: src + "/setup.sh"))
        for args in [["init", "-q", "-b", "main"], ["add", "."], ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "x"]] {
            let r = try await Exec.run("/usr/bin/git", args, cwd: src)
            expectEqual(r.code, 0)
        }
        let python = AppRecipe.resolveTool("python3") ?? "/usr/bin/python3"
        let recipe = AppRecipe(id: "demo", name: "Demo", summary: "A test app", kind: .threeD,
                               source: .init(git: src, ref: nil, submodules: false), setup: [["bash", "setup.sh"]],
                               start: ["{tool:python}", "-m", "http.server", "{port}", "--bind", "127.0.0.1"], healthPath: "/", startupTimeout: 30,
                               tools: ["python": [python]], license: .init(name: "Test", url: "https://example.com", restricted: false),
                               huggingFace: "test/Demo", checkpoints: [.init(file: "demo.ckpt", title: "Demo", recommended: true)],
                               platforms: nil, homepage: nil)
        let root = tempDir(), models = tempDir()
        let adapter = AppRecipeAdapter(recipe: recipe, root: root, models: models)
        expectEqual(adapter.detect().installed, false)
        try await adapter.runSetup(log: URL(fileURLWithPath: tempDir() + "/install.log"))
        expectEqual(adapter.detect().installed, true)
        expect(fm.fileExists(atPath: root + "/apps/demo/ready.txt"), "setup ran in the code's folder")
        // Its checkpoint, once downloaded, is listed as a model that this app runs.
        try fm.createDirectory(atPath: models + "/test/Demo", withIntermediateDirectories: true)
        try Data("weights".utf8).write(to: URL(fileURLWithPath: models + "/test/Demo/demo.ckpt"))
        var roots = ScanRoots(ghostStateModels: models); roots.appRecipes = [recipe]
        guard let model = Registry.scan(roots).first(where: { $0.path.hasSuffix("demo.ckpt") }) else { expect(false, "checkpoint not listed"); return }
        expectEqual(model.kind, .threeD)
        expectEqual(model.engines, ["app-demo"])
        if case .compatible = adapter.compatibility(with: model) {} else { expect(false, "should run its own checkpoint") }
        // Start: the web app answers, Ghost State gives its address; stop.
        let dir = URL(fileURLWithPath: tempDir())
        let m = EngineManager(adapters: [adapter], supervisor: Supervisor(stateDirectory: dir), stateDirectory: dir, healthInterval: 0.1)
        let out = try await m.start(engineID: "app-demo", model: model)
        expect(out.webURL?.hasPrefix("http://127.0.0.1:") == true, "web address: \(String(describing: out.webURL))")
        if let web = out.webURL, let url = URL(string: web) { let up = await HTTPClient.isHealthy(url); expect(up, "the app answers") }
        _ = try await m.stop(engineID: "app-demo")
        // A recipe from a JSON file joins the built-in ones; one with a strange id is ignored.
        let state = URL(fileURLWithPath: tempDir())
        try fm.createDirectory(at: state.appendingPathComponent("recipes"), withIntermediateDirectories: true)
        try JSONEncoder().encode(recipe).write(to: state.appendingPathComponent("recipes/demo.json"))
        var bad = recipe; bad.id = "../evil"
        try JSONEncoder().encode(bad).write(to: state.appendingPathComponent("recipes/bad.json"))
        let ids = AppRecipes.all(stateDirectory: state).map(\.id)
        expect(ids.contains("demo") && ids.contains("flito") && !ids.contains("../evil"), "\(ids)")
        expectEqual(AppRecipes.forRepo("apple/flito", in: AppRecipes.builtIn)?.id, "flito")
    }),
] }
