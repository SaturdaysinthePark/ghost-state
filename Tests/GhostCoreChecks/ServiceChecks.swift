import Darwin
import Foundation
import GhostCore

/// A helper service with fake engines, served on a random port, plus a client for it.
struct ServiceHarness {
    let service: GhostService
    let server: HTTPServer
    let client: GhostClient
    let port: Int
    let modelsDir: String
    let stateDir: URL

    /// `several`: keep models loaded together when they fit. Off by default here: most checks are about switching.
    static func make(adapters: [any EngineAdapter], several: Bool = false,
                     trash: @escaping @Sendable (URL) throws -> URL? = { _ in throw CocoaError(.featureUnsupported) }, gitHub: URL = URL(string: "http://127.0.0.1:9")!) async throws -> ServiceHarness {
        let dir = URL(fileURLWithPath: tempDir())
        let models = tempDir()
        writeFile(models + "/Tiny-Q4_K_M.gguf", bytes: 1000)
        writeFile(models + "/Other-Q8_0.gguf", bytes: 2000)
        let hf = tempDir()
        writeFile(hf + "/models--o--Pic/snapshots/s1/model.safetensors", bytes: 10)
        var config = GhostConfig(); config.keepSeveral = several ? nil : false
        try config.save(to: dir)
        let service = try GhostService(stateDirectory: dir, adapters: adapters,
                                       roots: ScanRoots(localDirectories: [models], huggingFaceCache: hf, ghostStateModels: tempDir()),
                                       healthInterval: 0.1,
                                       trash: trash,
                                       // Room for several whatever else this Mac is running.
                                       memory: { several ? MemoryInfo(totalBytes: 64 << 30, availableBytes: 40 << 30) : SystemStats.memory() },
                                       engineFolder: EngineFolder(root: dir.path + "/engines"), gitHub: gitHub)
        let server = HTTPServer(port: 0) { await service.handle($0) }
        let port = Int(try server.start())
        let token = await service.authToken()
        return ServiceHarness(service: service, server: server,
                              client: GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: token),
                              port: port, modelsDir: models, stateDir: dir)
    }

    func raw(_ path: String, method: String = "GET", headers: [String: String] = [:]) async throws -> HTTPClient.Response {
        try await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)/v1\(path)")!, method: method, headers: headers)
    }
}

