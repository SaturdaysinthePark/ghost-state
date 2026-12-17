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
                                            measured: [MemoryMeasurement(modelID: "m", engineID: "e", contextTokens: 16384, bytes: 12 << 30, date: Date())])
        expectEqual(plain.totalBytes == measured.totalBytes, false)
        expectEqual(measured.totalBytes, 12 << 30)
        expect(measured.message.hasPrefix("Used 12.0 GB"), measured.message)
        let bigger = FitEstimate.estimate(model: m, contextTokens: 32768, memory: mem, freedByStopping: 0,
                                          measured: [MemoryMeasurement(modelID: "m", engineID: "e", contextTokens: 16384, bytes: 12 << 30, date: Date())])
        expectEqual(bigger.totalBytes, (12 << 30) + Int64(16384) * 128 * 1024)   // unknown layout: the rough per-token figure
        let tooBig = FitEstimate.estimate(model: m, contextTokens: 16384, memory: mem, freedByStopping: 0,
                                          measured: [MemoryMeasurement(modelID: "m", engineID: "e", contextTokens: 16384, bytes: 33 << 30, date: Date())])
        expectEqual(tooBig.verdict, .tooBig)
    }),
] }

func makeLinkChecks() -> [Check] { [
    ("app memory: grouped by app bundle, categorised, and what to suggest quitting", {
        expectEqual(AppMemory.outerBundle(of: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"),
                    "/Applications/Google Chrome.app")
        expectEqual(AppMemory.outerBundle(of: "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"), nil)
        expectEqual(AppMemory.outerBundle(of: "/usr/libexec/trustd"), nil)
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
        expectEqual(EngineError.hint(log: "all fine"), nil)
        let e = EngineError.exitedDuringStartup(engine: "llama.cpp", code: 1, log: "out of memory")
        expect(e.localizedDescription.hasPrefix("Not enough memory"), "advice first: \(e.localizedDescription)")
        expect(HubError.http(429, "/x").localizedDescription.contains("limiting"), "429")
        expect(HubError.http(0, "/x").localizedDescription.contains("internet"), "offline")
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
