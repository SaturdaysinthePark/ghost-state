import Foundation
import GhostCore

/// A stand-in Ollama server: version, load/unload through /api/generate, /api/ps, and chat.
final class FakeOllama: @unchecked Sendable {
    let loaded = LockedBox(Set<String>())
    let known: Set<String>
    let server: HTTPServer
    let port: Int

    init(models: Set<String>) throws {
        let loaded = self.loaded
        known = models
        server = HTTPServer(port: 0) { req in
            switch (req.method, req.path) {
            case ("GET", "/api/version"): return .json(["version": "0.0-fake"] as JSONValue)
            case ("GET", "/api/ps"):
                return .json(["models": .array(loaded.get().sorted().map { ["name": .string($0)] })] as JSONValue)
            case ("POST", "/api/generate"):
                let body = (try? JSONDecoder().decode(JSONValue.self, from: req.body)) ?? .null
                guard let name = body["model"]?.stringValue, models.contains(name) else {
                    return .json(["error": "model not found"] as JSONValue, status: 404)
                }
                if body["keep_alive"]?.numberValue == 0 { loaded.update { $0.remove(name) } }
                else { loaded.update { _ = $0.insert(name) } }
                return .json(["done": true] as JSONValue)
            case ("POST", "/v1/chat/completions"):
                return .json(["usage": ["completion_tokens": 50]] as JSONValue)
            default:
                return .error(404, "nope")
            }
        }
        port = Int(try server.start())
    }
}

func ollamaRecord(_ name: String) -> ModelRecord {
    ModelRecord(id: Registry.modelID(path: "/o/\(name)", name: name), name: name, path: "/o/\(name)", sizeBytes: 1,
                format: .gguf, quant: "", source: "", sourceKind: .ollama, engines: [], notes: "", kind: .text)
}

