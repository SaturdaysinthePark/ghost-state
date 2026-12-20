import Foundation
import GhostCore

/// A stand-in Magnitude service: its OpenAI API under /inference/v1, the model IDs read from a file
/// (so the stand-in `magnitude` command can add one, as watching a folder does), and chat that counts tokens.
final class FakeMagnitude: @unchecked Sendable {
    let server: HTTPServer
    let port: Int
    let idsFile: String
    let chatPaths = LockedBox([String]())

    init(ids: [String]) throws {
        let dir = tempDir()
        idsFile = dir + "/ids"
        try ids.map { $0 + "\n" }.joined().write(toFile: idsFile, atomically: true, encoding: .utf8)
        let idsFile = self.idsFile, chatPaths = self.chatPaths
        server = HTTPServer(port: 0) { req in
            switch (req.method, req.path) {
            case ("GET", "/inference/v1/models"):
                let ids = ((try? String(contentsOfFile: idsFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
                return .json(["object": "list", "data": .array(ids.map { ["id": .string($0), "object": "model"] })] as JSONValue)
            case ("POST", "/inference/v1/chat/completions"):
                let body = (try? JSONDecoder().decode(JSONValue.self, from: req.body)) ?? .null
                chatPaths.update { $0.append(body["model"]?.stringValue ?? "") }
                return .json(["usage": ["completion_tokens": 40]] as JSONValue)
            default:
                return .error(404, "nope")
            }
        }
        port = Int(try server.start())
    }

    func setIDs(_ ids: [String]) { try? ids.map { $0 + "\n" }.joined().write(toFile: idsFile, atomically: true, encoding: .utf8) }
}

/// A stand-in `magnitude` command: logs each call with the port it was given; `models folders add`
/// makes the service list `found`; `models load local:broken…` fails the way an unsupported model does.
func fakeMagnitudeCLI(idsFile: String, found: String?) -> (path: String, log: String) {
    let dir = tempDir()
    let log = dir + "/calls.log"
    let script = """
    #!/bin/sh
    echo "$MAGNITUDE_PORT $*" >> '\(log)'
    case "$1 $2" in
      "models folders") \(found.map { "echo '\($0)' >> '\(idsFile)'" } ?? ":") ;;
      "models load") case "$3" in local:broken*) echo "No kernels for the nemochonk architecture"; exit 3 ;; esac ;;
    esac
    exit 0
    """
    let path = dir + "/magnitude"
    FileManager.default.createFile(atPath: path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
    return (path, log)
}

func calls(_ log: String) -> [String] {
    ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
}

func ggufRecord(path: String, name: String, kind: ModelSourceKind, arch: String = "muse-glimmer") -> ModelRecord {
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    writeGGUF(path, arch: arch)
    var m = ModelRecord(id: Registry.modelID(path: path, name: name), name: name, path: path, sizeBytes: Files.size(atPath: path),
                        format: .gguf, quant: "", source: "", sourceKind: kind, engines: [], notes: "", kind: .text)
    m.architecture = arch
    return m
}

/// A real GGUF of `arch` in its own folder, as the library scan finds it.
func archModel(_ name: String, arch: String) -> ModelRecord {
    let dir = tempDir()
    writeGGUF(dir + "/\(name).gguf", arch: arch)
    return Registry.scan(ScanRoots(localDirectories: [dir]))[0]
}

func makeMagnitudeChecks() -> [Check] { [
    ("magnitude: IDs for files in the Hugging Face cache, and local: IDs matched by name", {
        expectEqual(MagnitudeAdapter.huggingFaceID(path: "/h/hub/models--magnitudedev--Muse-Glimmer-1.5-30B-GGUF/snapshots/abc/IQ3_XXS/M-IQ3_XXS.gguf"),
                    "hf:magnitudedev/Muse-Glimmer-1.5-30B-GGUF/IQ3_XXS/M-IQ3_XXS.gguf")
        expectEqual(MagnitudeAdapter.huggingFaceID(path: "/h/hub/models--o--a--b/snapshots/r/x.gguf"), "hf:o/a--b/x.gguf")
        expectEqual(MagnitudeAdapter.huggingFaceID(path: "/Users/me/.ghoststate/models/o/R/x.gguf"), nil)
        let gemma = ggufRecord(path: tempDir() + "/lmstudio-community/G/gemma-4-12B-Instruct-Q8_0.gguf", name: "gemma-4-12B-Instruct-Q8_0", kind: .lmstudio)
        let ids = ["hf:o/R/other.gguf", "local:gemma-4-12b-instruct-q8_0:41ad09c2e7f3", "local:qwen-q4_k_m:aa"]
        expectEqual(MagnitudeAdapter.matchID(for: gemma, among: ids), "local:gemma-4-12b-instruct-q8_0:41ad09c2e7f3")
        // Two copies with the same name can't be told apart by name: no guess.
        expectEqual(MagnitudeAdapter.matchID(for: gemma, among: ids + ["local:gemma-4-12b-instruct-q8_0:ffff"]), nil)
        expectEqual(MagnitudeAdapter.matchID(for: gemma, among: ["local:gemma-4-12b-instruct:41"]), nil)
    }),
    ("magnitude: runs GGUF files of the families it has kernels for; never runs its installer", {
        let mag = MagnitudeAdapter(executable: "/usr/bin/true")
        for arch in ["muse-glimmer", "qwen35moe", "nemochonk", "gemma4", "lfm3"] {
            expect(mag.compatibility(with: archModel("M-\(arch)-Q4_K_M", arch: arch)).isCompatible, arch)
        }
        expectEqual(mag.compatibility(with: archModel("Old-Q4_K_M", arch: "qwen3")),
                    .incompatible("Magnitude doesn't run the qwen3 architecture; use llama.cpp."))
        expect(!mag.compatibility(with: archModel("Glimmer-DFlash", arch: "dflash")).isCompatible, "drafter")
        expect(!mag.compatibility(with: fakeModel()).isCompatible, "no architecture named")
        expect(!mag.compatibility(with: ollamaRecord("qwen3:8b")).isCompatible, "ollama store")
        expect(!mag.compatibility(with: fakeModel("Folder", format: .safetensors)).isCompatible, "safetensors")
        expectEqual(mag.hubFormats, [.gguf])
        expectEqual(mag.detect().executablePath, "/usr/bin/true")
        expectEqual(MagnitudeAdapter(executable: "/nonexistent/magnitude", appPath: "/nonexistent/Magnitude.app").detect().installed, false)
        let spec = mag.serverLaunchSpec(port: 10123)
        expectEqual(spec?.arguments, ["serve"])
        expectEqual(spec?.environment["MAGNITUDE_PORT"], "10123")
        expectEqual(mag.apiPath, "/inference/v1")
        expectEqual(mag.install?.command, nil)
        expectEqual(mag.install?.terminalCommand, "curl -fsSL https://magnitude.dev/install.sh | sh")
        expect(EngineManager.standardAdapters().contains { $0.id == "magnitude" }, "registered")
        let h = try await ServiceHarness.make(adapters: [MagnitudeAdapter(port: freePort(), executable: "/usr/bin/true")])
        defer { h.server.stop() }
        do { _ = try await h.client.install(engineID: "magnitude"); expect(false, "download recipe ran") }
        catch { expect("\(error.localizedDescription)".contains("magnitude.dev"), error.localizedDescription) }
        // Saved runs from before the API path existed still go to /v1.
        let saved = EngineRun(engineID: "llama.cpp", modelID: "m", modelName: "M", modelPath: "/m", port: 9,
                              servedModelName: "M", options: LaunchOptions(), pid: 1, startedAt: Date())
        let json = try GhostJSON.encoder().encode(saved)
        expect(!String(decoding: json, as: UTF8.self).contains("api"), String(decoding: json, as: UTF8.self))
        expectEqual(try GhostJSON.decoder().decode(EngineRun.self, from: json).baseURL, "http://127.0.0.1:9/v1")
    }),
    ("magnitude: loads by Magnitude's ID, answers under /inference/v1, stops the model, watches Ghost State's folder", {
        let hub = tempDir() + "/hub"
        let hfModel = ggufRecord(path: hub + "/models--magnitudedev--Glimmer-GGUF/snapshots/r1/IQ3_XXS/Glimmer-IQ3_XXS.gguf",
                                 name: "magnitudedev/Glimmer-GGUF", kind: .huggingface)
        let hfID = "hf:magnitudedev/Glimmer-GGUF/IQ3_XXS/Glimmer-IQ3_XXS.gguf"
        let fake = try FakeMagnitude(ids: [hfID])
        defer { fake.server.stop() }
        let cli = fakeMagnitudeCLI(idsFile: fake.idsFile, found: "local:tiny-q4_k_m:0a1b2c")
        let mgr = makeManager([MagnitudeAdapter(port: fake.port, executable: cli.path, scanWait: 5)])

        let outcome = try await mgr.start(engineID: "magnitude", model: hfModel, options: LaunchOptions(contextTokens: 32768))
        expectEqual(outcome.run.servedModelName, hfID)
        expectEqual(outcome.run.pid, 0)                                   // the user's server, not ours
        expectEqual(outcome.run.baseURL, "http://127.0.0.1:\(fake.port)/inference/v1")
        expectEqual(calls(cli.log), ["\(fake.port) models load \(hfID)"])  // no context pinned in Magnitude's settings
        let st = await state(mgr, "magnitude")
        expectEqual(st?.status, .running)
        expectEqual(st?.isService, true)
        expect((st?.footprintBytes ?? 0) > 0, "memory reported")
        let bench = try await mgr.benchmark(engineID: "magnitude")
        expectEqual(bench.tokens, 40)
        expectEqual(fake.chatPaths.get(), [hfID])

        // A file Magnitude doesn't list yet: it is told to watch the folder, then the model is found by name.
        let tiny = archModel("Tiny-Q4_K_M", arch: "llama")
        _ = try await mgr.start(engineID: "magnitude", model: tiny)
        let log = calls(cli.log)
        expect(log.contains("\(fake.port) models stop \(hfID)"), "first model stopped: \(log)")
        expect(log.contains("\(fake.port) models folders add \((tiny.path as NSString).deletingLastPathComponent)"), "\(log)")
        expect(log.contains("\(fake.port) models load local:tiny-q4_k_m:0a1b2c"), "\(log)")
        expectEqual(await state(mgr, "magnitude")?.run?.servedModelName, "local:tiny-q4_k_m:0a1b2c")

        // Gone from Magnitude's list behind our back: reported, not shown as running.
        fake.setIDs([hfID])
        let after = await state(mgr, "magnitude")
        expectEqual(after?.status, .external)
        expect(after?.lastExit?.contains("no longer loaded") == true, after?.lastExit ?? "nil")
    }),
    ("magnitude: a model it can't find or can't run says why", {
        let fake = try FakeMagnitude(ids: ["local:broken-q2:99"])
        defer { fake.server.stop() }
        let cli = fakeMagnitudeCLI(idsFile: fake.idsFile, found: nil)
        let mgr = makeManager([MagnitudeAdapter(port: fake.port, executable: cli.path, scanWait: 0.5)])
        await expectThrows({ _ = try await mgr.start(engineID: "magnitude", model: archModel("Missing-Q4_K_M", arch: "llama")) },
                           { "\($0.localizedDescription)".contains("Magnitude does not list Missing-Q4_K_M") }, "unlisted")
        await expectThrows({ _ = try await mgr.start(engineID: "magnitude", model: archModel("broken-Q2", arch: "nemochonk")) },
                           { "\($0.localizedDescription)".contains("No kernels for the nemochonk architecture") }, "load refused")
        expectEqual(await state(mgr, "magnitude")?.run, nil)
    }),
    ("magnitude: offered for a GGUF of a family it runs when installed, named to install when not", {
        for installed in [true, false] {
            let mag = installed ? MagnitudeAdapter(port: freePort(), executable: "/usr/bin/true")
                                : MagnitudeAdapter(port: freePort(), executable: "/nonexistent/magnitude", appPath: "/nonexistent/Magnitude.app")
            let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort()), mag])
            defer { h.server.stop() }
            writeGGUF(h.modelsDir + "/Glimmer-IQ3_XXS.gguf", arch: "muse-glimmer")
            writeGGUF(h.modelsDir + "/Old-Q4_K_M.gguf", arch: "qwen3")
            let models = try await h.client.models()
            let glimmer = models.first { $0.name == "Glimmer-IQ3_XXS" }, old = models.first { $0.name == "Old-Q4_K_M" }
            expectEqual(glimmer?.engines.contains("magnitude"), installed)
            expectEqual(glimmer?.enginesNotInstalled.contains("magnitude"), !installed)
            expectEqual(old?.engines.contains("magnitude"), false)              // a family it has no kernels for
            expectEqual(old?.enginesNotInstalled.contains("magnitude"), false)
            let engine = try await h.client.state().engines.first { $0.id == "magnitude" }
            expectEqual(engine?.installed, installed)
            expectEqual(engine?.install?.terminalCommand, "curl -fsSL https://magnitude.dev/install.sh | sh")
            expectEqual(engine?.install?.command, nil)                          // shown, never run
        }
    }),
    ("magnitude: starts `magnitude serve` on its port when nothing answers", {
        let port = freePort()
        let mgr = makeManager([MagnitudeAdapter(port: port, executable: "/usr/bin/false")])
        do { _ = try await mgr.start(engineID: "magnitude", model: archModel("Tiny-Q4_K_M", arch: "llama")); expect(false, "started") }
        catch let e as EngineError {
            if case .exitedDuringStartup(let engine, let code, _) = e { expectEqual(engine, "Magnitude"); expectEqual(code, 1) } else { expect(false, "\(e)") }
        }
    }),
] }
