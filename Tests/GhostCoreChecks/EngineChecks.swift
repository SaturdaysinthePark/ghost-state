import Darwin
import Foundation
import GhostCore

/// An adapter that launches the FakeEngine test binary instead of a real engine.
struct FakeAdapter: EngineAdapter {
    var id: String
    var displayName: String
    var defaultPort: Int
    var startupTimeout: Double = 15
    var healthPath = "/health"
    var fakeArguments: [String] = []
    var alongside = false
    var runsAlongside: Bool { alongside }
    var several = false
    var runsSeveral: Bool { several }
    /// Stands for an engine that is not on this Mac.
    var missing = false
    /// Can't read a model's picture part: starts only without it.
    var picturesFail = false

    static var binary: String {
        URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("FakeEngine").path
    }

    func detect() -> EngineInstall {
        missing ? EngineInstall(installed: false, executablePath: nil) : EngineInstall(installed: Files.isFile(atPath: Self.binary), executablePath: Self.binary)
    }
    func compatibility(with model: ModelRecord) -> Compatibility {
        model.format == .gguf ? .compatible : .incompatible("Fake engines only run GGUF files.")
    }
    func servedModelName(for model: ModelRecord) -> String { "fake/" + model.name }
    func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        LaunchSpec(executable: Self.binary, arguments: ["--port", String(port)] + fakeArguments + options.extraArguments
                   + (picturesFail && options.vision != false ? ["--fail-at-start", "--fail-message", "unknown projector type: muse-glimmer-9"] : []))
    }
}

/// A port no other part of this run has been given. macOS can hand the same free port out twice
/// when nothing has bound it yet (a check asking for three before starting any engine), so the
/// ports given out are remembered.
func freePort() -> Int {
    for _ in 0..<50 {
        let p = probePort()
        var fresh = false
        givenPorts.update { fresh = $0.insert(p).inserted }
        if fresh { return p }
    }
    return probePort()
}
private let givenPorts = LockedBox<Set<Int>>([])

/// A port that binds now, from 20000–39999: below the range macOS takes outgoing connections'
/// local ports from (49152 and up), so a check's own client can't grab it before the engine binds.
private func probePort() -> Int {
    for _ in 0..<200 {
        let port = Int.random(in: 20000..<40000)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if ok == 0 { return port }
    }
    return Int.random(in: 20000..<40000)
}

func fakeModel(_ name: String = "Tiny-Q4_K_M", format: ModelFormat = .gguf) -> ModelRecord {
    let path = tempDir() + "/\(name).gguf"
    writeFile(path, bytes: 1000)
    return ModelRecord(id: Registry.modelID(path: path, name: name), name: name, path: path, sizeBytes: 1000,
                       format: format, quant: "Q4_K_M", source: "", sourceKind: .local, engines: ["fake"], notes: "", kind: .text)
}

func makeManager(_ adapters: [any EngineAdapter], dir: URL = URL(fileURLWithPath: tempDir())) -> EngineManager {
    EngineManager(adapters: adapters, supervisor: Supervisor(stateDirectory: dir), stateDirectory: dir, healthInterval: 0.1)
}

func state(_ m: EngineManager, _ id: String) async -> EngineState? { await m.states().first { $0.id == id } }

func expectThrows(_ body: () async throws -> Void, _ check: (Error) -> Bool, _ message: String, file: StaticString = #fileID, line: UInt = #line) async {
    do { try await body(); Results.shared.fail("\(file):\(line) expected an error: \(message)") }
    catch { if !check(error) { Results.shared.fail("\(file):\(line) wrong error (\(message)): \(error.localizedDescription)") } }
}

