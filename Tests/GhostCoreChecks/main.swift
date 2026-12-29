import Darwin
import Foundation
import GhostCore

// Checks ported from the original Python prototype, plus new ones.
// Run all: swift run GhostCoreChecks    Run some: swift run GhostCoreChecks supervisor

let checks: [Check] = [
    ("quant labels", {
        expectEqual(Quant.guess("Qwen4-35B-A3B-Fable-Q4_K_M.gguf"), "Q4_K_M")
        expectEqual(Quant.guess("engram-IQ4_NL.gguf_file"), "IQ4_NL")
        expectEqual(Quant.guess("model-iq4_xs.gguf"), "IQ4_XS")
        expectEqual(Quant.guess("llama-8b-Q8_0.gguf"), "Q8_0")
        expectEqual(Quant.guess("some-BF16-model"), "BF16")
        expectEqual(Quant.guess("model-f16.gguf"), "F16")
        expectEqual(Quant.guess("Qwen3.6-35B-A3B-UD-Q4_K_XL.gguf"), "Q4_K_XL")
        expectEqual(Quant.guess("mlx-community/Qwen4-35B-A3B-4bit"), "4-bit")
        expectEqual(Quant.guess("thing-8-bit"), "8-bit")
        expectEqual(Quant.guess("plain-model"), "")
        expectEqual(Quant.guess(""), "")
    }),

    ("registry scans folders, LM Studio and the Hugging Face cache", {
        let t = tempDir()
        writeFile(t + "/local/a/Model-A-Q4_K_M.gguf", bytes: 2000)
        writeFile(t + "/local/b/engram-IQ4_NL.gguf_file", bytes: 500)
        writeFile(t + "/local/readme.txt", bytes: 10)
        try FileManager.default.createDirectory(atPath: t + "/local/z", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: t + "/local/z/link.gguf", withDestinationPath: t + "/local/a/Model-A-Q4_K_M.gguf")
        writeFile(t + "/lms/unsloth/Cool-GGUF/Cool-Q8_0.gguf", bytes: 3000)
        writeFile(t + "/lms/deep/x/y/Skip-Q8_0.gguf", bytes: 3000)
        writeFile(t + "/hf/models--mlx-community--Big-4bit/snapshots/old/a.safetensors", bytes: 100)
        writeFile(t + "/hf/models--mlx-community--Big-4bit/snapshots/new/a.safetensors", bytes: 4000)
        writeFile(t + "/hf/models--mlx-community--Big-4bit/snapshots/new/b.safetensors", bytes: 1000)
        var old = [timespec(tv_sec: 1, tv_nsec: 0), timespec(tv_sec: 1, tv_nsec: 0)]
        utimensat(AT_FDCWD, t + "/hf/models--mlx-community--Big-4bit/snapshots/old", &old, 0)
        try FileManager.default.createDirectory(atPath: t + "/hf/models--empty--Repo", withIntermediateDirectories: true)
        writeFile(t + "/hf/other-dir/file", bytes: 5)

        let overrides = [t + "/local/b/engram-IQ4_NL.gguf_file": ModelOverride(source: "https://example.com/x", notes: "engram table")]
        let models = Registry.scan(ScanRoots(localDirectories: [t + "/local", t + "/missing"], huggingFaceCache: t + "/hf", lmStudioModels: t + "/lms"), overrides: overrides)
        expectEqual(models.count, 4)
        expectEqual(models.map(\.sizeBytes), models.map(\.sizeBytes).sorted(by: >))
        let by = Dictionary(uniqueKeysWithValues: models.map { ($0.name, $0) })

        let a = by["Model-A-Q4_K_M"]
        expect(a != nil, "Model-A found under its real name, not the symlink")
        expectEqual(a?.format, .gguf); expectEqual(a?.quant, "Q4_K_M"); expectEqual(a?.sizeBytes, 2000)
        expectEqual(a?.sourceKind, .local); expectEqual(a?.engines, ["llama.cpp", "splash"])
        expect(a?.id.split(separator: "-").first?.count == 8, "id starts with 8 hex chars")

        let e = by["engram-IQ4_NL"]
        expectEqual(e?.notes, "engram table"); expectEqual(e?.source, "https://example.com/x"); expectEqual(e?.quant, "IQ4_NL")

        let c = by["Cool-Q8_0"]
        expectEqual(c?.source, "https://huggingface.co/unsloth/Cool-GGUF"); expectEqual(c?.sourceKind, .lmstudio)

        let h = by["mlx-community/Big-4bit"]
        expectEqual(h?.format, .safetensors); expectEqual(h?.sizeBytes, 5000); expectEqual(h?.quant, "4-bit")
        expectEqual(h?.sourceKind, .huggingface); expect(h?.path.hasSuffix("/new") == true, "newest snapshot chosen")

        expectEqual(Registry.scan(ScanRoots()).count, 0)
        expectEqual(Files.size(atPath: t + "/nope"), 0)
        expectEqual(Files.size(atPath: t + "/local/readme.txt"), 10)
    }),

    ("registry follows Hugging Face blob symlinks for sizes", {
        let t = tempDir()
        writeFile(t + "/hf/models--o--r/blobs/abc", bytes: 7000)
        try FileManager.default.createDirectory(atPath: t + "/hf/models--o--r/snapshots/s1", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: t + "/hf/models--o--r/snapshots/s1/model.safetensors", withDestinationPath: "../../blobs/abc")
        let m = Registry.scan(ScanRoots(huggingFaceCache: t + "/hf"))
        expectEqual(m.first?.sizeBytes, 7000)
    }),

    ("model ids are stable and readable", {
        let id1 = Registry.modelID(path: "/x/y.gguf", name: "Qwen4 35B · Q4_K_M!!")
        expectEqual(id1, Registry.modelID(path: "/x/y.gguf", name: "Qwen4 35B · Q4_K_M!!"))
        expect(id1.hasSuffix("-qwen4-35b-q4-k-m"), id1)
    }),

    ("memory figures come from the kernel and add up", {
        let m = SystemStats.memory()
        expect(m.totalBytes > 1_000_000_000, "total \(m.totalBytes)")
        expect(m.availableBytes > 0 && m.availableBytes <= m.totalBytes, "available \(m.availableBytes)")
        expect(m.wiredBytes > 0 && m.wiredBytes < m.totalBytes, "wired \(m.wiredBytes)")
        expect(m.swapUsedBytes <= m.swapTotalBytes || m.swapTotalBytes == 0, "swap")
        expect(m.pressure != .unknown, "pressure level readable")
    }),

    ("ports: open and closed", {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_addr.s_addr = inet_addr("127.0.0.1"); addr.sin_port = 0
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 1)
        var bound = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        let port = Int(UInt16(bigEndian: bound.sin_port))
        expect(Ports.isOpen(port), "listening port reported open")
        close(fd)
        expect(!Ports.isOpen(port), "closed port reported closed")
        expect(!Ports.isOpen(0) && !Ports.isOpen(70000), "invalid ports are closed")
    }),

    ("processes: matching reads full arguments and excludes this process", {
        let sup = Supervisor(stateDirectory: URL(fileURLWithPath: tempDir()))
        let p = try await sup.launch(key: "sleeper", spec: LaunchSpec(executable: "sleep", arguments: ["47.123"]))
        try await Task.sleep(nanoseconds: 300_000_000)
        expect(Processes.pids(matching: "^([^ ]*/)?sleep 47\\.123$").contains(p.pid), "found by anchored pattern")
        expect(Processes.pids(matching: "zz_no_such_process_9137").isEmpty, "no false matches")
        expect(!Processes.pids(matching: ".").contains(getpid()), "never matches itself")
        expect(Processes.startTime(p.pid) == p.startTime, "start time recorded")
        expect((Processes.footprint(p.pid) ?? 0) > 0, "footprint readable")
        _ = await sup.stop(key: "sleeper", grace: 2)
    }),

    ("supervisor: stop kills the whole process group, including helper processes", {
        let sup = Supervisor(stateDirectory: URL(fileURLWithPath: tempDir()))
        // Unique durations per run, so leftovers from an earlier failed run cannot affect this one.
        let tag = "\(Int.random(in: 100...899)).\(Int.random(in: 10...99))"
        let p = try await sup.launch(key: "family", spec: LaunchSpec(executable: "/bin/sh", arguments: ["-c", "sleep \(tag)1 & sleep \(tag)2 & wait"]))
        try await Task.sleep(nanoseconds: 400_000_000)
        let pattern = "^([^ ]*/)?sleep \(tag.replacingOccurrences(of: ".", with: "\\."))[12]$"
        let kids = Processes.pids(matching: pattern)
        expectEqual(kids.count, 2)
        let r = await sup.stop(key: "family", grace: 3)
        expect(r.stopped, "stopped")
        expect(!r.forced, "children received SIGTERM and exited gracefully (no SIGKILL needed)")
        try await Task.sleep(nanoseconds: 200_000_000)
        let left = Processes.pids(matching: pattern)
        expect(left.isEmpty, "helper processes are gone")
        for pid in left { kill(pid, SIGKILL) }
        expect(!Processes.isAlive(p.pid), "leader gone")
        let running = await sup.running()
        expect(running.isEmpty, "nothing left running")
    }),

    ("supervisor: a process that ignores SIGTERM is killed", {
        let sup = Supervisor(stateDirectory: URL(fileURLWithPath: tempDir()))
        let p = try await sup.launch(key: "stubborn", spec: LaunchSpec(executable: "/bin/sh", arguments: ["-c", "trap '' TERM; while true; do sleep 0.2; done"]))
        try await Task.sleep(nanoseconds: 300_000_000)
        let r = await sup.stop(key: "stubborn", grace: 1)
        expect(r.stopped && r.forced, "forced after grace period: \(r)")
        expect(!Processes.isAlive(p.pid), "gone")
    }),

    ("supervisor: output goes to the log and exit codes are recorded", {
        let sup = Supervisor(stateDirectory: URL(fileURLWithPath: tempDir()))
        _ = try await sup.launch(key: "talker", spec: LaunchSpec(executable: "/bin/sh", arguments: ["-c", "echo hello-out; echo hello-err >&2; exit 3"], environment: ["GS_TEST": "1"]))
        for _ in 0..<40 { if await sup.exitCode("talker") != nil { break }; try await Task.sleep(nanoseconds: 50_000_000) }
        let code = await sup.exitCode("talker")
        expectEqual(code, 3)
        let log = await sup.logTail("talker")
        expect(log.contains("hello-out") && log.contains("hello-err"), "log: \(log)")
        let running = await sup.running()
        expect(running.isEmpty, "exited process not reported as running")
    }),

    ("supervisor: clear errors for missing programs and double starts", {
        let sup = Supervisor(stateDirectory: URL(fileURLWithPath: tempDir()))
        do { _ = try await sup.launch(key: "x", spec: LaunchSpec(executable: "definitely-not-a-program-9137")); expect(false, "should throw") }
        catch let e as SupervisorError { expect(e.localizedDescription.contains("Cannot find"), e.localizedDescription) }
        _ = try await sup.launch(key: "once", spec: LaunchSpec(executable: "sleep", arguments: ["30"]))
        do { _ = try await sup.launch(key: "once", spec: LaunchSpec(executable: "sleep", arguments: ["30"])); expect(false, "second start should throw") }
        catch SupervisorError.alreadyRunning(let k) { expectEqual(k, "once") }
        _ = await sup.stop(key: "once", grace: 2)
    }),

    ("supervisor: a restarted helper re-adopts its processes and ignores stale records", {
        let dir = URL(fileURLWithPath: tempDir())
        let first = Supervisor(stateDirectory: dir)
        let p = try await first.launch(key: "survivor", spec: LaunchSpec(executable: "sleep", arguments: ["60"]))
        _ = try await first.launch(key: "short", spec: LaunchSpec(executable: "/usr/bin/true"))
        try await Task.sleep(nanoseconds: 300_000_000)

        let second = Supervisor(stateDirectory: dir)
        let adopted = await second.adoptPrevious()
        expectEqual(adopted.map(\.key), ["survivor"])
        expectEqual(adopted.first?.pid, p.pid)
        let r = await second.stop(key: "survivor", grace: 2)
        expect(r.stopped, "adopted process can be stopped")
        try await Task.sleep(nanoseconds: 200_000_000)
        expect(!Processes.isAlive(p.pid), "gone")
    }),

    ("jobs: groups are exclusive, results and failures are recorded", {
        let jobs = JobManager(keep: 3)
        let gate = AsyncStream<Void>.makeStream()
        let a = try await jobs.submit(kind: "start", label: "Start A", group: "engine") {
            for await _ in gate.stream { break }
            return ["ok": true, "output": "fine"]
        }
        expectEqual(a.status, .running)
        do { _ = try await jobs.submit(kind: "stop", label: "Stop B", group: "engine") { .null }; expect(false, "busy group should throw") }
        catch let e as JobGroupBusy { expectEqual(e.group, "engine") }
        _ = try await jobs.submit(kind: "bench", label: "Bench", group: "bench") { ["ok": true] }
        gate.continuation.yield(())
        let doneA = await jobs.wait(for: a.id)
        expectEqual(doneA?.status, .done); expectEqual(doneA?.result?["output"]?.stringValue, "fine")

        let b = try await jobs.submit(kind: "stop", label: "Stop B", group: "engine") { ["ok": false, "error": "boom"] }
        let doneB = await jobs.wait(for: b.id)
        expectEqual(doneB?.status, .failed); expectEqual(doneB?.error, "boom")

        struct Kaput: Error, LocalizedError { var errorDescription: String? { "kaput" } }
        let c = try await jobs.submit(kind: "x", label: "Bad") { throw Kaput() }
        let doneC = await jobs.wait(for: c.id)
        expectEqual(doneC?.error, "kaput")

        let snap = await jobs.snapshot()
        expect(snap.count <= 3, "history bounded: \(snap.count)")
        expectEqual(snap.first?.id, c.id)
        let unknown = await jobs.get("nope")
        expect(unknown == nil, "unknown id")
    }),

    ("every saved or sent type survives a JSON round trip", {
        func roundTrip<T: Codable & Equatable>(_ v: T, _ label: String) {
            do {
                let data = try GhostJSON.encoder().encode(v)
                let back = try GhostJSON.decoder().decode(T.self, from: data)
                if back != v { Results.shared.fail("\(label) changed in a round trip") }
            } catch { Results.shared.fail("\(label) failed a round trip: \(error)") }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000.25)
        let opts = LaunchOptions(port: 8091, contextTokens: 16384, memoryLimitGB: 28, extraArguments: ["--x"])
        roundTrip(opts, "LaunchOptions")
        roundTrip(EngineRun(engineID: "llamacpp", modelID: "abc-model", modelName: "M", modelPath: "/m.gguf", port: 8091,
                            servedModelName: "M", options: opts, pid: 42, startedAt: now), "EngineRun")
        roundTrip(BenchmarkResult(engineID: "e", modelID: "m", tokensPerSecond: 82.4, tokens: 400, seconds: 4.85, date: now), "BenchmarkResult")
        roundTrip(ManagedProcess(key: "engine.x", pid: 1, startTime: 2, commandLine: "c", logPath: "/l", launchedAt: now), "ManagedProcess")
        roundTrip(fakeRecord(), "ModelRecord")
        roundTrip(SystemStats.memory(), "MemoryInfo")
        roundTrip(JobRecord(id: "j", kind: "start", label: "L", group: "g", status: .done, started: now, finished: now, result: ["ok": true], error: nil), "JobRecord")
    }),

    ("json values round-trip with snake_case keys", {
        let v: JSONValue = ["ok": true, "tok_s": 82.4, "stopped": ["Splash"], "error": nil]
        let data = try GhostJSON.encoder().encode(v)
        let back = try GhostJSON.decoder().decode(JSONValue.self, from: data)
        expectEqual(back, v)
        let m = SystemStats.memory()
        let text = String(decoding: try GhostJSON.encoder().encode(m), as: UTF8.self)
        expect(text.contains("\"available_bytes\"") && text.contains("\"swap_total_bytes\""), text)
    }),
]