func makeMoreEngineChecks() -> [Check] { [
    ("ollama store: manifests become models with sizes and metadata", {
        let store = tempDir()
        let blob = store + "/blobs/sha256-abc"
        writeGGUF(blob, arch: "qwen3")
        let manifest: [String: Any] = ["layers": [
            ["mediaType": "application/vnd.ollama.image.model", "digest": "sha256:abc", "size": 4000],
            ["mediaType": "application/vnd.ollama.image.template", "digest": "sha256:def", "size": 100],
        ]]
        writeJSON(store + "/manifests/registry.ollama.ai/library/qwen3/8b", manifest)
        writeJSON(store + "/manifests/registry.ollama.ai/someone/tool/latest", manifest)
        let models = Registry.scan(ScanRoots(ollamaModels: store))
        let q = models.first { $0.name == "qwen3:8b" }
        expectEqual(q?.sourceKind, .ollama)
        expectEqual(q?.sizeBytes, 4100)
        expectEqual(q?.kind, .text)
        expectEqual(q?.architecture, "qwen3")
        expectEqual(q?.source, "https://ollama.com/library/qwen3")
        expect(models.contains { $0.name == "someone/tool:latest" }, "\(models.map(\.name))")
        // Only Ollama runs them; llama.cpp would be handed a manifest, not a GGUF file.
        expect(OllamaAdapter().compatibility(with: q!).isCompatible, "ollama")
        expect(!LlamaCppAdapter().compatibility(with: q!).isCompatible, "llama.cpp refuses")
        // Ollama shares blobs between models, so Ghost State never deletes them itself.
        expectThrowsLibrary(.outsideLibrary("Ollama models are removed with Ollama (ollama rm qwen3:8b)")) {
            try Library.moveToTrash(q!, confirmName: q!.name, roots: ScanRoots(ollamaModels: store), running: [])
        }
    }),
    ("comfyui: model folders by role, and the install is found", {
        let home = tempDir()
        let install = home + "/ComfyUI-Installs/ComfyUI"
        writeFile(install + "/ComfyUI/main.py", bytes: 10)
        writeFile(install + "/standalone-env/bin/python3", bytes: 10)
        chmod(install + "/standalone-env/bin/python3", 0o755)
        writeJSON(home + "/Library/Application Support/Comfy Desktop/installations.json",
                  ["list": 0])   // wrong shape is ignored…
        try JSONSerialization.data(withJSONObject: [["installPath": install]])
            .write(to: URL(fileURLWithPath: home + "/Library/Application Support/Comfy Desktop/installations.json"))
        let shared = home + "/ComfyUI-Shared/models"
        writeFile(shared + "/checkpoints/sdxl.safetensors", bytes: 300)
        writeFile(shared + "/loras/style.safetensors", bytes: 20)
        writeFile(shared + "/unet/flux-Q4_K_M.gguf", bytes: 200)
        writeJSON(home + "/Library/Application Support/Comfy Desktop/settings.json", ["modelsDirs": [shared]])

        expectEqual(ComfyUIInstall.find(home: home)?.python, install + "/standalone-env/bin/python3")
        // A Python that has PyTorch wins over one that does not.
        writeFile(home + "/ComfyUI-Installs/nodes-env/bin/python3", bytes: 10)
        chmod(home + "/ComfyUI-Installs/nodes-env/bin/python3", 0o755)
        writeFile(home + "/ComfyUI-Installs/nodes-env/lib/python3.12/site-packages/torch/__init__.py", bytes: 1)
        let found = ComfyUIInstall.find(home: home)
        expectEqual(found?.directory, install + "/ComfyUI")
        expectEqual(found?.python, home + "/ComfyUI-Installs/nodes-env/bin/python3")
        expectEqual(ComfyUIInstall.modelFolders(home: home), [shared])

        let models = Registry.scan(ScanRoots(comfyUIModels: [shared]))
        func m(_ n: String) -> ModelRecord? { models.first { $0.name == n } }
        expectEqual(m("sdxl")?.kind, .image)
        expectEqual(m("style")?.kind, .component)
        expectEqual(m("flux-Q4_K_M")?.kind, .image)     // a GGUF in unet/ is an image model, not text
        expectEqual(m("flux-Q4_K_M")?.engines, ["comfyui"])
        let comfy = ComfyUIAdapter(locate: { found })
        expect(comfy.compatibility(with: m("sdxl")!).isCompatible, "image ok")
        expect(!comfy.compatibility(with: fakeModel()).isCompatible, "text refused")
        let spec = try comfy.launchSpec(for: m("sdxl")!, port: 8188, options: LaunchOptions())
        expectEqual(spec.executable, found?.python)
        expect(spec.arguments.starts(with: [install + "/ComfyUI/main.py", "--listen", "127.0.0.1", "--port", "8188"]), "\(spec.arguments)")
    }),
    ("mlx: runs MLX folders, refuses GGUF", {
        let hf = tempDir()
        let snap = hf + "/models--mlx-community--Chat-4bit/snapshots/r1"
        writeJSON(snap + "/config.json", ["architectures": ["Qwen3ForCausalLM"], "model_type": "qwen3"])
        writeFile(snap + "/model.safetensors", bytes: 10)
        let m = Registry.scan(ScanRoots(huggingFaceCache: hf))[0]
        let mlx = MLXAdapter()
        expect(mlx.compatibility(with: m).isCompatible, "mlx folder")
        expect(!mlx.compatibility(with: fakeModel()).isCompatible, "gguf refused")
        let spec = try mlx.launchSpec(for: m, port: 9000, options: LaunchOptions())
        expectEqual(Array(spec.arguments.prefix(6)), ["--model", m.path, "--host", "127.0.0.1", "--port", "9000"])
    }),
    ("service engines: load into a running server, report, benchmark, unload", {
        let fake = try FakeOllama(models: ["qwen3:8b", "llama3:8b"])
        defer { fake.server.stop() }
        let ollama = OllamaAdapter(port: fake.port, executable: "/usr/bin/true")
        let mgr = makeManager([ollama])
        let model = ollamaRecord("qwen3:8b")
        let outcome = try await mgr.start(engineID: "ollama", model: model, options: LaunchOptions(contextTokens: 8192))
        expectEqual(outcome.run.servedModelName, "qwen3:8b")
        expectEqual(outcome.run.pid, 0)                     // the user's server, not ours
        expectEqual(fake.loaded.get(), ["qwen3:8b"])
        let st = await mgr.states().first { $0.id == "ollama" }
        expectEqual(st?.status, .running)
        expectEqual(st?.isService, true)
        let bench = try await mgr.benchmark(engineID: "ollama")
        expectEqual(bench.tokens, 50)
        // Switching models unloads the first.
        _ = try await mgr.start(engineID: "ollama", model: ollamaRecord("llama3:8b"))
        expectEqual(fake.loaded.get(), ["llama3:8b"])
        // Unloaded behind our back: reported, not shown as running.
        fake.loaded.set([])
        let after = await mgr.states().first { $0.id == "ollama" }
        expectEqual(after?.status, .external)               // server up, our model gone
        expect(after?.lastExit?.contains("no longer loaded") == true, after?.lastExit ?? "nil")
        // Errors from the server come through.
        do { _ = try await mgr.start(engineID: "ollama", model: ollamaRecord("missing:1b")); expect(false, "loaded a missing model") }
        catch { expect("\(error.localizedDescription)".contains("model not found"), error.localizedDescription) }
    }),
    ("service engines: a server that dies at launch is reported with its log", {
        let ollama = OllamaAdapter(port: freePort(), executable: "/usr/bin/false")
        let mgr = makeManager([ollama])
        do { _ = try await mgr.start(engineID: "ollama", model: ollamaRecord("qwen3:8b")); expect(false, "started") }
        catch let e as EngineError {
            if case .exitedDuringStartup(_, let code, _) = e { expectEqual(code, 1) } else { expect(false, "\(e)") }
        }
    }),
    ("access token: helpers starting at once on a new Mac agree on one, and a damaged one is replaced", {
        for _ in 0..<10 {
            let dir = URL(fileURLWithPath: tempDir())
            let all = try await withThrowingTaskGroup(of: String.self) { g in
                for _ in 0..<16 { g.addTask { try GhostService.loadOrCreateToken(in: dir) } }
                var out = Set<String>(); for try await t in g { out.insert(t) }; return out
            }
            expectEqual(all.count, 1)
            expectEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["token"])
        }
        let dir = URL(fileURLWithPath: tempDir())
        try Data("short".utf8).write(to: dir.appendingPathComponent("token"))
        let new = try GhostService.loadOrCreateToken(in: dir)
        expectEqual(new.count, 64); expectEqual(try GhostService.loadOrCreateToken(in: dir), new)
        expectEqual((try FileManager.default.attributesOfItem(atPath: dir.path + "/token")[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }),
    ("first run: the best next step for what is on this Mac", {
        let gb = 1_073_741_824.0
        func mem(_ total: Double, _ free: Double) -> MemoryInfo { MemoryInfo(totalBytes: UInt64(total * gb), availableBytes: UInt64(free * gb)) }
        func m(_ name: String, _ size: Double, engines: [String] = ["llamacpp"], kind: ModelKind = .text) -> ModelRecord {
            var r = ModelRecord(id: name, name: name, path: "/m/" + name, sizeBytes: Int64(size * 1e9), format: .gguf, quant: "", source: "", sourceKind: .local, engines: engines, notes: "")
            r.kind = kind; return r
        }
        func step(_ models: [ModelRecord], llama: Bool = true, memory: MemoryInfo, disk: Int64? = nil) -> FirstRun.Step {
            FirstRun.plan(models: models, hasLlamaCpp: llama, hasHomebrew: false, memory: memory, freeDisk: disk,
                          fits: { $0.sizeBytes < 10_000_000_000 }, engineFor: { $0.name.hasPrefix("odd") ? nil : "llamacpp" }).step
        }
        let s = StarterModel.all
        // Nothing here: a model for this Mac, less when memory or disk is short, with llama.cpp when it is missing.
        expectEqual(step([], llama: false, memory: mem(16, 10)), .download(s[1], other: s[0], engine: "llamacpp"))
        expectEqual(step([], memory: mem(8, 3)), .download(s[0], other: nil, engine: nil))
        expectEqual(step([], memory: mem(36, 20)), .download(s[2], other: s[1], engine: nil))
        expectEqual(step([], memory: mem(36, 9)), .download(s[1], other: s[0], engine: nil))
        expectEqual(step([], memory: mem(64, 50)), .download(s[3], other: s[2], engine: nil))
        expectEqual(step([], memory: mem(64, 50), disk: 9_000_000_000), .download(s[1], other: s[0], engine: nil))
        // Models here: the largest that fits, and the smallest. Too big, not text and Apple's own don't count.
        let big = m("big", 20), good = m("good", 6), small = m("small", 1), voice = m("voice", 2, kind: .voice)
        expectEqual(step([small, big, voice, good], memory: mem(36, 20)), .start(good, other: small))
        expectEqual(step([big, voice], memory: mem(36, 20)), .download(s[2], other: s[1], engine: nil))
        // Models but nothing to run them: only the engine is fetched.
        let idle = m("idle", 6, engines: []), odd = m("odd", 7, engines: [])
        expectEqual(step([idle, odd], llama: false, memory: mem(36, 20)), .installEngine("llamacpp", then: idle, other: nil))
        expectEqual(step([odd], llama: false, memory: mem(36, 20)), .download(s[2], other: s[1], engine: "llamacpp"))
    }),
    ("install: recipes, and websites are not run", {
        // llama.cpp: Homebrew where it is there; the project's own build where it isn't, and that copy stays its own.
        let home = tempDir(), brew: @Sendable (String) -> String? = { $0 == "brew" ? "/b/brew" : nil }
        expectEqual(LlamaCppAdapter(home: home, onPath: brew).install?.command, ["brew", "install", "llama.cpp"])
        let bare = LlamaCppAdapter(home: home, onPath: { _ in nil })
        expectEqual(bare.install?.method, .release); expect(bare.releaseBuild != nil && !bare.detect().installed, "bare")
        expect(LlamaCppAdapter(home: home, onPath: brew).releaseBuild == nil, "Homebrew's copy is Homebrew's to update")
        writeFile(home + "/versions/b10/llama-server", bytes: 4)
        try Files.writeAtomically(try JSONEncoder().encode(ReleaseSource.Installed(tag: "b10", executable: home + "/versions/b10/llama-server")), to: URL(fileURLWithPath: home + "/current.json"))
        expectEqual(LlamaCppAdapter(home: home, onPath: brew).install?.method, .release)   // Homebrew came later
        expectEqual(bare.detect().executablePath, home + "/versions/b10/llama-server")
        expectEqual(LlamaCppAdapter(home: home, onPath: { $0 == "llama-server" ? "/x/llama-server" : nil }).detect().executablePath, "/x/llama-server")
        expect(!bare.release.worthUpdating(from: "b100", to: "b110") && bare.release.worthUpdating(from: "b100", to: "b160"), "about weekly")
        expectEqual(MLXAdapter().install?.command, ["uv", "tool", "install", "mlx-lm"])
        expectEqual(LMStudioAdapter().install?.command, nil)
        expectEqual(LMStudioAdapter.modelKey(for: ModelRecord(id: "x", name: "Q", path: NSHomeDirectory() + "/.lmstudio/models/u/R/Q.gguf",
            sizeBytes: 1, format: .gguf, quant: "", source: "", sourceKind: .lmstudio, engines: [], notes: "")), "u/R/Q.gguf")
        expectEqual(LMStudioAdapter.clean("\u{1B}[32mLoading\u{1B}[0m\r50%\r100%\nDone\n"), "100%\nDone")
        let h = try await ServiceHarness.make(adapters: [LMStudioAdapter()])
        defer { h.server.stop() }
        do { _ = try await h.client.install(engineID: "lmstudio"); expect(false, "download recipe ran") }
        catch { expect("\(error.localizedDescription)".contains("lmstudio.ai"), error.localizedDescription) }
    }),
] }
