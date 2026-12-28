import Foundation
import GhostCore

private func mine(_ options: String, name: String = "Mine", program: String = FakeAdapter.binary) -> CustomEngine {
    CustomEngine(name: name, program: program, arguments: "--model {model} --port {port} " + options)
}
private func marks(_ t: EngineTest?) -> [String] { t?.steps.map { "\($0.mark.rawValue): \($0.title)" } ?? [] }

func makeCustomEngineChecks() -> [Check] { [
    ("own engine: start options are split as a shell would, and filled in", {
        expectEqual(CustomEngine.words(#"-m {model}  --name "my engine" a\ b '' 'x"y'"#), ["-m", "{model}", "--name", "my engine", "a b", "", #"x"y"#])
        expectEqual(CustomEngine.words("--a 'b"), nil)
        let e = CustomEngine(arguments: "{model} --port {port} --ctx={context}")
        // A path is one word, and nothing in it is filled in or run.
        expectEqual(e.expand(model: "/m/a {port} $(x)/q.gguf", port: 8400, context: 4096), ["/m/a {port} $(x)/q.gguf", "--port", "8400", "--ctx=4096"])
    }),
    ("own engine: what is missing is said before it can be tried", {
        func problem(_ change: (inout CustomEngine) -> Void) -> String { var e = mine(""); change(&e); return e.problem ?? "" }
        expectEqual(problem { _ in }, "")
        expect(problem { $0.program = "" }.contains("Choose"), "no program")
        expect(problem { $0.program = "/no/such" }.contains("no program at"), "not there")
        expect(problem { $0.program = "/Applications" }.contains("folder"), "a folder")
        expect(problem { $0.arguments = "--port {port}" }.contains("{model}"), "no model")
        expect(problem { $0.arguments = "{model}" }.contains("{port}"), "no port")
        expect(problem { $0.formats = [] }.contains("Tick"), "no files")
    }),
    ("own engine: ids and ports are its own, and it reads only the kinds given", {
        let a = mine("", name: "llama.blood").ready(besides: [], taken: []), b = mine("", name: "Llama Blood").ready(besides: [a], taken: [])
        expectEqual(a.id, "my-llamablood"); expectEqual(b.id, "my-llamabloodx2")
        expect(a.port != b.port, "two ports")
        expectEqual(mine("", name: "2").ready(besides: [], taken: []).id, "my-engine2")
        var kinds = a; kinds.kinds = ["qwen3"]
        var m = fakeModel(); m.architecture = "qwen3"
        expect(kinds.reads(m), "qwen3"); m.architecture = "qwen35"; expect(!kinds.reads(m), "not qwen35")
        m.format = .safetensors; m.architecture = "Qwen3ForCausalLM"; expect(!kinds.reads(m), "not ticked")
        kinds.formats = ["gguf", "mlx"]; expect(kinds.reads(m), "MLX"); m.architecture = "Qwen3MoeForCausalLM"; expect(!kinds.reads(m), "another class")
    }),
    ("own engine: a try starts it, asks a question and stops it", {
        let t = EngineTester(stateDirectory: URL(fileURLWithPath: tempDir()), interval: 0.05)
        // It lists its model under a name of its own, and has no /health.
        await t.begin(mine("--no-health --lists local"), model: fakeModel(), available: 8 << 30)
        let r = await t.finish()
        expect(r?.passed == true, "passed: \(marks(r)) \(r?.output.suffix(200) ?? "")")
        expect(r?.steps.contains { $0.title == "Started" && $0.detail.contains("/v1/models") } == true, "where it was ready")
        expect(r?.steps.contains { $0.detail.contains("tok0") } == true, "its answer")
        expect((r?.tokensPerSecond ?? 0) > 0, "speed")
        expect(r?.output.contains("listening") == true, "its output")
    }),
    ("own engine: a try that fails says why, and leaves nothing running", {
        let dir = URL(fileURLWithPath: tempDir()), t = EngineTester(stateDirectory: dir, interval: 0.05)
        await t.begin(mine("--fail-at-start"), model: fakeModel(), available: 8 << 30)
        var r = await t.finish()
        expect(marks(r).last == "failed: Quit while starting" && r?.steps.last?.detail.contains("unknown model format") == true, "\(marks(r))")
        await t.begin(mine("--ready-after 60"), model: fakeModel(), available: 8 << 30, startWithin: 1)
        r = await t.finish()
        expect(r?.steps.last?.title == "Not ready in 1 seconds" && r?.steps.last?.detail.contains("listens on port") == true, "\(marks(r))")
        await t.begin(mine(""), model: fakeModel(), available: 1 << 20)
        r = await t.finish()
        expectEqual(marks(r).last, "failed: Not enough free memory")
        await t.begin(mine("--ready-after 60"), model: fakeModel(), available: 8 << 30)
        try await Task.sleep(nanoseconds: 300_000_000)
        await t.cancel()
        r = await t.latest
        expectEqual(marks(r).last, "failed: Stopped"); expect(r?.passed == false && r?.finished == true, "ended")
        let left = try? GhostJSON.decoder().decode([String: ManagedProcess].self, from: Data(contentsOf: dir.appendingPathComponent("engine-test/processes.json")))
        expectEqual(left?.count, 0)
    }),
    ("own engine: a downloaded program is given permission to run", {
        let copy = tempDir() + "/engine"
        try FileManager.default.copyItem(atPath: FakeAdapter.binary, toPath: copy)
        chmod(copy, 0o644)
        let t = EngineTester(stateDirectory: URL(fileURLWithPath: tempDir()), interval: 0.05)
        await t.begin(mine("", program: copy), model: fakeModel(), available: 8 << 30)
        let r = await t.finish()
        expect(r?.passed == true && r?.steps.first?.detail.contains("marked") == true, "\(marks(r))")
    }),
    ("own engine: source code and other files are not taken for a program", {
        let dir = tempDir()
        func problem(_ name: String, _ bytes: Data) -> String? {
            FileManager.default.createFile(atPath: dir + "/" + name, contents: bytes)
            return mine("", program: dir + "/" + name).programProblem
        }
        expect(problem("main.blood", Data("fn main() {}".utf8))?.contains("source code") == true, "source")
        expect(problem("linux", Data([0x7F, 0x45, 0x4C, 0x46]))?.contains("isn't a program") == true, "for Linux")
        expectEqual(problem("run.sh", Data("#!/bin/sh".utf8)), nil)
    }),
    ("own engine: a program can be copied to the engines folder, and the copy goes to the Trash when it is removed", {
        let bin = tempDir(), h = try await ServiceHarness.make(adapters: [], trash: { url in
            let to = URL(fileURLWithPath: bin + "/" + UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        })
        defer { h.server.stop() }
        let download = tempDir() + "/my-server", root = h.stateDir.path + "/engines", fm = FileManager.default
        try fm.copyItem(atPath: FakeAdapter.binary, toPath: download)
        chmod(download, 0o644)
        var e = mine("--lists local", program: download)
        e.copied = true
        guard let tiny = try await h.client.models().first(where: { $0.name == "Tiny-Q4_K_M" }) else { expect(false, "model"); return }
        var t = try await h.client.testEngine(e, modelID: tiny.id)
        for _ in 0..<200 where !t.finished { try await Task.sleep(nanoseconds: 50_000_000); t = try await h.client.engineTest() }
        expect(t.passed, "\(marks(t))")
        expect(t.engine.program == download && t.output.contains(root + "/.new/my-server"), "the copy is what was tried")
        e = try await h.client.saveEngine(e)
        expectEqual(e.program, root + "/my-mine/my-server")
        expect(access(e.program, X_OK) == 0 && access(download, X_OK) != 0, "only the copy was given permission")
        expect(!fm.fileExists(atPath: root + "/.new"), "nothing left waiting")
        try fm.removeItem(atPath: download)
        var job = try await h.client.start(engineID: e.id, modelID: tiny.id)
        job = try await h.client.job(job.id, wait: true)
        expect(job.status == .done, job.error ?? "")
        job = try await h.client.stop(engineID: e.id)
        _ = try await h.client.job(job.id, wait: true)
        // A change that keeps the program keeps the copy; removing the engine puts it in the Trash.
        e.arguments += " --tokens 5"
        e = try await h.client.saveEngine(e)
        expect(fm.fileExists(atPath: e.program), "still there")
        try await h.client.removeEngine(e.id)
        expect(!fm.fileExists(atPath: root + "/my-mine"), "gone")
        expectEqual(try fm.contentsOfDirectory(atPath: bin).count, 1)
        // One used where it is, is left alone.
        let plain = try await h.client.saveEngine(mine("", name: "Plain"))
        expectEqual(plain.program, FakeAdapter.binary)
        try await h.client.removeEngine(plain.id)
        expect(fm.fileExists(atPath: FakeAdapter.binary), "the original stays")
    }),
    ("own engine: added, it runs like the others, and is there after a restart; removed, it is gone", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        var e = mine("--lists local", name: "My Engine")
        e = try await h.client.saveEngine(e)
        expectEqual(e.id, "my-myengine")
        await expectThrows({ _ = try await h.client.saveEngine(mine("", name: "fake a")) }, { $0.localizedDescription.contains("already called") }, "a name in use")
        guard let tiny = try await h.client.models().first(where: { $0.name == "Tiny-Q4_K_M" }) else { expect(false, "model"); return }
        expectEqual(tiny.engines, ["fa", "my-myengine"])   // after Ghost State's own, so never first choice unless alone
        var job = try await h.client.start(engineID: e.id, modelID: tiny.id)
        job = try await h.client.job(job.id, wait: true)
        expect(job.status == .done, job.error ?? "")
        let s = try await h.client.state().engines.first { $0.id == e.id }
        expectEqual(s?.status, .running); expectEqual(s?.run?.servedModelName, "local"); expectEqual(s?.custom, e)
        job = try await h.client.benchmark(engineID: e.id)
        job = try await h.client.job(job.id, wait: true)
        expect(job.status == .done, job.error ?? "")
        await expectThrows({ try await h.client.removeEngine(e.id) }, { $0.localizedDescription.contains("Stop My Engine") }, "running")
        job = try await h.client.stop(engineID: e.id)
        _ = try await h.client.job(job.id, wait: true)
        e.arguments += " --tokens 5"
        let saved = try await h.client.saveEngine(e)
        expectEqual(saved.port, e.port)
        let again = try GhostService(stateDirectory: h.stateDir, adapters: [])
        let kept = await again.engines.adapters.map(\.id)
        expectEqual(kept, [e.id])
        try await h.client.removeEngine(e.id)
        let left = try await h.client.state().engines.map(\.id)
        expectEqual(left, ["fa"])
        expect(GhostConfig.load(from: h.stateDir).customEngines == nil, "and the settings")
    }),
] }