func makeServiceChecks() -> [Check] { [
    ("api: health is open, everything else needs the token and a loopback Host", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        expectEqual(try await h.raw("/health").status, 200)
        expectEqual(try await h.raw("/state").status, 401)
        expectEqual(try await h.raw("/state", headers: ["Authorization": "Bearer wrong"]).status, 401)
        let token = await h.service.authToken()
        expectEqual(try await h.raw("/state", headers: ["Authorization": "Bearer \(token)", "Host": "evil.example.com"]).status, 403)
        expectEqual(try await h.raw("/state", headers: ["Authorization": "Bearer \(token)"]).status, 200)
        expectEqual(try await h.raw("/nope", headers: ["Authorization": "Bearer \(token)"]).status, 404)
        let perms = try FileManager.default.attributesOfItem(atPath: h.stateDir.appendingPathComponent("token").path)[.posixPermissions] as? Int
        expectEqual(perms, 0o600)
        expect(token.count == 64, "256-bit token")
    }),

    ("api: models list shows which engines can run each model", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        let models = try await h.client.models()
        expectEqual(models.count, 3)
        expectEqual(models.first { $0.name == "Tiny-Q4_K_M" }?.engines, ["fa"])
        expectEqual(models.first { $0.name == "o/Pic" }?.engines, [])
    }),

    ("cli: a start from the command line uses the engine and context the app and the router use (CLI-04)", {
        // Splash second in the list: the command line took the first engine and 16K; the app and the
        // router prefer Splash for GGUF, at the router's context (32K unless saved).
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort()),
                                                         FakeAdapter(id: "splash", displayName: "Splash", defaultPort: freePort())])
        defer { h.server.stop() }
        guard let tiny = try await h.client.models().first(where: { $0.name == "Tiny-Q4_K_M" }) else { expect(false, "model"); return }
        expectEqual(tiny.engines, ["fa", "splash"])
        let d = try await h.client.launchDefaults(modelID: tiny.id)
        expectEqual(d.engineID, EngineChoice.preferred(for: tiny, saved: nil, benchmarks: []))
        expectEqual(d.engineID, "splash")
        expectEqual(d.contextTokens, 32768)
        // Saved for this model (Models › "Use these for tools"): used here too.
        var s = GhostSettings(); s.routerEngines = [tiny.id: "fa"]; s.routerModelContext = [tiny.id: 8192]
        _ = try await h.client.update(s)
        let saved = try await h.client.launchDefaults(modelID: tiny.id)
        expectEqual(saved, LaunchDefaults(engineID: "fa", contextTokens: 8192))
        // Never more context than the model holds.
        var m = tiny; m.contextLength = 4096
        expectEqual(LaunchDefaults.choose(for: m, config: GhostConfig(), benchmarks: []).contextTokens, 4096)
    }),

    ("api: an engine that dies after starting is explained, in Activity and on the engine (LIFE-04)", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        guard let model = try await h.client.models().first(where: { $0.name == "Tiny-Q4_K_M" }) else { expect(false, "model"); return }
        _ = try await h.client.job(try await h.client.start(engineID: "fa", modelID: model.id).id, wait: true)
        guard let pid = try await h.client.state().engines.first(where: { $0.id == "fa" })?.run?.pid else { expect(false, "running"); return }
        // What macOS does to free memory: SIGKILL, which reads as exit code 137.
        kill(pid, SIGKILL)
        try await Task.sleep(nanoseconds: 500_000_000)
        await h.service.backgroundTick(tick: 1, interval: 2)
        let state = try await h.client.state()
        let engine = state.engines.first { $0.id == "fa" }
        expectEqual(engine?.status, .stopped)
        expect(engine?.lastExit?.contains("memory") == true, "on the engine: \(engine?.lastExit ?? "nothing")")
        // In Activity, as a failed job that says why, with the model and engine to start it again.
        let crash = state.jobs.first { $0.kind == "crash" }
        expectEqual(crash?.status, .failed)
        expect(crash?.label.contains("Tiny-Q4_K_M") == true, crash?.label ?? "no crash job")
        expect(crash?.error?.contains("macOS ended Fake A, most likely because memory ran out") == true, crash?.error ?? "no reason")
        expectEqual(crash?.failure?.reason, .killedBySystem)
        expectEqual(crash?.failure?.modelID, model.id)
        expectEqual(crash?.failure?.engineID, "fa")
        // Recorded once, not on every look.
        await h.service.backgroundTick(tick: 2, interval: 2)
        expectEqual(try await h.client.state().jobs.filter { $0.kind == "crash" }.count, 1)
    }),

    ("several: who makes room for a new model", {
        let gb: Int64 = 1 << 30, now = Date()
        func r(_ id: String, _ model: String, _ size: Int64, _ minutesAgo: Double, kept: Bool = false) -> RunPlan.Running {
            RunPlan.Running(id: id, modelID: model, modelName: model, bytes: size * gb, lastUsed: now.addingTimeInterval(-minutesAgo * 60), kept: kept)
        }
        func stops(_ needs: Int64, free: Int64, on engine: String = "llamacpp", copies: Int = 4, new: String = "new", keep: Bool = true, _ running: [RunPlan.Running]) -> [String] {
            RunPlan.stops(starting: new, on: engine, copies: copies, needs: needs * gb, available: free * gb, running: running, keepSeveral: keep).map(\.modelID).sorted()
        }
        let big = r("llamacpp", "big", 16, 5), small = r("llamacpp-2", "small", 2, 60), kept = r("mlx", "kept", 3, 600, kept: true)
        expectEqual(stops(4, free: 10, [big, small, kept]), [])                      // fits beside them all
        expectEqual(stops(4, free: 4, [big, small, kept]), ["small"])                // 1.5 GB to spare is needed; unused longest first
        expectEqual(stops(15, free: 4, [big, small, kept]), ["big"])                 // the small one would not have been enough, so it stays
        expectEqual(stops(30, free: 4, [big, small, kept]), ["big", "small"])        // everything but the kept one
        expectEqual(stops(1, free: 30, keep: false, [big, small, kept]), ["big", "small"])
        expectEqual(stops(1, free: 30, new: "small", [big, small]), ["small"])       // the same model again: only itself
        expectEqual(stops(1, free: 30, on: "splash", copies: 1, [r("splash", "s", 9, 1, kept: true), big]), ["s"])   // an engine that runs one
        expectEqual(EngineCopy.base("llamacpp-2"), "llamacpp"); expectEqual(EngineCopy.base("llamacpp-embeddings"), "llamacpp-embeddings"); expectEqual(EngineCopy.base("mlx-vlm"), "mlx-vlm")
    }),

    ("several: two models on one engine, each answering, until one must go", {
        let port = freePort()
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: port, several: true)], several: true)
        defer { h.server.stop() }
        let models = try await h.client.models()
        guard let tiny = models.first(where: { $0.name == "Tiny-Q4_K_M" }), let other = models.first(where: { $0.name == "Other-Q8_0" }) else { expect(false, "models"); return }
        let a = try await h.service.ensureRunning(tiny), b = try await h.service.ensureRunning(other)
        expectEqual([a.engineID, b.engineID], ["fa", "fa-2"]); expectEqual(b.port, port + 20)
        var live = try await h.client.state().engines.filter { $0.run != nil }
        expectEqual(live.map(\.name), ["Fake A", "Fake A (2)"]); expect(live.allSatisfy { $0.status == .running }, "both run")
        expectEqual(try await h.service.ensureRunning(tiny).pid, a.pid)              // still there: not started again
        expectEqual(tiny.engines, ["fa"])                                            // a copy is not an engine to choose
        // The same model started by hand again takes its own place.
        _ = try await h.client.job(try await h.client.start(engineID: "fa", modelID: other.id).id, wait: true)
        live = try await h.client.state().engines.filter { $0.run != nil }
        expectEqual(live.map { $0.run?.modelName }, ["Tiny-Q4_K_M", "Other-Q8_0"])
        // Stopping one leaves the other, and the copy leaves the list.
        _ = try await h.client.job(try await h.client.stop(engineID: "fa-2").id, wait: true)
        expectEqual(try await h.client.state().engines.map(\.id), ["fa"])
        // Asked not to keep several: the next start stops the first, except one kept loaded.
        var s = GhostSettings(); s.keepSeveral = false; _ = try await h.client.update(s)
        expectEqual(try await h.service.ensureRunning(other).engineID, "fa"); expect(!Processes.isAlive(a.pid), "the first was stopped")
        s = GhostSettings(); s.modelTuning = [other.id: ModelTuning(keepLoaded: true)]; _ = try await h.client.update(s)
        expectEqual(try await h.service.ensureRunning(tiny).engineID, "fa-2")
        expectEqual(await h.service.engines.currentRuns().count, 2)
        for e in ["fa", "fa-2"] { _ = try await h.service.engines.stop(engineID: e) }
    }),

    ("api: a request right after an engine dies starts it again", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        guard let model = try await h.client.models().first(where: { $0.name == "Tiny-Q4_K_M" }) else { expect(false, "model"); return }
        let pid = try await h.service.ensureRunning(model).pid
        kill(pid, SIGKILL)
        try await Task.sleep(nanoseconds: 300_000_000)   // no background tick in between
        let again = try await h.service.ensureRunning(model)
        expect(again.pid != pid && Ports.isOpen(again.port), "a live engine: \(again.pid)")
    }),

    ("config: a missing or damaged field costs only itself; an unreadable file is kept as a copy", {
        let dir = URL(fileURLWithPath: tempDir())
        let file = dir.appendingPathComponent("config.json")
        try Data(#"{"model_directories":["/m"],"router_port":5000,"idle_unload_minutes":"soon","router_default_model_id":"abc"}"#.utf8).write(to: file)
        let c = GhostConfig.load(from: dir)
        expectEqual(c.modelDirectories, ["/m"]); expectEqual(c.routerPort, 5000); expectEqual(c.port, 47820); expectEqual(c.idleUnloadMinutes, nil)
        expectEqual(c.routerDefaultModelID, "abc")
        try c.save(to: dir)
        expectEqual(GhostConfig.load(from: dir).routerDefaultModelID, "abc")
        try Data("{ half a fi".utf8).write(to: file)
        expectEqual(GhostConfig.load(from: dir).modelDirectories, [])
        expectEqual(try String(contentsOf: dir.appendingPathComponent("config.damaged.json"), encoding: .utf8), "{ half a fi")
    }),

    ("doctor: a fresh Mac's problems each come with what to do, and the report is safe to share", {
        let dir = URL(fileURLWithPath: tempDir())
        let none = await Doctor.run(stateDirectory: dir, modelsDirectory: dir.path + "/models")
        expect(none.problems.contains { $0.text.contains("helper is not running") }, none.text)
        expect(Doctor.engines([], versions: []).first?.level == .problem && Doctor.models([]).first?.level == .problem, "no engine, no model")
        expectEqual(Doctor.disk("/", free: 3_000_000_000).first?.level, .problem); expectEqual(Doctor.disk("/", free: 300_000_000_000).first?.level, .ok)
        try Data("{".utf8).write(to: dir.appendingPathComponent("config.damaged.json"))
        for f in [none.problems, Doctor.engines([], versions: []), Doctor.models([]), Doctor.settingsFile(dir)].joined() { expect(f.fix?.isEmpty == false, f.text) }
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        let text = Doctor(version: "1", mac: "", findings: Doctor.models(try await h.client.models())).text
        expect(!text.contains("Tiny"), "no model names: \(text)")
        expectEqual(Doctor.clean("/Users/pat/x and /Users/pat", home: "/Users/pat"), "~/x and ~")
    }),

    ("update: only a genuine, newer app replaces this one", {
        let fm = FileManager.default, root = URL(fileURLWithPath: tempDir())
        func make(_ dir: String, version: String, id: String = SelfUpdate.bundleID) async throws -> URL {
            let app = root.appendingPathComponent(dir + "/Ghost State.app"), bin = app.appendingPathComponent("Contents/MacOS/Ghost State")
            try fm.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bin)
            try (["CFBundleIdentifier": id, "CFBundleExecutable": "Ghost State", "CFBundleVersion": version, "CFBundlePackageType": "APPL"] as NSDictionary)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
            _ = try await Exec.run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", id, app.path], timeout: 30)
            return app
        }
        func image(_ app: URL) async throws -> URL {
            let dmg = root.appendingPathComponent(UUID().uuidString + ".dmg")
            // hdiutil now and then fails on a busy Mac (GitHub's, mostly) and works when asked again.
            var said = ""
            for attempt in 1...4 {
                let r = try await Exec.run("/usr/bin/hdiutil", ["create", "-ov", "-srcfolder", app.deletingLastPathComponent().path, "-format", "UDRO", dmg.path], timeout: 60)
                if r.code == 0 { return dmg }
                said = r.output
                try await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
            }
            throw EngineError.requestFailed("hdiutil made no disk image: \(said)")
        }
        func version(_ app: URL) -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String }
        let mine = try await make("installed", version: "0.1.0")
        // A build signed by nobody never updates itself; one made by Homebrew is left to Homebrew.
        if case .manual = SelfUpdate.way(app: mine, caskrooms: []) {} else { expect(false, "ad hoc: \(SelfUpdate.way(app: mine, caskrooms: []))") }
        expect(SelfUpdate.updater(for: mine) == nil, "no updater without a developer")
        try fm.createDirectory(at: root.appendingPathComponent("cask/ghost-state"), withIntermediateDirectories: true)
        expectEqual(SelfUpdate.way(app: mine, caskrooms: [root.path + "/cask"]), .homebrew(command: "brew upgrade --cask ghost-state"))
        // The rest with a requirement these unsigned test apps can meet.
        let updater = SelfUpdate(app: mine, requirement: "identifier \"\(SelfUpdate.bundleID)\"", current: "0.1.0")
        let changed = try await make("changed", version: "0.2.0")
        try Data("evil".utf8).write(to: changed.appendingPathComponent("Contents/MacOS/extra"))
        for (bad, why) in [(try await make("other", version: "0.2.0", id: "com.example.other"), SelfUpdate.Failure.notGenuine), (changed, .notGenuine),
                           (try await make("old", version: "0.0.9"), .notNewer("0.0.9"))] {
            do { try updater.check(bad); expect(false, "accepted \(bad.path)") } catch { expectEqual(error as? SelfUpdate.Failure, why) }
        }
        // One of them through a real disk image, which is slow to make and open.
        do { _ = try await updater.prepare(from: try await image(changed)); expect(false, "accepted a changed app") } catch { expectEqual(error as? SelfUpdate.Failure, .notGenuine) }
        expectEqual(version(mine), "0.1.0")
        expectEqual(try fm.contentsOfDirectory(atPath: root.path + "/installed"), ["Ghost State.app"])   // nothing left behind
        try updater.install(try await updater.prepare(from: try await image(try await make("new", version: "0.2.0"))))
        expectEqual(version(mine), "0.2.0"); expectEqual(try fm.contentsOfDirectory(atPath: root.path + "/installed"), ["Ghost State.app"])
    }),

    ("fit: a speech model has no context to count", {
        let m = ModelRecord(id: "w", name: "whisper", path: "", sizeBytes: 144_000_000, format: .safetensors, quant: "",
                            source: "", sourceKind: .huggingface, engines: [], notes: "", kind: .speech)
        let f = FitEstimate.estimate(model: m, contextTokens: 32768, memory: SystemStats.memory(), freedByStopping: 0)
        expectEqual(f.contextBytes, 0); expect(f.contextKnown, "known"); expect(!f.message.contains("context "), f.message)
    }),

    ("api: a start can be cancelled, by Stop or by cancelling its job (LIFE-03)", {
        // An engine that takes ten minutes to load (a 60 GB model started by mistake).
        let slow = FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort(), startupTimeout: 900, fakeArguments: ["--ready-after", "600"])
        let h = try await ServiceHarness.make(adapters: [slow])
        defer { h.server.stop() }
        guard let model = try await h.client.models().first(where: { $0.name == "Tiny-Q4_K_M" }) else { expect(false, "model"); return }
        for how in ["stop", "cancel"] {
            let start = try await h.client.start(engineID: "fa", modelID: model.id)
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let began = Date()
            if how == "stop" {
                // The app's Stop while it starts: accepted, not "another start or stop is in progress".
                do { _ = try await h.client.stop(engineID: "fa") }
                catch { expect(false, "Stop during a start was refused: \(error.localizedDescription)") }
            } else {
                try await h.client.cancel(jobID: start.id)
            }
            let ended = try await h.client.job(start.id, wait: true)
            let took = Date().timeIntervalSince(began)
            expect(took < 10, "\(how): the start ended \(Int(took)) s later")
            expectEqual(ended.status, .failed)
            expect(ended.error?.contains("cancelled") == true, "\(how): \(ended.error ?? "no error")")
            let state = try await h.client.state().engines.first { $0.id == "fa" }
            expectEqual(state?.status, .stopped)
            expect(Processes.pids(matching: "FakeEngine.*--ready-after 600").isEmpty, "\(how): engine process left running")
        }
    }),

    ("helper: an older or vanished helper is replaced, from another copy too, never a newer one (LIFE-11)", {
        let d = tempDir()
        let downloads = d + "/Downloads/Ghost State.app/Contents/MacOS/ghoststated"
        let applications = d + "/Applications/Ghost State.app/Contents/MacOS/ghoststated"
        writeFile(downloads, bytes: 10); writeFile(applications, bytes: 10)
        func set(_ path: String, _ t: Double) { try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: t)], ofItemAtPath: path) }
        set(downloads, 1_000); set(applications, 2_000)
        // Running from Downloads; the app was then copied to Applications with a newer build.
        let running = HelperInfo(port: 1, pid: 1, version: "0.1.0", executable: downloads, executableModified: 1_000)
        expect(running.isOutdated(comparedWith: applications, version: "0.1.0"), "a later build of the same version, elsewhere")
        expect(running.isOutdated(comparedWith: applications, version: "0.2.0"), "a newer version, elsewhere")
        // An older copy never replaces a newer helper.
        let newer = HelperInfo(port: 1, pid: 1, version: "0.2.0", executable: applications, executableModified: 2_000)
        expect(!newer.isOutdated(comparedWith: downloads, version: "0.1.0"), "an older version replaced a newer helper")
        expect(!running.isOutdated(comparedWith: downloads, version: "0.1.0"), "itself, unchanged")
        // The same path, rebuilt: as before.
        set(downloads, 1_500)
        expect(running.isOutdated(comparedWith: downloads, version: "0.1.0"), "rebuilt in place")
        // Its program is gone (the app moved to the Trash): replaced by any caller.
        try FileManager.default.removeItem(atPath: downloads)
        expect(running.isOutdated(comparedWith: applications, version: "0.1.0"), "its program no longer exists")
    }),

    ("cli: the helper is found beside the tool's real file, never in the current folder (CLI-02)", {
        // An install puts a symlink to the app's ghoststate on PATH; argv[0] is then just "ghoststate".
        let app = tempDir(), bin = tempDir(), work = tempDir()
        writeFile(app + "/Contents/MacOS/ghoststate", bytes: 10)
        writeFile(app + "/Contents/MacOS/ghoststated", bytes: 10)
        chmod(app + "/Contents/MacOS/ghoststated", 0o755)
        try FileManager.default.createSymbolicLink(atPath: bin + "/ghoststate", withDestinationPath: app + "/Contents/MacOS/ghoststate")
        writeFile(work + "/ghoststated", bytes: 10)                                  // something else, where the user happens to be
        chmod(work + "/ghoststated", 0o755)
        let cwd = FileManager.default.currentDirectoryPath
        FileManager.default.changeCurrentDirectoryPath(work)
        defer { FileManager.default.changeCurrentDirectoryPath(cwd) }
        expectEqual(HelperLocator.find(executable: URL(fileURLWithPath: bin + "/ghoststate"), apps: []).map(Files.realPath),
                    Files.realPath(app + "/Contents/MacOS/ghoststated"))
        // A bare name (argv[0] through PATH) never resolves to the current folder.
        expectEqual(HelperLocator.find(executable: URL(string: "ghoststate"), apps: []), nil)
        // No helper beside it: the installed app's.
        expectEqual(HelperLocator.find(executable: URL(fileURLWithPath: work + "/nothing/ghoststate"), apps: [app]), app + "/Contents/MacOS/ghoststated")
        // And connecting never runs a relative path.
        do { _ = try await GhostClient.connect(stateDirectory: URL(fileURLWithPath: tempDir()), launching: "ghoststated"); expect(false, "ran a relative path") }
        catch { expect(error.localizedDescription.contains("open -a"), error.localizedDescription) }
    }),

    ("cli: the command can be put on PATH, and only Ghost State's link is ever replaced or removed (CLI-01)", {
        let bin = tempDir() + "/usr/local/bin", link = bin + "/ghoststate"
        // The real built tool, as the app bundle's copy.
        let tool = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("ghoststate").path
        expectEqual(CommandLineTool.status(link: link, tool: tool), .notInstalled)
        try CommandLineTool.install(link: link, tool: tool)                        // makes the folder too
        expectEqual(CommandLineTool.status(link: link, tool: tool), .installed)
        if Files.isFile(atPath: tool) {
            let r = try await Exec.run(link, ["help"], timeout: 20)
            expect(r.output.contains("ghoststate status"), "runs through the link: \(r.output.prefix(200))")
        }
        // A link to another copy (an older app, a moved one) is Ghost State's: shown, and replaced on install.
        let old = "/Volumes/Old/Ghost State.app/Contents/MacOS/ghoststate"
        try FileManager.default.removeItem(atPath: link)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: old)
        expectEqual(CommandLineTool.status(link: link, tool: tool), .otherCopy(old))
        try CommandLineTool.install(link: link, tool: tool)
        expectEqual(CommandLineTool.status(link: link, tool: tool), .installed)
        try CommandLineTool.remove(link: link, tool: tool)
        expectEqual(CommandLineTool.status(link: link, tool: tool), .notInstalled)
        // Someone else's file or link there: never replaced or removed.
        writeFile(link, bytes: 5)
        expectEqual(CommandLineTool.status(link: link, tool: tool), .occupied(link))
        do { try CommandLineTool.install(link: link, tool: tool); expect(false, "replaced a file") } catch let e as CommandLineTool.ToolError { expectEqual(e, .occupied(link)) }
        do { try CommandLineTool.remove(link: link, tool: tool); expect(false, "removed a file") } catch let e as CommandLineTool.ToolError { expectEqual(e, .occupied(link)) }
        expectEqual(Files.size(atPath: link), 5)
        try FileManager.default.removeItem(atPath: link)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/bin/true")
        expectEqual(CommandLineTool.status(link: link, tool: tool), .occupied("/usr/bin/true"))
        // The administrator script quotes every path: AppleScript itself builds the shell command.
        let odd = "/Applications/Ghost \"State\" 2.app/Contents/MacOS/ghoststate"
        let script = CommandLineTool.privilegedScript(installing: true, link: "/usr/local/bin/ghoststate", tool: odd)
        expect(script.hasSuffix(" with administrator privileges"), script)
        let expression = String(script.dropFirst("do shell script ".count).dropLast(" with administrator privileges".count))
        let built = try await Exec.run("/usr/bin/osascript", ["-e", "return " + expression], timeout: 20)
        expectEqual(built.output.trimmingCharacters(in: .whitespacesAndNewlines),
                    "mkdir -p '/usr/local/bin' && ln -sfn '/Applications/Ghost \"State\" 2.app/Contents/MacOS/ghoststate' '/usr/local/bin/ghoststate'")
    }),

    ("api: a model is offered only to engines that are installed (UIB-01)", {
        // The common first Mac: one engine installed, and Splash (preferred where it can run) missing.
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "splash", displayName: "Splash", defaultPort: freePort(), missing: true),
                                                         FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        let tiny = try await h.client.models().first { $0.name == "Tiny-Q4_K_M" }
        expectEqual(tiny?.engines, ["fa"])
        expectEqual(tiny?.enginesNotInstalled, ["splash"])
        expectEqual(tiny.flatMap { EngineChoice.preferred(for: $0, saved: nil, benchmarks: []) }, "fa")
        // A saved choice of an engine that has since gone is not used either.
        expectEqual(tiny.flatMap { EngineChoice.preferred(for: $0, saved: [$0.id: "splash"], benchmarks: []) }, "fa")
        // Nothing installed can run it: no engine is offered, and the missing one is named.
        let only = try await ServiceHarness.make(adapters: [FakeAdapter(id: "splash", displayName: "Splash", defaultPort: freePort(), missing: true)])
        defer { only.server.stop() }
        let alone = try await only.client.models().first { $0.name == "Tiny-Q4_K_M" }
        expectEqual(alone?.engines, [])
        expectEqual(alone?.enginesNotInstalled, ["splash"])
    }),

    ("api: start, benchmark and stop through the client, as jobs", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort(), fakeArguments: ["--ready-after", "0.3", "--tokens", "200"])])
        defer { h.server.stop() }
        let tiny = try await h.client.models().first { $0.name == "Tiny-Q4_K_M" }!
        let job = try await h.client.start(engineID: "fa", modelID: tiny.id)
        expectEqual(job.status, .running)
        let done = try await h.client.job(job.id, wait: true)
        expectEqual(done.status, .done)
        expectEqual(done.result?["run"]?["served_model_name"]?.stringValue, "fake/Tiny-Q4_K_M")
        let st = try await h.client.state()
        expectEqual(st.engines.first?.status, .running)
        expect(st.jobs.contains { $0.id == job.id }, "job listed in state")

        let bench = try await h.client.job(try await h.client.benchmark(engineID: "fa").id, wait: true)
        expectEqual(bench.result?["tokens"]?.numberValue, 200)
        let saved = try await h.client.benchmarks()
        expectEqual(saved.count, 1)
        expectEqual(saved.first?.modelID, tiny.id)

        let stopped = try await h.client.job(try await h.client.stop(engineID: "fa").id, wait: true)
        expectEqual(stopped.status, .done)
        expectEqual(try await h.client.state().engines.first?.status, .stopped)
    }),

    ("api: bad requests get clear errors, and starts never overlap", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort(), fakeArguments: ["--ready-after", "1.5"])])
        defer { h.server.stop() }
        let models = try await h.client.models()
        let tiny = models.first { $0.name == "Tiny-Q4_K_M" }!, pic = models.first { $0.name == "o/Pic" }!
        func status(_ op: () async throws -> JobRecord) async -> Int {
            do { _ = try await op(); return 202 } catch GhostClientError.api(let s, _) { return s } catch { return -1 }
        }
        expectEqual(await status { try await h.client.start(engineID: "fa", modelID: pic.id) }, 409)
        expectEqual(await status { try await h.client.start(engineID: "fa", modelID: "no-such-model") }, 404)
        expectEqual(await status { try await h.client.start(engineID: "nope", modelID: tiny.id) }, 404)
        let first = try await h.client.start(engineID: "fa", modelID: tiny.id)
        expectEqual(await status { try await h.client.start(engineID: "fa", modelID: tiny.id) }, 409)
        _ = try await h.client.job(first.id, wait: true)
        let failedStop = try await h.client.job(try await h.client.stop(engineID: "fa").id, wait: true)
        expectEqual(failedStop.status, .done)
        // Nothing left to stop: refused with why, and no failure is kept in Activity for it.
        expectEqual(await status { try await h.client.stop(engineID: "fa") }, 409)
        expectEqual(try await h.client.state().jobs.filter { $0.kind == "stop" }.map(\.status), [.done])
    }),

    ("api: live events stream the full state", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())])
        defer { h.server.stop() }
        let token = await h.service.authToken()
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(h.port)/v1/events")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        expectEqual((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), "text/event-stream")
        var first: ServiceState?
        for try await line in bytes.lines where line.hasPrefix("data: ") {
            first = try GhostJSON.decoder().decode(ServiceState.self, from: Data(line.dropFirst(6).utf8))
            break
        }
        expectEqual(first?.engines.first?.id, "fa")
        expect((first?.system.totalBytes ?? 0) > 0, "memory included")
    }),
] }
