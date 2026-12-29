import CryptoKit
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
    ("own engine: a GitHub link names its project, whatever page it is", {
        for l in ["https://github.com/a-b/c.d", "github.com/a-b/c.d/releases/tag/v1?x=1", " http://www.GitHub.com/a-b/c.d.git ", "a-b/c.d"] { expectEqual(EngineLink.repo(l), "a-b/c.d") }
        for l in ["", "https://example.com/a/b", "github.com/a", "a/b/c", "https://github.com/../x", "a/b c"] { expectEqual(EngineLink.repo(l), nil) }
    }),
    ("own engine: options are suggested from the program's own text, or the project's instructions", {
        let dir = tempDir()
        func hints(_ name: String, _ text: String, readme: String = "", known: [String] = []) -> EngineHints {
            FileManager.default.createFile(atPath: dir + "/" + name, contents: Data(text.utf8))
            return EngineHints.read(program: dir + "/" + name, readme: readme, known: known)
        }
        // As llama.blood's server says it.
        var h = hints("llama-blood-server-macos-arm64", "\0usage: llama-blood-server MODEL [--port N] [--ctx N]\n  --port 8080\n  --ctx 8192\0general.architecture\0llama\0qwen3\0qwen2\0llama-bpe\0", known: ["qwen35", "qwen3"])
        expectEqual(h.arguments, "{model} --port {port} --ctx {context}")
        expectEqual(h.formats, ["gguf"]); expectEqual(h.kinds, ["llama", "qwen3"])
        h = hints("srv", "\0--model\0--port\0--host\0--ctx-size\0")
        expectEqual(h.arguments, "--model {model} --host 127.0.0.1 --port {port} --ctx-size {context}")
        expectEqual(hints("fork", "\0llama_model_loader\0general.architecture\0qwen2\0").kinds, [])   // built on llama.cpp
        expectEqual(hints("many", "\0usage: many MODEL [--port N] [--agents N]\0--port \0--agents \0").arguments, "{model} --port {port} --agents {requests}")
        expectEqual(CustomEngine(arguments: "--agents {requests}").expand(model: "m", port: 1, context: 1, requests: 8), ["--agents", "8"])
        // Held to a fixed number, not told, and told.
        let fixed = CustomEngine(arguments: "{model} --port {port} --tail 8192 --agents 1")
        expectEqual(fixed.requestLimit, 1); expectEqual(fixed.tellingRequests()?.arguments, "{model} --port {port} --tail 8192 --agents {requests}")
        expectEqual(CustomEngine(arguments: "-m {model} -np=4 --port {port}").tellingRequests()?.arguments, "-m {model} -np={requests} --port {port}")
        let silent = CustomEngine(arguments: "{model} --port {port} --parallel-tools 3")
        expectEqual(silent.requestLimit, nil); expect(silent.tellingRequests() == nil, "nothing to go by")
        expectEqual(silent.tellingRequests(flag: "--agents")?.arguments, "{model} --port {port} --parallel-tools 3 --agents {requests}")
        expect(fixed.tellingRequests()?.tellingRequests() == nil, "already told")
        // One that packs itself says nothing: its instructions do.
        h = hints("koboldcpp-mac-arm64", "\0packed\0", readme: "Load GGUF with `./koboldcpp-mac-arm64 --model /path/to/model.gguf`\nA custom `--port` changes it.")
        expectEqual(h.arguments, "--model {model} --port {port}")
        h = hints("mistralrs", "\0x\0", readme: "mistralrs serve -m Qwen/Qwen3-4B --quant 4")
        expectEqual(h.arguments, "serve -m {model}")
        expect(CustomEngine(name: "a", program: FakeAdapter.binary, arguments: h.arguments).problem?.contains("{port}") == true, "what is missing is said")
    }),
    ("own engine: a project's Mac download is found, checked, filled in, tried and kept whole", {
        let work = tempDir(), fm = FileManager.default
        try fm.createDirectory(atPath: work + "/pack/bin", withIntermediateDirectories: true)
        try fm.copyItem(atPath: FakeAdapter.binary, toPath: work + "/pack/bin/toy-server")
        writeFile(work + "/pack/bin/toy.txt", bytes: 10)
        try fm.copyItem(atPath: FakeAdapter.binary, toPath: work + "/pack/bin/rpc-server")   // another server, not the project's
        try fm.copyItem(atPath: FakeAdapter.binary, toPath: work + "/pack/bin/toy-cli")
        _ = try await Exec.run("/usr/bin/tar", ["-czf", work + "/a.tgz", "-C", work, "pack"], timeout: 30)
        let archive = try Data(contentsOf: URL(fileURLWithPath: work + "/a.tgz")), sha = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        let digest = LockedBox("sha256:" + sha), at = LockedBox("")
        let hub = HTTPServer(port: 0) { req in
            func asset(_ n: String) -> JSONValue { ["name": .string(n), "size": .number(Double(archive.count)), "digest": .string(digest.get()), "browser_download_url": .string(at.get() + "/file")] }
            switch req.path {
            case "/repos/o/toy/releases":
                return .json([["tag_name": "v2-rc", "prerelease": true, "assets": .array([asset("toy-macos-arm64.tar.gz")])],
                              ["tag_name": "v1", "prerelease": false, "assets": .array([asset("toy-linux-x64.tar.gz"), asset("toy-macos-x86_64.tar.gz"), asset("toy-cli-macos-arm64.tar.gz"), asset("toy-server-macos-arm64.tar.gz"), asset("SHA256SUMS-macos.txt")])]] as JSONValue)
            case "/repos/o/app/releases": return .json([["tag_name": "v1", "assets": .array([asset("App-macos.dmg")])]] as JSONValue)
            case "/repos/o/source/releases": return .json([] as JSONValue)
            case "/repos/o/toy/readme": return .json(["content": .string(Data("Run `./toy-server --model my.gguf --port 80`".utf8).base64EncodedString())] as JSONValue)
            case "/file": return HTTPResponse(status: 200, headers: ["Content-Type": "application/octet-stream"], body: .data(archive))
            default: return .error(404, "none")
            }
        }
        at.set("http://127.0.0.1:\(Int(try hub.start()))")
        let api = URL(string: at.get())!
        defer { hub.stop() }
        let h = try await ServiceHarness.make(adapters: [], trash: { u in try FileManager.default.removeItem(at: u); return nil }, gitHub: api)
        defer { h.server.stop() }
        let found = try await h.client.findEngine("https://github.com/o/toy")
        expectEqual(found.tag, "v1"); expectEqual(found.files.map(\.name), ["toy-server-macos-arm64.tar.gz", "toy-cli-macos-arm64.tar.gz"])
        await expectThrows({ _ = try await h.client.findEngine("github.com/o/app") }, { $0.localizedDescription.contains(".dmg") }, "an app")
        await expectThrows({ _ = try await h.client.findEngine("github.com/o/source") }, { $0.localizedDescription.contains("source code") }, "only source")
        await expectThrows({ _ = try await h.client.findEngine("github.com/o/none") }, { $0.localizedDescription.contains("no public project") }, "no project")
        await expectThrows({ _ = try await h.client.fetchEngine("o/toy", file: "other") }, { $0.localizedDescription.contains("no longer publishes") }, "a file it doesn't have")
        digest.set("sha256:00")
        await expectThrows({ _ = try await h.client.fetchEngine("o/toy", file: found.files[0].name) }, { $0.localizedDescription.contains("checksum") }, "altered")
        digest.set("sha256:" + sha)
        var e = try await h.client.fetchEngine("o/toy", file: found.files[0].name)
        expectEqual(e.name, "toy"); expectEqual(e.source, "o/toy"); expectEqual(e.release, "v1")
        expect(e.arguments.contains("--port {port}") && e.arguments.contains("{model}"), e.arguments)
        // macOS checks it as it does a browser's download.
        expect(getxattr(e.program, "com.apple.quarantine", nil, 0, 0, 0) > 0, "marked as downloaded")
        e.program.withCString { _ = removexattr($0, "com.apple.quarantine", 0) }
        e.arguments = "--model {model} --port {port}"
        guard let tiny = try await h.client.models().first(where: { $0.name == "Tiny-Q4_K_M" }) else { expect(false, "model"); return }
        var t = try await h.client.testEngine(e, modelID: tiny.id)
        for _ in 0..<200 where !t.finished { try await Task.sleep(nanoseconds: 50_000_000); t = try await h.client.engineTest() }
        expect(t.passed, "\(marks(t))")
        e = try await h.client.saveEngine(e)
        let kept = h.stateDir.path + "/engines/my-toy/pack/bin/"
        expectEqual(e.program, kept + "toy-server")
        expect(fm.fileExists(atPath: kept + "toy.txt"), "what came with it is there")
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
    ("own server: addresses are read as people paste them, and only this Mac's", {
        func at(_ s: String) -> String { (try? ServerAddress.read(s))?.url ?? "" }
        expectEqual(at("localhost:8080"), "http://127.0.0.1:8080/v1")
        expectEqual(at(" http://127.0.0.1:1234/v1/ "), "http://127.0.0.1:1234/v1")
        expectEqual(at("http://0.0.0.0:8000/api/v1/chat/completions"), "http://127.0.0.1:8000/api/v1")
        for bad in ["", "http://127.0.0.1/v1", "https://localhost:8080", "http://192.168.1.5:8080", "http://example.com:80/v1", "ftp://localhost:21", "hello there"] { expectEqual(at(bad), "") }
        expectEqual(CustomEngine.server(name: "S", address: "localhost:8080").problem, "Press Check to read its models.")
        let e = CustomEngine.server(name: "My Server", address: "localhost:8080", serves: "/m/Qwen3-4B-Q4_K_M.gguf").ready(besides: [], taken: [])
        expectEqual(e.problem, nil); expectEqual(e.port, 8080); expectEqual(e.id, "my-myserver")
        expectEqual(e.servedModel?.name, "myserver/Qwen3-4B-Q4_K_M")
        // One saved before servers could be added still reads.
        let old = try GhostJSON.decoder().decode(CustomEngine.self, from: Data(#"{"id":"my-a","name":"A","program":"/a","arguments":"{model}","formats":["gguf"],"kinds":[],"port":8400}"#.utf8))
        expect(!old.isServer, "a program")
    }),
    ("own server: connects while it answers, is never stopped, and comes back by itself", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        let port = freePort()
        func serve(_ lists: String) throws -> Process {
            let p = Process(); p.executableURL = URL(fileURLWithPath: FakeAdapter.binary)
            p.arguments = ["--port", String(port), "--lists", lists]; p.standardOutput = FileHandle.nullDevice
            try p.run(); return p
        }
        func until(_ what: String, _ ok: (EngineState?) -> Bool) async throws {
            for _ in 0..<60 {
                if ok(try await h.client.state().engines.first { $0.isTheirs }) { return }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            expect(false, what)
        }
        // Not started yet: it can be added, and says so when asked for.
        let e = try await h.client.saveEngine(.server(name: "Mine", address: "localhost:\(port)", serves: "local"))
        guard let m = try await h.client.models().first(where: { $0.isServed }) else { expect(false, "its model is listed"); return }
        expectEqual(m.engines, [e.id]); expectEqual(m.name, "mine/local")
        let router = ModelRouter(service: h.service)
        let ask: JSONValue = ["model": .string(m.name), "messages": [["role": "user", "content": "hi"]]]
        let request = HTTPRequest(method: "POST", path: "/v1/chat/completions", query: [:], headers: ["host": "127.0.0.1", "content-type": "application/json"], body: try JSONEncoder().encode(ask))
        let refused = await router.handle(request)
        expectEqual(refused.status, 503)
        var p = try serve("local"); defer { p.terminate() }
        try await until("connected") { $0?.status == .running && $0?.run?.servedModelName == "local" && $0?.footprintBytes == nil }
        let answered = await router.handle(request)
        expectEqual(answered.status, 200)
        // Another model starts and stops beside it, and Stop refuses.
        guard let tiny = try await h.client.models().first(where: { $0.name == "Tiny-Q4_K_M" }) else { expect(false, "model"); return }
        var job = try await h.client.start(engineID: "fa", modelID: tiny.id)
        job = try await h.client.job(job.id, wait: true)
        expect(job.status == .done, job.error ?? "")
        try await until("still connected") { $0?.run != nil }
        // The address of an engine Ghost State runs isn't somebody else's server.
        let own = try await h.client.state().engines.first { $0.id == "fa" }?.run?.port ?? 0
        await expectThrows({ _ = try await h.client.saveEngine(.server(name: "Loop", address: "localhost:\(own)", serves: "x")) }, { $0.localizedDescription.contains("already runs") }, "its own engine")
        await expectThrows({ _ = try await h.client.saveEngine(.server(name: "Loop", address: "localhost:47821", serves: "x")) }, { $0.localizedDescription.contains("own address") }, "itself")
        job = try await h.client.stop(engineID: e.id)
        job = try await h.client.job(job.id, wait: true)
        expect(job.status == .failed && job.error?.contains("where you started it") == true, "stop is refused: \(job.error ?? "")")
        expect(p.isRunning, "left running")
        job = try await h.client.benchmark(engineID: e.id)
        job = try await h.client.job(job.id, wait: true)
        expect(job.status == .done, job.error ?? "")
        // Gone, it is no crash; back with another model, it says so.
        p.terminate(); p.waitUntilExit()
        try await until("not answering") { $0?.run == nil && $0?.status == .stopped && $0?.lastExit == nil }
        p = try serve("other")
        try await until("another model") { $0?.run == nil && $0?.lastExit?.contains("no longer offers local") == true }
        var changed = e; changed.serves = "other"
        _ = try await h.client.saveEngine(changed)   // while it runs: nothing here has to stop
        try await until("connected again") { $0?.run?.servedModelName == "other" && $0?.lastExit == nil }
        try await h.client.removeEngine(e.id)
        expect(p.isRunning, "and it is left running")
        let left = try await h.client.models().contains { $0.isServed }
        expect(!left, "its model is gone")
        job = try await h.client.stop(engineID: "fa"); _ = try await h.client.job(job.id, wait: true)
    }),
    ("own server: a try asks it a question, and says what is wrong", {
        let port = freePort(), p = Process()
        p.executableURL = URL(fileURLWithPath: FakeAdapter.binary); p.arguments = ["--port", String(port), "--lists", "local"]; p.standardOutput = FileHandle.nullDevice
        try p.run(); defer { p.terminate() }
        for _ in 0..<50 where !Ports.isOpen(port) { try await Task.sleep(nanoseconds: 100_000_000) }
        let look = try await ServerAddress.read("localhost:\(port)").look()
        expectEqual(look.models, ["local"])
        let t = EngineTester(stateDirectory: URL(fileURLWithPath: tempDir()), interval: 0.05)
        func attempt(_ at: Int, _ model: String) async -> EngineTest? {
            let e = CustomEngine.server(name: "S", address: "localhost:\(at)", serves: model).ready(besides: [], taken: [])
            guard let m = e.servedModel else { return nil }
            await t.begin(e, model: m, available: 0)
            return await t.finish()
        }
        let good = await attempt(port, "local")
        expect(good?.passed == true && (good?.tokensPerSecond ?? 0) > 0, "passed: \(marks(good))")
        expect(p.isRunning, "left running")
        let gone = await attempt(port, "older"), nobody = await attempt(freePort(), "local")
        expectEqual(gone?.steps.last?.title, "Model not there"); expectEqual(nobody?.steps.last?.title, "Did not connect")
        expect(nobody?.finished == true && nobody?.passed == false, "failed")
    }),
] }