func makeEngineChecks() -> [Check] { [
    ("engines: an engine command (lms load) stops when its start is cancelled (LIFE-03)", {
        let t0 = Date()
        let task = Task { try await Exec.run("/bin/sleep", ["30"], timeout: 60) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        _ = try? await task.value
        let took = Date().timeIntervalSince(t0)
        expect(took < 3, "the command ran on for \(Int(took)) s after its start was cancelled")
    }),
    ("engines: an engine that runs alongside (Apple's model) neither stops nor is stopped by others", {
        let a = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())
        var b = FakeAdapter(id: "fb", displayName: "Fake B", defaultPort: freePort()); b.alongside = true
        let c = FakeAdapter(id: "fc", displayName: "Fake C", defaultPort: freePort())
        let m = makeManager([a, b, c])
        _ = try await m.start(engineID: "fa", model: fakeModel())
        let outB = try await m.start(engineID: "fb", model: fakeModel())
        expectEqual(outB.stopped, [])                                     // A keeps running
        expectEqual(await state(m, "fa")?.status, .running)
        let outC = try await m.start(engineID: "fc", model: fakeModel())
        expectEqual(outC.stopped, ["Tiny-Q4_K_M"])                             // C replaces A, not B
        expectEqual(await state(m, "fb")?.status, .running)
        for id in ["fb", "fc"] { _ = try? await m.stop(engineID: id) }
    }),
    ("engines: start waits for health, reports running, benchmarks and stops", {
        expect(Files.isFile(atPath: FakeAdapter.binary), "FakeEngine is built (run `swift build` first)")
        let a = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort(), fakeArguments: ["--ready-after", "0.6", "--tokens", "120", "--gen-seconds", "0.3"])
        let m = makeManager([a])
        let model = fakeModel()
        let t0 = Date()
        let out = try await m.start(engineID: "fa", model: model)
        expect(Date().timeIntervalSince(t0) >= 0.5, "waited for the model to finish loading")
        expectEqual(out.stopped, [])
        expectEqual(out.run.servedModelName, "fake/Tiny-Q4_K_M")
        let s = await state(m, "fa")
        expectEqual(s?.status, .running)
        expect((s?.footprintBytes ?? 0) > 0, "memory footprint reported")
        let b = try await m.benchmark(engineID: "fa")
        expectEqual(b.tokens, 120)
        // Streamed: generation speed leaves out the wait for the first token, so it beats the overall rate.
        expect(b.tokensPerSecond > Double(b.tokens) / b.seconds, "tok/s \(b.tokensPerSecond) vs overall \(Double(b.tokens) / b.seconds)")
        expect((b.timeToFirstToken ?? 0) > 0.1 && (b.timeToFirstToken ?? 9) < b.seconds, "first token \(b.timeToFirstToken ?? -1)")
        expectEqual(b.promptTokens, 700)
        expect((b.promptTokensPerSecond ?? 0) > 0, "prompt speed")
        try await m.stop(engineID: "fa")
        let after = await state(m, "fa")
        expectEqual(after?.status, .stopped)
        expect(!Ports.isOpen(a.defaultPort), "port released")
    }),

    ("engines: starting a second engine stops the first to free memory", {
        let a = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())
        let b = FakeAdapter(id: "fb", displayName: "Fake B", defaultPort: freePort())
        let m = makeManager([a, b])
        _ = try await m.start(engineID: "fa", model: fakeModel())
        let out = try await m.start(engineID: "fb", model: fakeModel("Other"))
        expectEqual(out.stopped, ["Tiny-Q4_K_M"])
        let sa = await state(m, "fa"), sb = await state(m, "fb")
        expectEqual(sa?.status, .stopped); expectEqual(sb?.status, .running)
        // Switching the model on the same engine restarts it, and is not reported as stopping another engine.
        let again = try await m.start(engineID: "fb", model: fakeModel("Third"))
        expectEqual(again.stopped, []); expectEqual(again.run.modelName, "Third")
        try await m.stop(engineID: "fb")
    }),

    ("engines: a crash during startup is reported with the engine's own error", {
        let a = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort(), fakeArguments: ["--fail-at-start"])
        let m = makeManager([a])
        await expectThrows({ _ = try await m.start(engineID: "fa", model: fakeModel()) }, { e in
            guard case EngineError.exitedDuringStartup(_, let code, let log) = e else { return false }
            return code == 2 && log.contains("unknown model format")
        }, "exit code and log line")
        let s = await state(m, "fa")
        expectEqual(s?.status, .stopped)
    }),

    ("engines: an engine that never becomes ready times out and is cleaned up", {
        let port = freePort()
        let a = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: port, startupTimeout: 1.0, fakeArguments: ["--ready-after", "60"])
        let m = makeManager([a])
        await expectThrows({ _ = try await m.start(engineID: "fa", model: fakeModel()) }, { e in
            if case EngineError.startupTimedOut = e { return true }; return false
        }, "startup timeout")
        try await Task.sleep(nanoseconds: 300_000_000)
        expect(!Ports.isOpen(port), "the half-started engine was stopped")
    }),

    ("engines: a port taken by another program is named, and shown as external", {
        let port = freePort()
        let outsider = try await Supervisor(stateDirectory: URL(fileURLWithPath: tempDir()))
            .launch(key: "outsider", spec: LaunchSpec(executable: FakeAdapter.binary, arguments: ["--port", String(port)]))
        _ = await Ports.waitUntilOpen(port, timeout: 5)
        let a = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: port)
        let m = makeManager([a])
        let s = await state(m, "fa")
        expectEqual(s?.status, .external)
        await expectThrows({ _ = try await m.start(engineID: "fa", model: fakeModel()) }, { e in
            guard case EngineError.portInUse(let p, let by) = e else { return false }
            return p == port && by.contains("pid \(outsider.pid)")
        }, "port owner named")
        kill(outsider.pid, SIGKILL)
    }),

    ("engines: incompatible models and unknown engines are refused before launching", {
        let a = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())
        let m = makeManager([a])
        await expectThrows({ _ = try await m.start(engineID: "fa", model: fakeModel("Pic", format: .safetensors)) }, { e in
            if case EngineError.incompatible = e { return true }; return false
        }, "incompatible")
        await expectThrows({ _ = try await m.start(engineID: "nope", model: fakeModel()) }, { e in
            if case EngineError.unknownEngine = e { return true }; return false
        }, "unknown engine")
        await expectThrows({ try await m.stop(engineID: "fa") }, { e in
            if case EngineError.notRunning = e { return true }; return false
        }, "stop when nothing runs")
    }),

    ("engines: a helper that stopped mid-start leaves nothing untracked (LIFE-02)", {
        // A new helper (an app update) takes over the old one's state folder.
        let slow = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort(), startupTimeout: 30, fakeArguments: ["--ready-after", "2"])
        // 1. A start writes its run before the model has loaded, so a new helper knows what is loading.
        let dir1 = URL(fileURLWithPath: tempDir())
        let old = makeManager([slow], dir: dir1)
        let starting = Task { try await old.start(engineID: "fa", model: fakeModel()) }
        try await Task.sleep(nanoseconds: 800_000_000)
        let saved = (try? Data(contentsOf: dir1.appendingPathComponent("runs.json"))).flatMap { try? GhostJSON.decoder().decode([String: EngineRun].self, from: $0) }
        expectEqual(saved?["fa"]?.ready, false)
        _ = try await starting.value
        let done = (try? Data(contentsOf: dir1.appendingPathComponent("runs.json"))).flatMap { try? GhostJSON.decoder().decode([String: EngineRun].self, from: $0) }
        expect(done?["fa"]?.ready != false, "ready once it answers")
        _ = try await old.stop(engineID: "fa")

        // 2. The old helper went away while the model loaded: the new one finishes the start.
        let dir2 = URL(fileURLWithPath: tempDir())
        let sup = Supervisor(stateDirectory: dir2)
        let port = freePort()
        let p = try await sup.launch(key: "engine.fa", spec: LaunchSpec(executable: FakeAdapter.binary, arguments: ["--port", String(port), "--ready-after", "2"]))
        var pending = EngineRun(engineID: "fa", modelID: "m", modelName: "Tiny-Q4_K_M", modelPath: "/x.gguf", port: port,
                                servedModelName: "fake/Tiny", options: LaunchOptions(), pid: p.pid, startedAt: Date())
        pending.ready = false
        try Files.writeAtomically(try GhostJSON.encoder().encode(["fa": pending]), to: dir2.appendingPathComponent("runs.json"))
        let new = makeManager([slow], dir: dir2)
        await new.restore()
        expectEqual(await state(new, "fa")?.status, .starting)
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let taken = await state(new, "fa")
        expectEqual(taken?.status, .running)
        expectEqual(taken?.run?.pid, p.pid)
        _ = try await new.stop(engineID: "fa")
        expect(!Processes.isAlive(p.pid), "stopped by the new helper")

        // 3. An engine process with no run at all (an older helper's): stopped, never left holding memory.
        let dir3 = URL(fileURLWithPath: tempDir())
        let orphan = try await Supervisor(stateDirectory: dir3).launch(key: "engine.fa", spec: LaunchSpec(executable: FakeAdapter.binary, arguments: ["--port", String(freePort())]))
        let third = makeManager([slow], dir: dir3)
        await third.restore()
        // Its real parent, the old helper, is gone and macOS reaps it; here this program launched it, so it reaps.
        var gone = false
        for _ in 0..<20 where !gone {
            try await Task.sleep(nanoseconds: 300_000_000)
            var status: Int32 = 0
            _ = waitpid(orphan.pid, &status, WNOHANG)
            gone = !Processes.isAlive(orphan.pid)
        }
        expect(gone, "untracked engine \(orphan.pid) left running")
        if Processes.isAlive(orphan.pid) { kill(orphan.pid, SIGKILL) }
    }),

    ("engines: a crash after startup is detected and explained", {
        let a = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort(), fakeArguments: ["--exit-after", "0.8", "--exit-code", "9"])
        let m = makeManager([a])
        _ = try await m.start(engineID: "fa", model: fakeModel())
        try await Task.sleep(nanoseconds: 1_300_000_000)
        let s = await state(m, "fa")
        expectEqual(s?.status, .stopped)
        expect(s?.lastExit?.contains("exited with code 9") == true, "last exit: \(s?.lastExit ?? "nil")")
        let log = await m.logs(engineID: "fa")
        expect(log.contains("crashing with 9"), "log kept after the crash")
    }),

    ("engines: a restarted helper re-adopts a running engine", {
        let dir = URL(fileURLWithPath: tempDir())
        let a = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())
        let first = makeManager([a], dir: dir)
        let out = try await first.start(engineID: "fa", model: fakeModel())
        let second = makeManager([a], dir: dir)
        await second.restore()
        let s = await state(second, "fa")
        expectEqual(s?.status, .running)
        expectEqual(s?.run?.pid, out.run.pid)
        let b = try await second.benchmark(engineID: "fa")
        expect(b.tokens > 0, "adopted engine answers")
        try await second.stop(engineID: "fa")
        expect(!Processes.isAlive(out.run.pid), "adopted engine stopped")
    }),

    ("engines: llama.cpp and Splash adapters build correct commands", {
        let dir = tempDir()
        writeFile(dir + "/Qwen4-Q4_K_M.gguf", bytes: 10)
        writeFile(dir + "/engram/Qwen4-engram-IQ4_NL.gguf_file", bytes: 10)
        let split = Registry.scan(ScanRoots(localDirectories: [dir])).first { $0.name == "Qwen4-Q4_K_M" }!
        let engram = Registry.scan(ScanRoots(localDirectories: [dir])).first { $0.name.contains("engram") }!
        let llama = LlamaCppAdapter(), splash = SplashAdapter()

        let spec = try llama.launchSpec(for: split, port: 8091, options: LaunchOptions(contextTokens: 8192))
        let args = spec.arguments.joined(separator: " ")
        expect(args.contains("-m \(split.path)") && args.contains("--port 8091") && args.contains("--host 127.0.0.1"), args)
        expect(args.contains("-c 8192") && args.contains("--ple \(dir)/engram/Qwen4-engram-IQ4_NL.gguf_file"), args)
        expect(!llama.compatibility(with: engram).isCompatible, "engram is not a model")
        expect(!splash.compatibility(with: split).isCompatible, "Splash refuses split engram models")

        let merged = fakeModel("Merged-Q4_K_M")
        expect(splash.compatibility(with: merged).isCompatible, "Splash accepts a plain GGUF")
        let s = try splash.launchSpec(for: merged, port: 8000, options: LaunchOptions(contextTokens: 65536, memoryLimitGB: 28)).arguments.joined(separator: " ")
        expect(s.contains("serve --model local/merged-q4_k_m --model-dir \(merged.path)") && s.contains("--max-context 64K") && s.contains("--max-memory 28G"), s)
    }),
]
}