func fakeRecord() -> ModelRecord {
    ModelRecord(id: "abcd1234-m", name: "M", path: "/m.gguf", sizeBytes: 1, format: .gguf, quant: "Q4_K_M",
                source: "", sourceKind: .local, engines: ["llama.cpp"], notes: "")
}

// `NAME` runs the checks whose name contains it; `--part 2/4` runs a quarter of them (scripts/check.sh runs all four at once).
var filter = CommandLine.arguments.dropFirst().first
var allChecks = checks + makeEngineChecks() + makeServiceChecks() + makeLibraryChecks() + makeMoreEngineChecks() + makeMagnitudeChecks() + makeMergeChecks() + makeMetricsChecks() + makeRouterChecks() + makeHubChecks() + makeWave4Checks() + makeLinkChecks() + makeSuiteChecks() + makeRecipeChecks() + makeImageChecks() + makeSpeechChecks() + makeCustomEngineChecks()
if filter == "--part" {
    let part = (CommandLine.arguments.dropFirst(2).first ?? "").split(separator: "/").compactMap { Int($0) }
    guard part.count == 2, part[1] > 0, (1...part[1]).contains(part[0]) else { print("--part needs i/n, such as 2/4"); exit(2) }
    allChecks = allChecks.enumerated().filter { $0.offset % part[1] == part[0] - 1 }.map(\.element)
    filter = nil
}
let result = await runChecks(allChecks, filter: filter)
// Engines outlive the helper that starts them on purpose; the stand-ins these checks started must not.
var children = [pid_t](repeating: 0, count: 512)
let bytes = proc_listchildpids(getpid(), &children, Int32(children.count * MemoryLayout<pid_t>.size))
for pid in children.prefix(max(0, Int(bytes))) where pid > 0 { kill(-pid, SIGKILL); kill(pid, SIGKILL) }
exit(result)
