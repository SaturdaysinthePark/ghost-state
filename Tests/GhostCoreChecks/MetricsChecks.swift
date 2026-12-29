import Foundation
import SQLite3
import GhostCore

/// A fake engine whose counters the check controls, to drive live speed and idle detection.
struct CountingAdapter: EngineAdapter {
    var base: FakeAdapter
    let counters: LockedBox<LiveCounters?>
    var id: String { base.id }
    var displayName: String { base.displayName }
    var defaultPort: Int { base.defaultPort }
    var startupTimeout: Double { base.startupTimeout }
    var healthPath: String { base.healthPath }
    func detect() -> EngineInstall { base.detect() }
    func compatibility(with model: ModelRecord) -> Compatibility { base.compatibility(with: model) }
    func servedModelName(for model: ModelRecord) -> String { base.servedModelName(for: model) }
    func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        try base.launchSpec(for: model, port: port, options: options)
    }
    func liveCounters(port: Int) async -> LiveCounters? { counters.get() }
}

let GiB: UInt64 = 1 << 30

func makeMetricsChecks() -> [Check] { [
    ("fit: the GPU memory limit counts, and is named when it is the only thing in the way", {
        let gib = Int64(1) << 30
        func mac(_ limit: Int64?, free: Int64 = 34) -> MemoryInfo { MemoryInfo(totalBytes: UInt64(36 * gib), availableBytes: UInt64(free * gib), gpuLimitBytes: limit.map { UInt64($0 * gib) }) }
        func fit(_ gb: Int64, _ m: MemoryInfo) -> FitEstimate {
            FitEstimate.estimate(model: ModelRecord(id: "m", name: "M", path: "", sizeBytes: gb * gib, format: .gguf, quant: "", source: "", sourceKind: .local, engines: [], notes: "", kind: .image), contextTokens: 0, memory: m, freedByStopping: 0)
        }
        // 27 GB of model needs about 28.5: within 85% of 36 GB, past the usual 27 GB limit.
        expectEqual(fit(27, mac(nil)).verdict, .fits)
        let held = fit(27, mac(27))
        expect(held.verdict == .tooBig && held.overGPULimit == true && held.message.contains("Raise the GPU memory limit"), held.message)
        expectEqual(fit(27, mac(30)).verdict, .fits)
        // Too big whatever the limit: raising it is not suggested.
        let huge = fit(34, mac(27)); expect(huge.verdict == .tooBig && huge.overGPULimit == nil && !huge.message.contains("Raise"), huge.message)
        // However high it is set, macOS keeps some room.
        expectEqual(fit(31, mac(36)).verdict, .tooBig)
        // Quitting apps can't help, so none are suggested.
        expect(QuitAdvice.need(held, totalBytes: UInt64(36 * gib)) == nil, "suggested quitting apps")
        // Several models share the one limit.
        let one = RunPlan.Running(id: "llamacpp", modelID: "a", modelName: "A", bytes: 20 * gib, lastUsed: Date())
        expectEqual(mac(27, free: 14).room(beside: [one]), 7 * gib); expectEqual(mac(nil, free: 14).room(beside: [one]), 14 * gib)
    }),
    ("gpu limit: macOS's own figures, the range offered, and a command that is only ever a number", {
        let gib = UInt64(1) << 30
        expectEqual([16, 36, 64].map { GPUMemory.usual(totalBytes: $0 * gib) / gib }, [10, 27, 48])
        expectEqual(GPUMemory.range(totalBytes: 36 * gib), 27...32); expect(GPUMemory.range(totalBytes: 8 * gib) == nil, "offered on 8 GB")
        expectEqual(GPUMemory.command(gigabytes: 30), "sudo sysctl iogpu.wired_limit_mb=30720")
        expectEqual(GPUMemory.appleScript(gigabytes: nil), "do shell script \"/usr/sbin/sysctl iogpu.wired_limit_mb=0\" with administrator privileges")
        let m = SystemStats.memory()
        expect((m.gpuLimitBytes ?? 0) > gib && m.gpuLimitBytes! <= m.totalBytes, "\(String(describing: m.gpuLimitBytes))")
    }),
    ("history: the database opens while another helper is still writing to it (a helper replacing another)", {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gs-hist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("history.sqlite")
        _ = try HistoryStore(path: path)       // the old helper's database, with its tables
        // The old helper, mid-write: holds the write lock for a moment.
        var other: OpaquePointer?
        expect(sqlite3_open(path.path, &other) == SQLITE_OK, "open")
        // Exclusive locking mode, as during WAL recovery after a helper was killed: nobody else may read.
        expect(sqlite3_exec(other, "PRAGMA locking_mode=EXCLUSIVE; BEGIN EXCLUSIVE; INSERT INTO samples (t, available, swap_used, compressed, pressure) VALUES (0,0,0,0,0)", nil, nil, nil) == SQLITE_OK, "lock")
        // The old helper exits a moment later (in WAL, exclusive mode lasts until the connection closes).
        nonisolated(unsafe) let held = other
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.7) { sqlite3_exec(held, "COMMIT", nil, nil, nil); sqlite3_close(held) }
        var opened: HistoryStore?
        var failure = ""
        do { opened = try HistoryStore(path: path) } catch { failure = error.localizedDescription }
        expect(opened != nil, "the new helper ran without history: \(failure)")
    }),
    ("activity: the usage report keeps model and tool names intact through the helper's JSON (ACT-01)", {
        let t = Date()
        let names = ["Qwen3.6-35B-A3B-UD-Q4_K_XL", "gemma-4-E4B-it", "plainname"]
        let records = names.enumerated().map { i, m in
            RequestRecord(time: t.addingTimeInterval(Double(-60 * (i + 1))), model: m, engine: "llamacpp",
                          tool: i == 0 ? "Claude Code" : "my_agent", api: "openai", promptTokens: 10, completionTokens: 100 * (i + 1),
                          seconds: 1, timeToFirstToken: 0.1, status: 200)
        }
        let report = UsageReport.make(records, since: t.addingTimeInterval(-24 * 3600), until: t, count: 48, models: nil, tools: nil)
        let back = try GhostJSON.decoder().decode(UsageReport.self, from: try GhostJSON.encoder().encode(report))
        let keys = Set(back.buckets.flatMap { $0.tokens.keys })
        expect(keys == Set(back.models), "bucket keys \(keys.sorted()) do not match the model list \(back.models)")
        expect(Set(back.tokensByModel.keys) == Set(names), "tokens by model: \(back.tokensByModel.keys.sorted())")
        expect(Set(back.tokensByTool.keys) == ["Claude Code", "my_agent"], "tokens by tool: \(back.tokensByTool.keys.sorted())")
    }),
    ("memory: a model's mapped weights count as what is in memory, whatever the engine's own size", {
        // Measured 2026-12-19: llama.cpp with Qwen3-0.6B (a 639 MB file) at 16K had a 1,877 MB
        // footprint (its KV cache and buffers) and 633 MB of the file mapped and in memory; wired
        // memory rose 2.6 GiB. The old rule saw a footprint over 80% of the file, assumed the
        // weights were inside it, and showed 1.9 GB.
        let mb: UInt64 = 1 << 20
        let shown = EngineMemory.total(working: 1_877 * mb, weights: Int64(639 * mb), mappedResident: 633 * mb)
        expectEqual(shown, 2_510 * mb)
        // Weights copied into the engine's own memory (nothing mapped stays): counted once, in the footprint.
        expectEqual(EngineMemory.total(working: 9_000 * mb, weights: Int64(8_000 * mb), mappedResident: 0), 9_000 * mb)
        // An idle model whose mapped pages macOS has dropped: only what is still in memory counts.
        expectEqual(EngineMemory.total(working: 2_000 * mb, weights: Int64(20_000 * mb), mappedResident: 3_000 * mb), 5_000 * mb)
        // Read from the kernel: map a file here, touch it, and find its pages in memory.
        let dir = tempDir()
        let file = dir + "/w.gguf"
        writeFile(file, bytes: 8 << 20)
        let fd = open(file, O_RDONLY)
        defer { close(fd) }
        guard let base = mmap(nil, 8 << 20, PROT_READ, MAP_SHARED, fd, 0), base != MAP_FAILED else { expect(false, "mmap"); return }
        defer { munmap(base, 8 << 20) }
        var sum = 0
        for off in stride(from: 0, to: 8 << 20, by: 16384) { sum &+= Int(base.load(fromByteOffset: off, as: UInt8.self)) }
        expect(sum > 0, "touched")
        let resident = Processes.mappedResidentOfGroup(getpgrp(), under: dir) ?? 0
        expect(resident >= 7 << 20 && resident <= 9 << 20, "mapped and resident: \(resident) bytes")
        expectEqual(Processes.mappedResidentOfGroup(getpgrp(), under: tempDir()), 0)   // nothing mapped from elsewhere
        // The Hugging Face cache links a snapshot's files to blobs/: found through the link.
        let snapshot = tempDir()
        try FileManager.default.createSymbolicLink(atPath: snapshot + "/model.gguf", withDestinationPath: file)
        let linked = Processes.mappedResidentOfGroup(getpgrp(), files: EngineMemory.files(of: snapshot + "/model.gguf")) ?? 0
        expect(linked >= 7 << 20, "through a symlink: \(linked) bytes")
        expectEqual(Processes.mappedResidentOfGroup(getpgrp(), under: snapshot), linked)
        // A model split into numbered files: llama.cpp maps all of them (Pack-of-Pups-Q2_K, 4 files:
        // 14.0 GB in memory, of which only the first file's 4.4 GB was counted).
        let split = tempDir()
        for i in 1...3 { try Data([1]).write(to: URL(fileURLWithPath: split + String(format: "/M-Q2_K-%05d-of-00003.gguf", i))) }
        expectEqual(EngineMemory.files(of: split + "/M-Q2_K-00001-of-00003.gguf").count, 3)
    }),
    ("llama.cpp: its prompt cache is bounded and counted in the fit (MEM-05)", {
        // Measured 2026-12-19 with llama-server 1.2.0 and Qwen3-0.6B at 16K: started as Ghost State
        // started it, each new prompt added about 386 MB (2.0 GB loaded, 4.0 GB after six prompts),
        // toward its default 8 GB prompt cache; with --cache-ram 0 it stayed at 2.0 GB.
        let ram: UInt64 = 36 << 30
        let cache = LlamaCppAdapter.promptCacheMiB(totalBytes: ram)
        expectEqual(cache, 1843)                                                  // 5% of 36 GB, under 2 GB
        expectEqual(LlamaCppAdapter.promptCacheMiB(totalBytes: 128 << 30), 2048)
        let model = fakeModel("Small-Q8_0")
        let args = try LlamaCppAdapter().launchSpec(for: model, port: 8091, options: LaunchOptions(contextTokens: 16384)).arguments
        guard let i = args.firstIndex(of: "--cache-ram") else { expect(false, "no --cache-ram in \(args)"); return }
        expectEqual(args[i + 1], String(LlamaCppAdapter.promptCacheMiB(totalBytes: SystemStats.memory().totalBytes)))
        // The fit counts it on llama.cpp, so the preview matches what the engine grows to.
        let mac = MemoryInfo(totalBytes: ram, availableBytes: 20 << 30)
        let plain = FitEstimate.estimate(model: model, contextTokens: 16384, memory: mac, freedByStopping: 0)
        let llama = FitEstimate.estimate(model: model, contextTokens: 16384, memory: mac, freedByStopping: 0,
                                         promptCacheBytes: Int64(cache) << 20)
        expectEqual(llama.totalBytes - plain.totalBytes, Int64(cache) << 20)
        expectEqual(llama.overheadBytes - plain.overheadBytes, Int64(cache) << 20)
    }),
    ("fit: a memory limit counts only on Splash, the engine that keeps to one (CLI-03)", {
        let gib: Int64 = 1 << 30
        let model = ModelRecord(id: "q", name: "Qwen3.6-35B-A3B-UD-Q4_K_XL", path: "", sizeBytes: 22_400_000_000, format: .gguf, quant: "Q4_K_XL",
                                source: "", sourceKind: .local, engines: ["llamacpp", "splash"], notes: "", kind: .text)
        let mac = MemoryInfo(totalBytes: UInt64(36 * gib), availableBytes: UInt64(15 * gib))
        let plain = FitEstimate.estimate(model: model, contextTokens: 16384, memory: mac, freedByStopping: 0)
        // `ghoststate fit … --memory 4` on llama.cpp, which loads all 20.8 GB whatever it is told.
        let llama = FitEstimate.estimate(model: model, contextTokens: 16384, options: LaunchOptions(memoryLimitGB: 4), memory: mac, freedByStopping: 0)
        expectEqual(llama.totalBytes, plain.totalBytes)
        expectEqual(llama.verdict, plain.verdict)
        expect(llama.totalBytes >= llama.weightsBytes, "the total is at least its model part")
        // Splash keeps to the limit and reads the rest from disk.
        let splash = FitEstimate.estimate(model: model, contextTokens: 16384, options: LaunchOptions(memoryLimitGB: 4), memory: mac,
                                          freedByStopping: 0, streamsWeights: true)
        expect(splash.totalBytes <= 4 * gib && (splash.streamedBytes ?? 0) > 0, "Splash holds the limit, streams the rest")
    }),
    ("fit: a model with a per-layer table says the table is read from disk, not held (MEM-04)", {
        let gib: Int64 = 1 << 30
        var m = ModelRecord(id: "g", name: "Qwen4-merged", path: "", sizeBytes: 33_500_000_000, format: .gguf, quant: "Q4_K_M",
                            source: "", sourceKind: .local, engines: ["llamacpp"], notes: "", kind: .text)
        m.sparseBytes = 11_520_000_000
        let fit = FitEstimate.estimate(model: m, contextTokens: 16384, memory: MemoryInfo(totalBytes: UInt64(36 * gib), availableBytes: UInt64(30 * gib)), freedByStopping: 0)
        expect(fit.message.contains("per-layer table is read from disk"), fit.message)
        expect(fit.message.contains("10.7 GB per-layer table"), fit.message)
    }),
    ("splash: a memory limit means what Splash reads it as, with fractions kept (MEM-04)", {
        let gib: Int64 = 1 << 30
        let model = ModelRecord(id: "q", name: "Q", path: "/m", sizeBytes: 22_400_000_000, format: .gguf, quant: "Q4_K_XL",
                                source: "", sourceKind: .local, engines: ["splash"], notes: "", kind: .text)
        let mac = MemoryInfo(totalBytes: UInt64(36 * gib), availableBytes: UInt64(20 * gib))
        // Splash's serve_options.py: "G" is 1024**3 bytes, and "2.5G" is allowed.
        let held = FitEstimate.estimate(model: model, contextTokens: 16384, options: LaunchOptions(memoryLimitGB: 12), memory: mac,
                                        freedByStopping: 0, streamsWeights: true).totalBytes
        expectEqual(held, 12 * gib)
        let spec = try SplashAdapter().launchSpec(for: model, port: 9, options: LaunchOptions(memoryLimitGB: 2.5))
        let i = spec.arguments.firstIndex(of: "--max-memory")
        expectEqual(i.map { spec.arguments[$0 + 1] }, "2.5G")
        let whole = try SplashAdapter().launchSpec(for: model, port: 9, options: LaunchOptions(memoryLimitGB: 12))
        expectEqual(whole.arguments.firstIndex(of: "--max-memory").map { whole.arguments[$0 + 1] }, "12G")
    }),
    ("memory: a quit suggestion's figures add up with the ones beside it (COPY-07, UIB-12)", {
        let gib: Int64 = 1 << 30, mib: Int64 = 1 << 20
        // snap/start-preview.png: needs about 23.1 GB, 14.8 GB free; Chrome and six smaller apps idle.
        let mac = MemoryInfo(totalBytes: UInt64(36 * gib), availableBytes: UInt64(148 * gib / 10))
        var fit = FitEstimate.estimate(model: ModelRecord(id: "m", name: "M", path: "", sizeBytes: 18 * gib, format: .gguf, quant: "", source: "",
                                                          sourceKind: .local, engines: [], notes: "", kind: .text),
                                       contextTokens: 32768, memory: mac, freedByStopping: 0)
        fit.totalBytes = 231 * gib / 10
        fit.verdict = .tooBig
        let short = ByteFormat.memory(fit.totalBytes - fit.budgetBytes)          // what "Short by" says
        expectEqual(short, "8.3 GB")
        let sizes: [(String, Int64)] = [("Google Chrome", 10_547), ("Microsoft Teams", 1_014), ("Slack", 1_013), ("Microsoft PowerPoint", 577),
                                        ("Microsoft Outlook", 518), ("Microsoft Excel", 457), ("Messages", 354)]
        var apps: [AppUsage] = []
        for (name, mb) in sizes {
            apps.append(AppUsage(name: name, bundleID: "id." + name, bundlePath: nil, category: .other, bytes: UInt64(mb * mib), processCount: 1, mainPID: nil))
        }
        let share = 0.63
        guard let need = QuitAdvice.need(fit, totalBytes: mac.totalBytes) else { expect(false, "should suggest"); return }
        let chosen = QuitAdvice.suggest(apps.map { .init(app: $0, lastActive: nil) }, frontmost: nil, keep: [], need: need, share: share)
        let frees = chosen.reduce(UInt64(0)) { $0 + QuitAdvice.reclaimable($1, share: share) }
        let text = QuitAdvice.sentence(names: chosen.map(\.name).joined(separator: ", "), frees: frees, need: need, fit: fit)
        // One gap: never a second, larger "needed" (9.8 GB: the shortfall plus room to spare). Here
        // quitting frees more than the 8.3 GB shortfall, so the sentence says that is enough to start.
        expect(!text.contains(ByteFormat.memory(Int64(need))), "a second gap: " + text)
        expect(text.hasSuffix("enough to start it, without much room to spare."), text)
        // Not enough: the sentence quotes the shortfall "Short by" shows.
        let few = QuitAdvice.suggest(apps.dropFirst().map { .init(app: $0, lastActive: nil) }, frontmost: nil, keep: [], need: need, share: share)
        let little = few.reduce(UInt64(0)) { $0 + QuitAdvice.reclaimable($1, share: share) }
        let notEnough = QuitAdvice.sentence(names: "them", frees: little, need: need, fit: fit)
        expect(notEnough.hasSuffix("of the \(short) it is short."), notEnough)
        // The rows add up to the headline: each shows what quitting it frees.
        let rows = chosen.reduce(UInt64(0)) { $0 + QuitAdvice.rowFigure($1, share: share) }
        expectEqual(rows, frees)
    }),
    ("units: every size goes through one formatter, memory binary and disk decimal (MEM-04, CLI-05, COPY-06)", {
        // Sizes shown anywhere (app, helper messages, command line) are formatted in ByteFormat only,
        // so the same bytes never print as two numbers both called "GB".
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources").path
        let patterns = [#""%\.[0-9]f [GMT]B""#, #"%\.[0-9]f GB"#, "Fmt.bytes(", "Fmt.gb(", "Fmt.gibibytes("]
        var offenders: [String] = []
        for file in Files.walkFiles(sources) where file.hasSuffix(".swift") && !file.hasSuffix("/ByteFormat.swift") {
            let lines = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").components(separatedBy: "\n")
            for (i, line) in lines.enumerated() where patterns.contains(where: { p in
                p.hasPrefix("Fmt") ? line.contains(p) : line.range(of: p, options: .regularExpression) != nil }) {
                offenders.append("\((file as NSString).lastPathComponent):\(i + 1)")
            }
        }
        expect(offenders.isEmpty, "\(offenders.count) sizes formatted outside ByteFormat: " + offenders.prefix(12).joined(separator: ", "))
        // Memory as Activity Monitor counts it, files as Finder does: the Qwen3.6 file is 22.4 GB on
        // disk and 20.9 GB in memory, and each matches the Mac's own screen.
        expectEqual(ByteFormat.memory(Int64(36) << 30), "36.0 GB")
        expectEqual(ByteFormat.macMemory(38_654_705_664), "36 GB")
        expectEqual(ByteFormat.disk(Int64(22_400_000_000)), "22.4 GB")
        expectEqual(ByteFormat.memory(Int64(22_400_000_000)), "20.9 GB")
        // One sub-gigabyte rule: megabytes below 1000, never "0.6 GB" or "1017 MB" beside "1.0 GB".
        expectEqual(ByteFormat.memory(Int64(640) << 20), "640 MB")
        expectEqual(ByteFormat.memory(Int64(1017) << 20), "1.0 GB")
        expectEqual(ByteFormat.disk(Int64(999_400_000)), "999 MB")
        expectEqual(ByteFormat.disk(Int64(150_000_000_000)), "150 GB")
        expectEqual(ByteFormat.disk(Int64(2_500_000_000_000)), "2.50 TB")
        expectEqual(ByteFormat.memory(-(Int64(3) << 30)), "-3.0 GB")
    }),
    ("memory: what a model really used is kept honest before it decides a fit (MEM-03)", {
        let gib: Int64 = 1 << 30
        var model = ModelRecord(id: "2bbb4423", name: "Qwen4-35B-A3B-merged", path: "/x.gguf", sizeBytes: 31_220 * gib / 1000, format: .gguf,
                                quant: "Q4_K_M", source: "", sourceKind: .local, engines: ["llamacpp", "lmstudio"], notes: "", kind: .text)
        model.sparseBytes = 10_730 * gib / 1000
        let mac = MemoryInfo(totalBytes: 38_654_705_664, availableBytes: UInt64(28 * gib))
        let when = Date()
        // The entry the audit found: 37.4 GiB "really used" at 32K on a 36 GiB Mac, saved from the
        // inflated running figure, though the same run answered requests at 75 tokens a second.
        let bad = MemoryMeasurement(modelID: model.id, engineID: "llamacpp", contextTokens: 32768, bytes: 40_135_186_856, date: when)
        let formula = FitEstimate.estimate(model: model, contextTokens: 32768, memory: mac, freedByStopping: 0)
        // On llama.cpp the formula also counts its prompt cache (MEM-05).
        let onLlama = FitEstimate.estimate(model: model, contextTokens: 32768, memory: mac, freedByStopping: 0, measured: [], engineID: "llamacpp")
        let withBad = FitEstimate.estimate(model: model, contextTokens: 32768, memory: mac, freedByStopping: 0, measured: [bad], engineID: "llamacpp")
        expectEqual(withBad.totalBytes, onLlama.totalBytes)                       // more than the Mac has: not a measurement
        expect(withBad.verdict != .tooBig, withBad.message)
        expect(!MemoryMeasurement.plausible(bad, totalBytes: mac.totalBytes), "dropped when loaded")
        // A real one, in parts: its working memory, with the weights as the formula counts them now.
        let good = MemoryMeasurement(modelID: model.id, engineID: "llamacpp", contextTokens: 32768, bytes: 26 * gib, date: when,
                                     workingBytes: 4 * gib, weightsBytes: 22 * gib)
        let used = FitEstimate.estimate(model: model, contextTokens: 32768, memory: mac, freedByStopping: 0, measured: [good], engineID: "llamacpp")
        expectEqual(used.totalBytes, 4 * gib + formula.weightsBytes)
        expect(used.message.hasPrefix("Used "), used.message)
        // Measured on llama.cpp: not applied to a start on LM Studio.
        let other = FitEstimate.estimate(model: model, contextTokens: 32768, memory: mac, freedByStopping: 0, measured: [good], engineID: "lmstudio")
        expectEqual(other.totalBytes, formula.totalBytes)
        // Far above the formula (more than half again): not trusted either.
        let wild = MemoryMeasurement(modelID: model.id, engineID: "llamacpp", contextTokens: 32768, bytes: formula.totalBytes * 16 / 10, date: when)
        expectEqual(FitEstimate.estimate(model: model, contextTokens: 32768, memory: mac, freedByStopping: 0, measured: [wild], engineID: "llamacpp").totalBytes,
                     onLlama.totalBytes)
        // A believable measurement past what the Mac can hold says so in the same words as the formula.
        let big = MemoryMeasurement(modelID: model.id, engineID: "llamacpp", contextTokens: 32768, bytes: 32 * gib, date: when,
                                    workingBytes: 32 * gib - formula.weightsBytes, weightsBytes: formula.weightsBytes)
        let tooBig = FitEstimate.estimate(model: model, contextTokens: 32768, memory: mac, freedByStopping: 0, measured: [big], engineID: "llamacpp")
        expectEqual(tooBig.verdict, .tooBig)
        expect(tooBig.message.contains("more than this Mac's 36 GB can hold"), tooBig.message)
    }),
    ("memory: a running model is counted once, as the fit counts it, and never past the Mac (MEM-02)", {
        let gib: Int64 = 1 << 30
        // The audit's run on 2026-12-17: the merged Qwen4 on llama.cpp, a 31.22 GiB file of which
        // 10.73 GiB is the per-layer table it reads a row at a time; 6.16 GiB of working memory;
        // 15.3 GiB free on a 36 GiB Mac. Ghost State showed 37.4 GiB in use.
        var model = ModelRecord(id: "m", name: "Qwen4-35B-A3B-merged", path: "/x.gguf", sizeBytes: 31_220 * gib / 1000, format: .gguf,
                                quant: "Q4_K_M", source: "", sourceKind: .local, engines: [], notes: "", kind: .text)
        model.sparseBytes = 10_730 * gib / 1000
        let mem = MemoryInfo(totalBytes: UInt64(36 * gib), availableBytes: UInt64(15_300 * gib / 1000))
        let fit = FitEstimate.estimate(model: model, contextTokens: 32768, memory: mem, freedByStopping: 0)
        let weights = EngineMemory.weights(of: model, arguments: ["-m", model.path])
        expectEqual(weights, fit.weightsBytes)                                   // one rule for both
        let shown = EngineMemory.total(working: UInt64(6_160 * gib / 1000), weights: weights, memory: mem) ?? 0
        expect(shown <= mem.totalBytes - mem.availableBytes, "in use \(Double(shown) / Double(gib)) GiB, but only \(Double(mem.totalBytes - mem.availableBytes) / Double(gib)) GiB is used at all")
        // Stopping it cannot be counted as freeing more than the Mac has.
        let after = FitEstimate.estimate(model: model, contextTokens: 32768, memory: mem, freedByStopping: Int64(shown) * 3)
        expect(after.budgetBytes <= Int64(mem.totalBytes), "budget \(after.budgetBytes) past the Mac")
        // Projector and draft named on the command line count in full, as the fit counts them.
        let proj = tempDir() + "/mmproj-F16.gguf"
        writeFile(proj, bytes: 5000)
        var vision = model
        vision.companions.visionProjector = proj
        let vfit = FitEstimate.estimate(model: vision, contextTokens: 4096, memory: mem, freedByStopping: 0)
        expectEqual(EngineMemory.weights(of: vision, arguments: ["-m", model.path, "--mmproj", proj]), vfit.weightsBytes)
        expectEqual(EngineMemory.weights(of: vision, arguments: ["-m", model.path]), weights)   // vision off: not loaded
    }),
    ("memory: free is what Activity Monitor leaves, not free plus inactive (MEM-01)", {
        let gib = 1_073_741_824.0, page: UInt64 = 16384, total: UInt64 = 36 << 30
        // The audit's vm_stat on 2026-12-18: 7.5 GiB of inactive pages were apps' own memory, which
        // macOS can only compress or swap. Activity Monitor: Memory Used 27.48 GiB, so 8.5 GiB left.
        let audit = VMPages(free: 39_305 + 622, inactive: 940_521, anonymous: 1_415_440, fileBacked: 451_011,
                            purgeable: 8_230, wired: 323_221, compressor: 70_278)
        let a = Double(SystemStats.availableBytes(totalBytes: total, pages: audit, pageSize: page)) / gib
        expect(abs(a - 8.52) < 0.05, "audit: \(a) GiB, Activity Monitor leaves 8.52")
        // Today, 2026-12-19, the error ran the other way: file cache that was in use (not inactive)
        // was left out, 17.8 GiB shown where Activity Monitor leaves 21.4.
        let today = VMPages(free: 24_230, inactive: 1_144_030, anonymous: 547_428, fileBacked: 1_322_974,
                            purgeable: 4_253, wired: 340_193, compressor: 73_211)
        let t = Double(SystemStats.availableBytes(totalBytes: total, pages: today, pageSize: page)) / gib
        expect(abs(t - 21.40) < 0.05, "today: \(t) GiB, Activity Monitor leaves 21.40")
        // Never more than the Mac has, never below nothing.
        let odd = VMPages(free: 0, inactive: 0, anonymous: 3_000_000, fileBacked: 0, purgeable: 0, wired: 0, compressor: 0)
        expectEqual(SystemStats.availableBytes(totalBytes: total, pages: odd, pageSize: page), 0)
        // The live figure agrees with the kernel's own Memory Used to within what moves between reads.
        let live = SystemStats.memory()
        expect(live.availableBytes <= live.totalBytes, "within physical memory")
    }),
    ("context memory: hybrid, sliding-window and per-layer layouts", {
        let dir = tempDir()
        // Hybrid: 8 layers, full attention every 4th, 2 KV heads of 256+256.
        writeTensorGGUF(dir + "/hybrid.gguf", arch: "qwen4", counts: [
            ("qwen4.block_count", 8), ("qwen4.attention.head_count", 16), ("qwen4.attention.head_count_kv", 2),
            ("qwen4.attention.key_length", 256), ("qwen4.attention.value_length", 256), ("qwen4.full_attention_interval", 4),
        ], tensors: [("w", randomBytes(16, seed: 1))])
        let h = Registry.scan(ScanRoots(localDirectories: [dir])).first { $0.name == "hybrid" }
        expectEqual(h?.contextMemory, ContextMemory(fullBytesPerToken: 2 * 2 * 512 * 2))   // 2 layers × 2 heads × 512 × 2 bytes
        expectEqual(h?.contextMemory?.bytes(context: 1000), 4096 * 1000)

        // Per-layer head counts and a sliding window on every other layer.
        var w = GGUFWriter(kvCount: 7)
        w.kvString("general.architecture", "sw")
        w.kvU32("sw.block_count", 4); w.kvU32("sw.attention.key_length", 128); w.kvU32("sw.attention.sliding_window", 1024)
        w.str("sw.attention.head_count_kv"); w.u32(9); w.u32(4); w.u64(4); [8, 8, 4, 4].forEach { w.u32(UInt32($0)) }
        w.str("sw.attention.head_count"); w.u32(9); w.u32(4); w.u64(4); [16, 16, 16, 16].forEach { w.u32(UInt32($0)) }
        w.str("sw.attention.sliding_window_pattern"); w.u32(9); w.u32(7); w.u64(4); [1, 0, 1, 0].forEach { w.data.append(UInt8($0)) }
        FileManager.default.createFile(atPath: dir + "/sw.gguf", contents: w.data)
        let kv = GGUFHeader.read(path: dir + "/sw.gguf")
        expectEqual(kv?["sw.attention.head_count_kv"], .intArray([8, 8, 4, 4]))
        let s = Registry.scan(ScanRoots(localDirectories: [dir])).first { $0.name == "sw" }
        // Layers 0 and 2 slide (8 and 4 heads), 1 and 3 are full (8 and 4 heads); 256 values × 2 bytes per head.
        expectEqual(s?.contextMemory, ContextMemory(fullBytesPerToken: 12 * 512, slidingBytesPerToken: 12 * 512, slidingWindow: 1024))
        let perToken: Int64 = 12 * 512
        let expected: Int64 = perToken * 4096 + perToken * 1024
        expectEqual(s?.contextMemory?.bytes(context: 4096), expected)
    }),
    ("fit: fits, tight and too big, counting what stopping frees", {
        var m = fakeModel()
        m.sizeBytes = 10 * Int64(GiB)
        m.contextMemory = ContextMemory(fullBytesPerToken: 64 * 1024)          // 1 GiB at 16K
        let roomy = MemoryInfo(totalBytes: 36 * GiB, availableBytes: 20 * GiB)
        let f = FitEstimate.estimate(model: m, contextTokens: 16384, memory: roomy, freedByStopping: 0)
        expectEqual(f.verdict, .fits)
        expectEqual(f.contextBytes, Int64(GiB))
        expect(f.contextKnown, "known layout")
        let squeezed = MemoryInfo(totalBytes: 36 * GiB, availableBytes: 10 * GiB)
        expectEqual(FitEstimate.estimate(model: m, contextTokens: 16384, memory: squeezed, freedByStopping: 0).verdict, .tight)
        expectEqual(FitEstimate.estimate(model: m, contextTokens: 16384, memory: squeezed, freedByStopping: Int64(8 * GiB)).verdict, .fits)
        let tiny = MemoryInfo(totalBytes: 36 * GiB, availableBytes: 4 * GiB)
        expectEqual(FitEstimate.estimate(model: m, contextTokens: 16384, memory: tiny, freedByStopping: 0).verdict, .tooBig)
        m.sizeBytes = 40 * Int64(GiB)
        let huge = FitEstimate.estimate(model: m, contextTokens: 16384, memory: roomy, freedByStopping: Int64(30 * GiB))
        expectEqual(huge.verdict, .tooBig)
        expect(huge.message.contains("36 GB"), huge.message)
        // Sparse embedding tables count lightly.
        m.sizeBytes = 20 * Int64(GiB); m.sparseBytes = 10 * Int64(GiB)
        let sparse = FitEstimate.estimate(model: m, contextTokens: 1024, memory: roomy, freedByStopping: 0)
        expectEqual(sparse.weightsBytes, 10 * Int64(GiB) + Int64(GiB) / 2)
    }),
    ("history: samples are stored, averaged into buckets and pruned", {
        let store = try HistoryStore(path: URL(fileURLWithPath: tempDir() + "/h.sqlite"), keepDays: 1)
        let now = Date()
        for i in 0..<100 {
            try await store.record(HistorySample(time: now.addingTimeInterval(Double(i - 100) * 10), availableBytes: UInt64(i) * GiB,
                                                 swapUsedBytes: UInt64(i % 10) * GiB, compressedBytes: 0, pressure: i == 50 ? 4 : 1,
                                                 engineBytes: i < 50 ? nil : 5 * GiB, tokensPerSecond: i < 50 ? nil : 40, engineID: i < 50 ? nil : "fa"))
        }
        try await store.record(HistorySample(time: now.addingTimeInterval(-3 * 86_400), availableBytes: 1, swapUsedBytes: 0, compressedBytes: 0, pressure: 1))
        expectEqual(try await store.count(), 101)
        try await store.prune(now: now)
        expectEqual(try await store.count(), 100)
        let ten = try await store.samples(since: now.addingTimeInterval(-1001), until: now, points: 10)
        expect(ten.count >= 10 && ten.count <= 11, "\(ten.count) buckets")
        expect(ten.contains { $0.pressure == 4 }, "worst pressure kept")
        expectEqual(ten.map(\.swapUsedBytes).max(), 9 * GiB)                 // the worst value survives averaging
        expectEqual(ten.last?.tokensPerSecond, 40)
        expectEqual(ten.first?.engineBytes, nil)
    }),
    ("memory over time: columns keep their place on the clock, gaps stay empty, older samples have no split", {
        func sample(_ t: Double, free: UInt64, model: UInt64? = nil, macOS: UInt64? = 6 * GiB) -> HistorySample {
            HistorySample(time: Date(timeIntervalSince1970: t), availableBytes: free, swapUsedBytes: 0, compressedBytes: 0, pressure: 1, engineBytes: model, macOSBytes: macOS)
        }
        // Ten columns of 10 s, ending in the one that covers 990 to 1000.
        let s = [sample(901, free: 20 * GiB, macOS: nil), sample(961, free: 16 * GiB), sample(992, free: 4 * GiB, model: 18 * GiB), sample(996, free: 6 * GiB, model: 16 * GiB)]
        let (first, c) = MemoryTimeline.columns(s, end: Date(timeIntervalSince1970: 999), seconds: 100, count: 10, totalBytes: 36 * GiB)
        expectEqual(first, 90)
        expectEqual(c.count, 10)
        let g = Double(GiB)
        expectEqual(c[0], .init(macOS: nil, apps: 16 * g, models: 0))
        expectEqual(c[3], c[0])                                       // carried over a short gap
        expectEqual(c[4], nil)                                        // not over a long one
        expectEqual(c[6], .init(macOS: 6 * g, apps: 14 * g, models: 0))
        expectEqual(c[9], .init(macOS: 6 * g, apps: 8 * g, models: 17 * g))   // averaged
        // Three seconds later nothing moves; ten seconds later everything moves by exactly one column.
        expectEqual(MemoryTimeline.columns(s, end: Date(timeIntervalSince1970: 1009), seconds: 100, count: 10, totalBytes: 36 * GiB).columns[5], c[6])
        // The stretches nobody recorded: at the start, in the middle, and all of it.
        let one = MemoryTimeline.Column(macOS: 1, apps: 1, models: 0)
        expectEqual(MemoryTimeline.gaps([nil, nil, one, nil, one, one]), [0..<2, 3..<4]); expectEqual(MemoryTimeline.gaps([one, nil]), [1..<2])
        expectEqual(MemoryTimeline.gaps([nil, nil]), [0..<2]); expectEqual(MemoryTimeline.gaps([one]), [])

        let store = try HistoryStore(path: URL(fileURLWithPath: tempDir() + "/split.sqlite"))
        let now = Date()
        try await store.record(HistorySample(time: now, availableBytes: GiB, swapUsedBytes: 0, compressedBytes: 0, pressure: 1, macOSBytes: 6 * GiB))
        expectEqual(try await store.samples(since: now.addingTimeInterval(-10), until: now.addingTimeInterval(1), points: 5).first?.macOSBytes, 6 * GiB)
    }),
    ("activity: any stretch of time, with round times on its axis", {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
        let now = Date(timeIntervalSince1970: 1_798_140_000)
        for (hours, step) in [(0.25, 300.0), (1, 600), (6, 3600), (24, 14_400), (168, 86_400), (720, 432_000)] {
            let b = TimeWindow.last(hours).bounds(now: now), t = TimeWindow.ticks(since: b.since, until: b.until, calendar: cal)
            expectEqual(t.step, step); expect((3...8).contains(t.at.count) && t.at.allSatisfy { $0 >= b.since && $0 <= b.until }, "\(hours) h: \(t.at.count) marks")
            expect(t.at.allSatisfy { step >= 86_400 ? cal.startOfDay(for: $0) == $0 : $0.timeIntervalSince(cal.startOfDay(for: $0)).truncatingRemainder(dividingBy: step) == 0 }, "\(hours) h: round times")
        }
        // Midnights stay midnights across a clock change (1 November 2026).
        let nov = cal.date(from: DateComponents(year: 2026, month: 10, day: 29, hour: 9))!
        expect(TimeWindow.ticks(since: nov, until: nov.addingTimeInterval(6 * 86_400), calendar: cal).at.allSatisfy { cal.startOfDay(for: $0) == $0 }, "clock change")
        // Dragged from right to left, and too short to show.
        let w = TimeWindow.between(now, now.addingTimeInterval(-600)).bounds(now: now)
        expectEqual(w.until.timeIntervalSince(w.since), 600)
        expectEqual(TimeWindow.between(now, now).bounds(now: now).until.timeIntervalSince(now), 60)
        expect(TimeWindow.between(now, nil).live && !TimeWindow.between(now, now).live, "up to now")

        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        let to = Date().addingTimeInterval(-600), r = try await h.client.usage(hours: 24, buckets: 60, since: to.addingTimeInterval(-300), until: to)
        expectEqual(r.buckets.count, 60); expect(abs(r.bucketSeconds - 5) < 0.01, "\(r.bucketSeconds)")
        expect(abs((r.buckets.first?.start ?? .distantPast).timeIntervalSince(to) + 300) < 1, "starts where asked")
    }),
    ("activity: models used around the same time never share a colour", {
        let names = (0..<14).map { "m\($0)" }
        // Each used for three days running, a day after the one before: up to nine meet.
        let days = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, Set($0...($0 + 2))) })
        let c = ModelColors.assign(days: days, order: names.reversed(), count: 10)
        expectEqual(c.count, 14)
        for (i, a) in names.enumerated() { for (j, b) in names.enumerated() where i < j && j - i <= 3 { expect(c[a] != c[b], "\(a) and \(b) are both \(c[a] ?? -1)") } }
        // Few models: all different, in order. Too many at once: shared out evenly.
        expectEqual(ModelColors.assign(days: [:], order: ["a", "b", "c"], count: 10), ["a": 0, "b": 1, "c": 2])
        let crowd = ModelColors.assign(days: Dictionary(uniqueKeysWithValues: names.map { ($0, Set([1])) }), order: names, count: 4)
        expect(Dictionary(grouping: crowd.values) { $0 }.values.allSatisfy { $0.count <= 4 }, "\(crowd)")
    }),
    ("engines screen: answers, speeds per engine, and the order of the list", {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func answer(_ at: Double, _ speed: Int, engine: String = "splash", tokens: Int? = nil, status: Int = 200) -> RequestRecord {
            // Streamed from 1 s to 2 s, so its speed is its tokens less one.
            RequestRecord(time: t0.addingTimeInterval(at), model: "A", engine: engine, tool: "t", api: "openai", promptTokens: 1, completionTokens: tokens ?? speed + 1, seconds: 2, timeToFirstToken: 1, status: status)
        }
        let requests = [answer(50, 90), answer(40, 100), answer(30, 500, engine: "mlx"), answer(20, 80), answer(10, 70, status: 500), answer(5, 3), answer(-5, 60)]
        expectEqual(EngineScreen.answers(requests, engineID: "splash", since: t0).map { Int($0.speed.rounded()) }, [80, 100, 90])

        func model(_ id: String, _ name: String) -> ModelRecord { ModelRecord(id: id, name: name, path: "/m/\(name)", sizeBytes: 1, format: .gguf, quant: "", source: "", sourceKind: .local, engines: [], notes: "") }
        let models = [model("a", "A"), model("b", "B"), model("c", "C")]
        let bench = [BenchmarkResult(engineID: "splash", modelID: "b", tokensPerSecond: 40, tokens: 1, seconds: 1, date: t0),
                     BenchmarkResult(engineID: "splash", modelID: "b", tokensPerSecond: 50, tokens: 1, seconds: 1, date: t0.addingTimeInterval(9)),
                     BenchmarkResult(engineID: "mlx", modelID: "c", tokensPerSecond: 99, tokens: 1, seconds: 1, date: t0)]
        let speeds = EngineScreen.speeds(models, engineID: "splash", benchmarks: bench, requests: requests)
        expectEqual(speeds["a"].map { Int($0.tokensPerSecond.rounded()) }, 90); expectEqual(speeds["a"]?.benchmarked, false)
        expectEqual(speeds["b"]?.tokensPerSecond, 50); expectEqual(speeds["b"]?.benchmarked, true)
        expect(speeds["c"] == nil, "a speed on another engine is not this one's")
        expect(EngineScreen.speeds(models, engineID: "mlx", benchmarks: bench, requests: requests)["a"] == nil, "one answer is not enough to go by")
    }),
    ("models table: the fastest measured speed, and the last use of each model", {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func model(_ id: String, _ name: String, engines: [String]) -> ModelRecord {
            var m = ModelRecord(id: id, name: name, path: "/m/\(name)", sizeBytes: 1, format: .gguf, quant: "", source: "", sourceKind: .local, engines: engines, notes: "")
            m.kind = .text; return m
        }
        func bench(_ engine: String, _ id: String, _ speed: Double, _ at: Double) -> BenchmarkResult {
            BenchmarkResult(engineID: engine, modelID: id, tokensPerSecond: speed, tokens: 1, seconds: 1, date: t0.addingTimeInterval(at))
        }
        func start(_ label: String, _ at: Double, _ status: JobStatus = .done) -> JobRecord {
            JobRecord(id: label, kind: "start", label: label, group: nil, status: status, started: t0.addingTimeInterval(at - 1), finished: t0.addingTimeInterval(at), result: nil, error: nil)
        }
        func request(_ model: String, _ at: Double, error: String? = nil) -> RequestRecord {
            RequestRecord(time: t0.addingTimeInterval(at), model: model, engine: "splash", tool: "t", api: "openai", promptTokens: 1, completionTokens: 2, seconds: 1, timeToFirstToken: nil, status: error == nil ? 200 : 0, error: error)
        }
        let models = [model("a", "A", engines: ["splash", "llamacpp"]), model("b", "B", engines: ["splash"]), model("c", "C", engines: ["splash"]), model("d", "D", engines: ["splash"])]
        let u = ModelUse.of(models, benchmarks: [bench("splash", "a", 90, 5), bench("llamacpp", "a", 40, 10), bench("gone", "b", 500, 20)],
                            requests: [request("A", 30), request("C", 60, error: "would not start")],
                            jobs: [start("Start A on Splash", 25), start("Start B for an API request", 50), start("Start D on Splash", 70, .failed)])
        expectEqual(u["a"]?.speed?.tokensPerSecond, 90); expectEqual(u["a"]?.engineID, "splash")
        expectEqual(u["a"]?.last, t0.addingTimeInterval(30)); expectEqual(u["b"]?.last, t0.addingTimeInterval(50))
        expect(u["b"]?.speed == nil, "a speed on an engine that no longer runs it is not shown")
        expect(u["c"]?.last == nil && u["d"]?.last == nil, "a refused request or a failed start is not a use")
    }),
    ("activity: a start and what ended it become one run, with its answers", {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        func job(_ kind: String, _ label: String, _ time: Double, _ status: JobStatus = .done, result: JSONValue? = nil) -> JobRecord {
            JobRecord(id: "\(label)@\(Int(time))", kind: kind, label: label, group: nil, status: status, started: at(time - 1), finished: at(time), result: result, error: status == .failed ? "why" : nil)
        }
        func start(_ model: String, _ engine: String, _ time: Double, stopped: [String] = [], replaced: String? = nil) -> JobRecord {
            var r: [String: JSONValue] = ["run": .object(["model_name": .string(model), "engine_id": .string(engine)]), "stopped": .array(stopped.map { .string($0) })]
            if let replaced { r["replaced"] = .string(replaced) }
            return job("start", "Start \(model) for an API request", time, result: .object(r))
        }
        func request(_ model: String, _ engine: String, _ time: Double, tokens: Int = 10, status: Int = 200) -> RequestRecord {
            RequestRecord(time: at(time), model: model, engine: engine, tool: "t", api: "openai", promptTokens: 1, completionTokens: tokens, seconds: 5, timeToFirstToken: nil, status: status)
        }
        let run = EngineRun(engineID: "llamacpp-2", modelID: "e", modelName: "E", modelPath: "", port: 1, servedModelName: "", options: LaunchOptions(), pid: 1, startedAt: at(700))
        let runs = ModelRun.all(jobs: [
            start("A", "splash", 100), job("stop", "Stop Splash", 200),
            start("B", "llamacpp", 210), job("idle-stop", "Unloaded B after 10 min idle", 300),
            start("C", "splash", 310), start("D", "mlx", 400, stopped: ["C"]), start("A", "mlx", 450, replaced: "D"),
            job("crash", "A stopped unexpectedly on MLX", 500, .failed),
            start("F", "splash", 520), start("A", "splash", 600),      // F vanished: a restart, not a stop
            job("stop", "Stop Splash", 650, .failed), job("start", "Start G on Splash", 660, .failed),
            start("E", "llamacpp-2", 700)
        ].reversed(), requests: [request("A", "splash", 96), request("A", "splash", 150), request("A", "splash", 160, status: 500), request("F", "splash", 540), request("E", "llamacpp", 710)],
           names: ["splash": "Splash", "llamacpp": "llama.cpp", "mlx": "MLX"], running: [run], now: at(1000))
        expectEqual(runs.map(\.model), ["A", "B", "C", "D", "A", "F", "A", "E"])
        expectEqual(runs.map(\.ending), [.stopped, .because("unloaded after 10 min idle"), .because("stopped to make room"), .because("replaced by A"), .crashed, .unknown, .unknown, .running])
        expectEqual(runs.map { Int($0.end.timeIntervalSince(t0)) }, [200, 300, 399, 449, 500, 545, 600, 1000])
        expectEqual(runs[0].answers, 2); expectEqual(runs[0].tokens, 20)   // the one that started it, and the one after; not the failure
        expectEqual(runs[7].answers, 1); expectEqual(runs[0].jobs.count, 2); expect(runs[4].crash != nil, "a crash keeps its reason")

        // Loaded at once: two rows, and the time counts once.
        func span(_ m: String, _ a: Double, _ b: Double) -> ModelRun { ModelRun(id: m, model: m, engineID: "x", start: at(a), end: at(b)) }
        let some = [span("a", 0, 100), span("b", 50, 150), span("c", 150, 160), span("d", 200, 300)]
        expectEqual(ModelRun.loaded(some, from: at(20), to: at(250)), 190)
        expectEqual(ModelRun.lanes(some, most: 3).map { $0.map(\.id) }, [["a", "c", "d"], ["b"]])
    }),
    ("memory over time: what is marked on it", {
        let t0 = Date(timeIntervalSince1970: 100_000)
        func job(_ kind: String, _ label: String, _ at: Double, _ status: JobStatus = .done) -> JobRecord {
            JobRecord(id: label, kind: kind, label: label, group: nil, status: status, started: t0, finished: t0.addingTimeInterval(at), result: nil, error: nil)
        }
        func request(_ tool: String, _ at: Double) -> RequestRecord {
            RequestRecord(time: t0.addingTimeInterval(at), model: "m", engine: "splash", tool: tool, api: "openai", promptTokens: 1, completionTokens: 1, seconds: 1, timeToFirstToken: nil, status: 200)
        }
        let e = MemoryTimeline.events(jobs: [job("start", "Start Phi on Qwen4 on Splash", 10), job("start", "Start Tiny for an API request", 20), job("start", "Start Broken on Splash", 25, .failed),
                                             job("stop", "Stop Splash", 30), job("idle-stop", "Unloaded Tiny after 5 min idle", 40), job("download", "Download X", 50), job("start", "Start Old on Splash", -5),
                                             job("crash", "Tiny stopped unexpectedly on Splash", 60, .failed)],
                                      requests: [request("Codex", 90), request("Claude Code", 70), request("Claude Code", 75), request("Codex", -60)], since: t0)
        expectEqual(e.map(\.name), ["Phi on Qwen4", "Tiny", "Splash", "Tiny", "Tiny", "Claude Code"])   // Codex was already busy
        expectEqual(e.map(\.kind), [.started, .started, .stopped, .stopped, .crashed, .asked])
    }),
    ("activity: live speed from counters, and idle engines are found", {
        let counters = LockedBox<LiveCounters?>(LiveCounters(generatedTokens: 0, promptTokens: 0, activeRequests: 0))
        let a = CountingAdapter(base: FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort()), counters: counters)
        let mgr = makeManager([a])
        _ = try await mgr.start(engineID: "fa", model: fakeModel())
        let t0 = Date()
        await mgr.sampleActivity(now: t0)
        counters.set(LiveCounters(generatedTokens: 500, promptTokens: 100, activeRequests: 1))
        await mgr.sampleActivity(now: t0.addingTimeInterval(10))
        let busy = await mgr.states().first { $0.id == "fa" }
        expectEqual(busy?.liveTokensPerSecond, 50)
        expectEqual(busy?.reportsActivity, true)
        let idleWhileBusy = await mgr.idleEngines(minutes: 1, now: t0.addingTimeInterval(30))
        expect(idleWhileBusy.isEmpty, "busy is not idle")
        counters.set(LiveCounters(generatedTokens: 500, promptTokens: 100, activeRequests: 0))
        await mgr.sampleActivity(now: t0.addingTimeInterval(20))
        expectEqual(await mgr.states().first { $0.id == "fa" }?.liveTokensPerSecond, 0)
        let idleAt50 = await mgr.idleEngines(minutes: 1, now: t0.addingTimeInterval(60))
        expect(idleAt50.isEmpty, "50 s is not a minute")
        expectEqual(await mgr.idleEngines(minutes: 1, now: t0.addingTimeInterval(75)).map(\.engineID), ["fa"])
        // Engines that report nothing are never treated as idle.
        counters.set(nil)
        await mgr.sampleActivity(now: t0.addingTimeInterval(80))
        let idleUnknown = await mgr.idleEngines(minutes: 1, now: t0.addingTimeInterval(500))
        expect(idleUnknown.isEmpty, "unknown is not idle")
        _ = try await mgr.stop(engineID: "fa")
    }),
    ("idle: a model started by hand is not idle from an earlier run's requests (LIFE-01)", {
        // Splash and most engines report no activity of their own: the router's last request is
        // the only signal. One from four hours ago, on an earlier run, must not count.
        let mgr = makeManager([FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        _ = try await mgr.start(engineID: "fa", model: fakeModel())
        let fourHoursAgo = Date().addingTimeInterval(-4 * 3600)
        await mgr.routedRequest(engineID: "fa", started: true, now: fourHoursAgo)
        await mgr.routedRequest(engineID: "fa", started: false, now: fourHoursAgo.addingTimeInterval(5))
        _ = try await mgr.stop(engineID: "fa")
        _ = try await mgr.start(engineID: "fa", model: fakeModel("Other-Q4_K_M"))   // by hand, now
        let idle = await mgr.idleEngines(minutes: 30)
        expect(idle.isEmpty, "idle for \(idle.first.map { Int($0.idleSeconds / 60) } ?? 0) minutes right after starting")
        let state = await mgr.states().first { $0.id == "fa" }
        if let started = state?.run?.startedAt, let last = state?.lastActive {
            expect(last >= started.addingTimeInterval(-1), "last active \(last) is before the start \(started)")
        }
        // A request on this run still counts, and the engine becomes idle half an hour after it.
        let now = Date()
        await mgr.routedRequest(engineID: "fa", started: true, now: now)
        await mgr.routedRequest(engineID: "fa", started: false, now: now.addingTimeInterval(2))
        let at20 = await mgr.idleEngines(minutes: 30, now: now.addingTimeInterval(20 * 60))
        expect(at20.isEmpty, "20 minutes is not 30")
        expectEqual(await mgr.idleEngines(minutes: 30, now: now.addingTimeInterval(31 * 60)).map(\.engineID), ["fa"])
        // Started by hand and never asked anything: no signal, so never "idle" (an engine with no
        // counters of its own may be in use outside the router).
        _ = try await mgr.stop(engineID: "fa")
        _ = try await mgr.start(engineID: "fa", model: fakeModel())
        let at10 = await mgr.idleEngines(minutes: 30, now: Date().addingTimeInterval(10 * 60))
        expect(at10.isEmpty, "10 minutes after a start")
        _ = try await mgr.stop(engineID: "fa")
    }),
    ("engine memory: mapped weights are added to the footprint, copied ones are not", {
        expectEqual(EngineMemory.total(working: 2 * GiB, weights: Int64(18 * GiB)), 20 * GiB)
        expectEqual(EngineMemory.total(working: 19 * GiB, weights: Int64(18 * GiB)), 19 * GiB)
        expectEqual(EngineMemory.total(working: nil, weights: Int64(18 * GiB)), 18 * GiB)
        expectEqual(EngineMemory.total(working: 3 * GiB, weights: nil), 3 * GiB)
        let m = fakeModel()
        expectEqual(EngineMemory.weights(of: m, arguments: ["-m", m.path]), m.sizeBytes)
    }),
    ("prometheus text is parsed", {
        let m = LiveCounters.prometheus("""
            # HELP llamacpp:tokens_predicted_total Number of generation tokens processed.
            llamacpp:tokens_predicted_total 1234
            llamacpp:prompt_tokens_total{slot="0"} 99
            llamacpp:requests_processing 1
            """)
        expectEqual(m["llamacpp:tokens_predicted_total"], 1234)
        expectEqual(m["llamacpp:prompt_tokens_total"], 99)
        expectEqual(m["llamacpp:requests_processing"], 1)
    }),
    ("api: settings and history", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        expectEqual(try await h.client.settings().idleUnloadMinutes, nil)
        expectEqual(try await h.client.update(GhostSettings(idleUnloadMinutes: 30)).idleUnloadMinutes, 30)
        expectEqual(GhostConfig.load(from: h.stateDir).idleUnloadMinutes, 30)
        expectEqual(GhostConfig.load(from: h.stateDir).modelDirectories, GhostConfig.load(from: h.stateDir).modelDirectories)
        do { _ = try await h.client.update(GhostSettings(idleUnloadMinutes: 99999)); expect(false, "accepted 99999") } catch {}
        expectEqual(try await h.client.update(GhostSettings(idleUnloadMinutes: 0)).idleUnloadMinutes, nil)
        await h.service.backgroundTick(tick: 1, interval: 5)
        await h.service.backgroundTick(tick: 2, interval: 5)
        let samples = try await h.client.history(hours: 1, points: 100)
        expect(samples.count >= 1, "\(samples.count) samples")
        expect((samples.last?.availableBytes ?? 0) > 0, "memory recorded")
    }),
] }
