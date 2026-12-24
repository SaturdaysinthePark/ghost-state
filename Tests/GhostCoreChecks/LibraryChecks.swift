import Foundation
import GhostCore

/// Builds a small GGUF file: header, the given key/values, no tensors.
struct GGUFWriter {
    var data = Data()
    init(kvCount: Int, version: UInt32 = 3) {
        data.append(contentsOf: Array("GGUF".utf8)); u32(version); u64(0); u64(UInt64(kvCount))
    }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func i32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func str(_ s: String) { u64(UInt64(s.utf8.count)); data.append(contentsOf: Array(s.utf8)) }
    mutating func kvString(_ k: String, _ v: String) { str(k); u32(8); str(v) }
    mutating func kvU32(_ k: String, _ v: UInt32) { str(k); u32(4); u32(v) }
    mutating func kvI32(_ k: String, _ v: Int32) { str(k); u32(5); i32(v) }
    mutating func kvStringArray(_ k: String, _ items: [String]) {
        str(k); u32(9); u32(8); u64(UInt64(items.count)); for i in items { str(i) }
    }
    mutating func kvU32Array(_ k: String, count: Int) {
        str(k); u32(9); u32(4); u64(UInt64(count)); for i in 0..<count { u32(UInt32(i)) }
    }
}

func writeGGUF(_ path: String, arch: String = "llama", extra: (inout GGUFWriter) -> Int = { _ in 0 }) {
    var w = GGUFWriter(kvCount: 0)
    var body = GGUFWriter(kvCount: 0); body.data = Data()
    body.kvString("general.architecture", arch)
    body.kvU32("\(arch).context_length", 32768)
    body.kvU32("\(arch).block_count", 40)
    body.kvStringArray("tokenizer.ggml.tokens", (0..<5000).map { "tok\($0)" })
    body.kvU32Array("tokenizer.ggml.token_type", count: 5000)
    body.kvI32("\(arch).signed_thing", -7)
    let more = extra(&body)
    w = GGUFWriter(kvCount: 6 + more)
    w.data.append(body.data)
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: w.data + Data(repeating: 0, count: 64))
}

func writeJSON(_ path: String, _ object: [String: Any]) {
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: try! JSONSerialization.data(withJSONObject: object))
}

/// A Trash stand-in inside a temp folder, so checks never touch the real Trash.
func fakeTrash() -> (dir: String, mover: @Sendable (URL) throws -> URL?) {
    let dir = tempDir()
    return (dir, { url in
        let dest = URL(fileURLWithPath: dir).appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: dest)
        return dest
    })
}

func makeLibraryChecks() -> [Check] { [
    ("prismml: a release list gives the Apple Silicon archive (not the KleidiAI one), with its checksum", {
        let json = """
        [{"tag_name":"prism-b2-abc","draft":false,"assets":[
          {"name":"llama-prism-b2-abc-bin-macos-arm64-kleidiai.tar.gz","browser_download_url":"https://x/k.tar.gz","size":1},
          {"name":"llama-prism-b2-abc-bin-win-cpu-x64.zip","browser_download_url":"https://x/w.zip","size":2},
          {"name":"llama-prism-b2-abc-bin-macos-arm64.tar.gz","browser_download_url":"https://x/m.tar.gz","size":13000000,"digest":"sha256:AB12"}]},
         {"tag_name":"prism-b1-old","draft":false,"assets":[{"name":"llama-prism-b1-old-bin-macos-arm64.tar.gz","browser_download_url":"https://x/o.tar.gz","size":3}]}]
        """
        let r = PrismMLRelease.source().parse(Data(json.utf8))
        expectEqual(r?.tag, "prism-b2-abc")
        expectEqual(r?.url.absoluteString, "https://x/m.tar.gz")
        expectEqual(r?.sha256, "AB12")
        expect(PrismMLRelease.source().parse(Data("[]".utf8)) == nil, "no releases")
    }),
    ("loyal: only its engine takes Loyal 6GB's rotated files, read from the header; other engines say which does", {
        // A GGUF header with one setting and no tensors.
        func gguf(_ mode: String) throws -> String {
            var d = Data("GGUF".utf8)
            func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            func text(_ t: String) { u64(UInt64(t.utf8.count)); d.append(contentsOf: t.utf8) }
            u32(3); u64(0); u64(1); text("prism.hadamard.sign_mode"); u32(8); text(mode)
            let path = tempDir() + "/m.gguf"
            try d.write(to: URL(fileURLWithPath: path)); return path
        }
        expectEqual(GGUFHeader.customTensorTypes(path: try gguf("explicit-post")), [GGUFHeader.loyalRotation])
        expectEqual(GGUFHeader.customTensorTypes(path: try gguf("identity")), [])
        func model(_ types: [Int]) -> ModelRecord {
            var m = ModelRecord(id: "m", name: "loyal-6gb", path: "/x/loyal-6gb.gguf", sizeBytes: 1000, format: .gguf, quant: "",
                                source: "", sourceKind: .local, engines: [], notes: "", kind: .text, architecture: "qwen35")
            m.customTensorTypes = types
            return m
        }
        let mark = GGUFHeader.loyalRotation, home = tempDir() + "/loyal", loyal = LoyalAdapter(home: home)
        expect(!loyal.offered, "listed with nothing to install")
        for types in [[mark], [143, mark]] { expect(loyal.compatibility(with: model(types)).isCompatible, "\(types)") }
        for types in [[], [143], [146, mark]] { expect(!loyal.compatibility(with: model(types)).isCompatible, "\(types)") }
        for other in [LlamaCppAdapter(), SplashAdapter(), PrismMLAdapter()] as [any EngineAdapter] { expect(!other.compatibility(with: model([143, mark])).isCompatible, other.id) }
        expect(model([mark]).customQuantReason?.contains("Loyal llama.cpp") == true, "names the engine")
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: home + "/llama-server", contents: Data("#!/bin/sh\n".utf8))
        try JSONEncoder().encode(ReleaseSource.Installed(tag: "t", executable: home + "/llama-server")).write(to: URL(fileURLWithPath: home + "/current.json"))
        let spec = try loyal.launchSpec(for: model([mark]), port: 8100, options: LaunchOptions())
        expect(loyal.offered && spec.executable == home + "/llama-server" && spec.arguments.contains("--jinja"), "\(spec)")
    }),
    ("puli: its engine takes only Loyal's TQ1_G files, answers carry the credit, and engines keep ports of their own", {
        func model(_ types: [Int]) -> ModelRecord {
            var m = ModelRecord(id: "m", name: "Loyal-Puli-1.5-30B-TQ1_G", path: "/x/p.gguf", sizeBytes: 1000, format: .gguf, quant: "",
                                source: "", sourceKind: .local, engines: [], notes: "", kind: .text, architecture: "muse-glimmer")
            m.customTensorTypes = types
            return m
        }
        let puli = PuliAdapter(home: tempDir() + "/puli")
        expect(!puli.offered && puli.compatibility(with: model([144])).isCompatible, "takes TQ1_G")
        for types in [[], [143], [144, 146], [GGUFHeader.loyalRotation]] { expect(!puli.compatibility(with: model(types)).isCompatible, "\(types)") }
        for other in [LlamaCppAdapter(), SplashAdapter(), PrismMLAdapter(), LoyalAdapter()] as [any EngineAdapter] { expect(!other.compatibility(with: model([144])).isCompatible, other.id) }
        expectEqual(ModelCredit.of("Loyal-Puli-1.5-30B-TQ1_G"), "Powered by Loyal Puli 1.5 by Loyal"); expectEqual(ModelCredit.of("loyal-6gb"), nil)
        let ports = ([LoyalAdapter(), PuliAdapter()] as [any EngineAdapter] + EngineManager.standardAdapters().filter { !["loyal", "puli"].contains($0.id) && $0.defaultPort > 0 }).map(\.defaultPort)
        expectEqual(ports.filter { p in ports.filter { $0 == p }.count > 1 && [8105, 8106].contains(p) }, [])
        let choice = { (n: String, only: String?) in HubChoice(variant: HubVariant(name: n, quant: "", files: [HubFile(path: n + ".gguf", size: 5000)]), fit: FitEstimate.estimate(model: model([]), contextTokens: 4096, memory: SystemStats.memory(), freedByStopping: 0), downloaded: false, onlyEngine: only) }
        let both = HubSize([choice("a", "puli"), choice("b", nil)])
        expect(both?.only == ["puli"] && both?.ordinary == true, "a repository with both kinds")
    }),
    ("discover: sizes and kinds come from Hugging Face's list, and engines that can't load a model aren't offered", {
        func model(_ json: String) throws -> HubModel { try JSONDecoder().decode(HubModel.self, from: Data(json.utf8)) }
        let one = try model(#"{"id":"LoyalAI/loyal-6gb","tags":["gguf"],"gguf":{"total":26895998464,"architecture":"qwen35","totalFileSize":6163839520},"siblings":[{"rfilename":"README.md"},{"rfilename":"loyal-6gb.gguf"}]}"#)
        expectEqual(one.facts.typicalBytes, 6_163_839_520); expectEqual(one.facts.billions, 27)
        // Several sizes: the one listed could be any of them, so the usual one is worked out from the parameters.
        let several = try model(#"{"id":"o/Puli-30B-GGUF","tags":["gguf"],"gguf":{"total":27854794240,"architecture":"llama","totalFileSize":55725521120},"siblings":[{"rfilename":"a-Q4_K_M.gguf"},{"rfilename":"a-F16.gguf"}]}"#)
        expect(several.listedBytes == nil && abs(Double(several.facts.typicalBytes ?? 0) / 1e9 - 16.9) < 0.1, "\(several.facts)")
        let draft = try model(#"{"id":"o/M-9B-gguf","tags":["gguf"],"gguf":{"total":1470621184,"architecture":"dflash","totalFileSize":1},"siblings":[{"rfilename":"d.gguf"}]}"#)
        expect(draft.modelType == nil && draft.listedBytes == nil && draft.facts.billions == 9, "a draft model's size taken for the model's")
        // A picture reader beside a 35B model, and a tiny file where the name says no size.
        let helper = try model(#"{"id":"o/Qwen4-35B-A3B-GGUF","tags":["gguf"],"gguf":{"total":26000000,"architecture":"clip"},"siblings":[{"rfilename":"a.gguf"},{"rfilename":"b.gguf"}]}"#)
        expect(helper.facts.billions == 35 && (helper.facts.typicalBytes ?? 0) > 20_000_000_000, "\(helper.facts)")
        let tiny = try model(#"{"id":"o/DeepSeek-V9-GGUF","tags":["gguf"],"gguf":{"total":115000000,"architecture":"x"},"siblings":[{"rfilename":"a.gguf"},{"rfilename":"b.gguf"}]}"#)
        expect(tiny.facts.typicalBytes == nil && tiny.facts.billions == nil, "\(tiny.facts)")
        let mlx = try model(#"{"id":"LoyalAI/Loyal-Puli-30B-MLX","library_name":"mlx","pipeline_tag":"text-generation","tags":["mlx"],"config":{"model_type":"puli"},"safetensors":{"total":6916315016,"totalFileSize":6969393848}}"#)
        expectEqual(mlx.listedBytes, 6_969_393_848); expectEqual(mlx.modelType, "puli")
        // It survives the trip from the helper to the app.
        let again = try GhostJSON.decoder().decode(HubModel.self, from: GhostJSON.encoder().encode(mlx))
        expect(again.modelType == "puli" && again.listedBytes == mlx.listedBytes, "\(again)")
        func runs(_ m: HubModel) -> Set<String> { Set(EngineManager.standardAdapters().filter { $0.runsHubRepo(m) }.map(\.id)) }
        expectEqual(runs(several), ["llamacpp", "magnitude"])
        expectEqual(runs(one).subtracting(["loyal"]), [])
        expect(runs(LoyalAdapter.asOrdinary(one)).isSuperset(of: ["llamacpp", "splash"]), "a copy in an ordinary format")
        expect(!runs(mlx).contains("splash"), "\(runs(mlx))")
        let root = tempDir(), home = root + "/lib/python3.13/site-packages/mlx_lm"
        try FileManager.default.createDirectory(atPath: home + "/models", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: home + "/models/llama.py", contents: Data())
        try Data("MODEL_REMAPPING = {\n    \"mistral\": \"llama\",  # same\n}\n".utf8).write(to: URL(fileURLWithPath: home + "/utils.py"))
        let known = MLXModelTypes.types(python: root, package: "mlx_lm")
        expect(known == ["llama", "mistral"] && MLXModelTypes.loads("mistral", known: known) && !MLXModelTypes.loads("puli", known: known) && MLXModelTypes.loads("puli", known: nil), "\(known)")
    }),
    ("prismml: runs files in PrismML's formats; llama.cpp and Splash refuse PQ2_0 but try PTQ1_0", {
        func model(_ types: [Int]) -> ModelRecord {
            var m = ModelRecord(id: "m", name: "Bonsai", path: "/x/Bonsai.gguf", sizeBytes: 1000, format: .gguf, quant: "",
                                source: "", sourceKind: .local, engines: [], notes: "", kind: .text, architecture: "qwen35")
            m.customTensorTypes = types
            return m
        }
        let home = tempDir() + "/prism"
        let prism = PrismMLAdapter(home: home)
        expect(!prism.detect().installed, "not installed yet")
        expect(prism.compatibility(with: model([142])).isCompatible, "PQ2_0")
        expect(prism.compatibility(with: model([143])).isCompatible, "PTQ1_0")
        expect(!prism.compatibility(with: model([])).isCompatible, "standard files stay with llama.cpp")
        expect(!prism.compatibility(with: model([143, 146])).isCompatible, "PTQ1_S needs a patched build")
        expect(!LlamaCppAdapter().compatibility(with: model([142])).isCompatible, "stock llama.cpp cannot read PQ2_0")
        expect(LlamaCppAdapter().compatibility(with: model([143])).isCompatible, "PTQ1_0 is tried on llama.cpp")
        expect(!LlamaCppAdapter().compatibility(with: model([146])).isCompatible, "PTQ1_S is refused")
        expect(model([142]).customQuantReason?.contains("PrismML") == true, "names the engine")
        expect(model([146]).customQuantReason?.contains("patched build") == true, "custom build")
        // An installed build is found through current.json and started with llama.cpp's flags.
        try FileManager.default.createDirectory(atPath: home + "/versions/t/bin", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: home + "/versions/t/bin/llama-server", contents: Data("#!/bin/sh\n".utf8))
        let installed = ReleaseSource.Installed(tag: "t", executable: home + "/versions/t/bin/llama-server")
        try JSONEncoder().encode(installed).write(to: URL(fileURLWithPath: home + "/current.json"))
        expectEqual(prism.detect().executablePath, installed.executable)
        expectEqual(PrismMLRelease.source().findProgram(in: home + "/versions/t"), installed.executable)
        let spec = try prism.launchSpec(for: model([142]), port: 8096, options: LaunchOptions())
        expectEqual(spec.executable, installed.executable)
        expect(spec.arguments.contains("--jinja") && spec.arguments.contains("8096"), "llama-server flags")
    }),
    ("gguf: tensor types no standard engine reads are found, ordinary ones are not", {
        func file(_ name: String, types: [UInt32]) -> String {
            let dir = tempDir()
            let path = dir + "/" + name
            writeGGUF(path)
            var data = FileManager.default.contents(atPath: path)!
            data.removeLast(64)
            var count = UInt64(types.count).littleEndian
            data.replaceSubrange(8..<16, with: withUnsafeBytes(of: &count) { Data($0) })
            var w = GGUFWriter(kvCount: 0); w.data = Data()
            for (i, t) in types.enumerated() { w.str("blk.\(i).weight"); w.u32(2); w.u64(32); w.u64(8); w.u32(t); w.u64(UInt64(i) * 64) }
            FileManager.default.createFile(atPath: path, contents: data + w.data + Data(repeating: 0, count: 64))
            return path
        }
        expectEqual(GGUFHeader.customTensorTypes(path: file("ok.gguf", types: [0, 1, 12, 30, 39])), [])
        expectEqual(GGUFHeader.customTensorTypes(path: file("odd.gguf", types: [12, 146, 146, 200])), [146, 200])
        expectEqual(GGUFHeader.customTensorTypes(path: tempDir() + "/missing.gguf"), nil)
        expectEqual(GGUFHeader.customTensorTypes(path: { let p = file("cut.gguf", types: [146, 146]); let d = FileManager.default.contents(atPath: p)!; FileManager.default.createFile(atPath: p, contents: d.prefix(d.count - 90)); return p }()), nil)
    }),
    ("gguf: header keys are read; big arrays are skipped; negative ints survive", {
        let dir = tempDir()
        writeGGUF(dir + "/m.gguf", arch: "qwen4moe") { w in w.kvString("general.size_label", "35B-A3B"); return 1 }
        let kv = GGUFHeader.read(path: dir + "/m.gguf")
        expectEqual(kv?["general.architecture"]?.stringValue, "qwen4moe")
        expectEqual(kv?["qwen4moe.context_length"]?.intValue, 32768)
        expectEqual(kv?["qwen4moe.block_count"]?.intValue, 40)
        expectEqual(kv?["qwen4moe.signed_thing"]?.intValue, -7)
        expectEqual(kv?["tokenizer.ggml.tokens"], .array(count: 5000))
        expectEqual(kv?["general.size_label"]?.stringValue, "35B-A3B")
    }),
    ("gguf: non-GGUF, truncated and absurd files are rejected, not crashed on", {
        let dir = tempDir()
        writeFile(dir + "/junk.gguf", bytes: 100)
        expect(GGUFHeader.read(path: dir + "/junk.gguf") == nil, "junk")
        writeGGUF(dir + "/ok.gguf")
        let full = FileManager.default.contents(atPath: dir + "/ok.gguf")!
        FileManager.default.createFile(atPath: dir + "/cut.gguf", contents: full.prefix(200))
        expect(GGUFHeader.read(path: dir + "/cut.gguf") == nil, "truncated")
        var w = GGUFWriter(kvCount: 1); w.str("k"); w.u32(8); w.u64(UInt64.max)   // string claiming 16 EB
        FileManager.default.createFile(atPath: dir + "/huge.gguf", contents: w.data)
        expect(GGUFHeader.read(path: dir + "/huge.gguf") == nil, "absurd length")
        expect(GGUFHeader.read(path: dir + "/missing.gguf") == nil, "missing")
        // A size limit stops reading early.
        expect(GGUFHeader.read(path: dir + "/ok.gguf", limit: 1000) == nil, "limit")
    }),
    ("inspect: folders are classified by their config files", {
        let hf = tempDir()
        func snap(_ repo: String) -> String { hf + "/models--o--\(repo)/snapshots/r1" }
        writeJSON(snap("Ideo-4.6-fp8") + "/model_index.json", ["_class_name": "IdeoPipeline"])
        writeFile(snap("Ideo-4.6-fp8") + "/transformer/x.safetensors", bytes: 10)
        writeJSON(snap("Ideo-4.6-MLX-5bit") + "/model_index.json", ["_class_name": "IdeoPipeline"])
        writeFile(snap("Ideo-4.6-MLX-5bit") + "/transformer/x.safetensors", bytes: 10)
        writeJSON(snap("Chat-8B-4bit") + "/config.json", ["architectures": ["LlamaForCausalLM"], "model_type": "llama",
                                                          "max_position_embeddings": 131072, "num_hidden_layers": 32])
        writeFile(snap("Chat-8B-4bit") + "/model.safetensors", bytes: 10)
        writeJSON(snap("whisper-small") + "/config.json", ["alignment_heads": [[1, 2]]])
        writeFile(snap("whisper-small") + "/model.bin", bytes: 10)
        writeJSON(snap("Big-DFlash") + "/config.json", ["model_type": "qwen3", "draft_vocab_size": 10])
        writeFile(snap("Big-DFlash") + "/model.safetensors", bytes: 10)
        let models = Registry.scan(ScanRoots(huggingFaceCache: hf))
        func m(_ n: String) -> ModelRecord? { models.first { $0.name == "o/\(n)" } }
        expectEqual(m("Ideo-4.6-fp8")?.kind, .image)
        expectEqual(m("Ideo-4.6-fp8")?.architecture, "IdeoPipeline")
        expectEqual(m("Ideo-4.6-fp8")?.engines, ["comfyui"])
        expectEqual(m("Chat-8B-4bit")?.kind, .text)
        expectEqual(m("Chat-8B-4bit")?.contextLength, 131072)
        expectEqual(m("Chat-8B-4bit")?.parameters, "8B")
        expectEqual(m("whisper-small")?.kind, .speech)
        expectEqual(m("whisper-small")?.engines, [])
        expectEqual(m("Big-DFlash")?.kind, .draft)
        // Two quantizations of one model share a group.
        expectEqual(m("Ideo-4.6-fp8")?.group, m("Ideo-4.6-MLX-5bit")?.group)
        expectEqual(m("Ideo-4.6-fp8")?.group, "ideo-4.6")
    }),
    ("inspect: GGUF files, companions and names", {
        let dir = tempDir()
        writeGGUF(dir + "/Qwen4-35B-A3B-Q4_K_M.gguf", arch: "qwen4moe")
        writeGGUF(dir + "/mmproj-Thing-F16.gguf", arch: "clip")
        writeGGUF(dir + "/Embed-Q8_0.gguf", arch: "nomic-bert")
        writeFile(dir + "/engram/Qwen4-engram-IQ4_NL.gguf_file", bytes: 100)
        let models = Registry.scan(ScanRoots(localDirectories: [dir]))
        func m(_ prefix: String) -> ModelRecord? { models.first { $0.name.hasPrefix(prefix) } }
        expectEqual(m("Qwen4")?.kind, .text)
        expectEqual(m("Qwen4")?.parameters, "35B-A3B")
        expectEqual(m("Qwen4")?.contextLength, 32768)
        expectEqual(m("mmproj")?.kind, .component)
        expectEqual(m("Embed")?.kind, .embedding)
        expectEqual(m("Qwen4-engram")?.kind, .component)
        expectEqual(m("Qwen4-engram")?.engines, [])
        // Language-model engines refuse anything that is not a text model, with a reason.
        if case .incompatible(let why) = LlamaCppAdapter().compatibility(with: m("Embed")!) {
            expect(why.contains("embedding"), why)
        } else { expect(false, "embedding should be refused") }
        expectEqual(ModelInspector.baseName("Qwen4-35B-A3B-Fable-Q4_K_M-merged"), "qwen4-35b-a3b-fable")
        expectEqual(ModelInspector.baseName("o/Model-7B-Instruct-GGUF"), "model-7b-instruct")
    }),
    ("inspect: a model of unknown kind is offered to no engine (UIB-05)", {
        // microsoft/TRELLIS-image-large as it sits in the Hugging Face cache: weights and a
        // pipeline file, no config.json, so nothing says what it is.
        let hf = tempDir()
        let snap = hf + "/models--microsoft--TRELLIS-image-large/snapshots/s1"
        writeJSON(snap + "/pipeline.json", ["name": "TrellisImageTo3DPipeline"])
        writeFile(snap + "/ckpts/ss_dec_conv3d_16l8_fp16.safetensors", bytes: 400)
        writeFile(snap + "/ckpts/slat_flow_img_dit_L_64l8p2_fp16.safetensors", bytes: 900)
        // A folder whose config names no model type.
        writeJSON(hf + "/models--o--Mystery/snapshots/s1/config.json", ["hidden_size": 8])
        writeFile(hf + "/models--o--Mystery/snapshots/s1/model.safetensors", bytes: 100)
        let models = Registry.scan(ScanRoots(huggingFaceCache: hf))
        for name in ["microsoft/TRELLIS-image-large", "o/Mystery"] {
            let m = models.first { $0.name == name }
            expectEqual(m?.kind, .unknown)
            for adapter in [SplashAdapter(), MLXAdapter(), LlamaCppAdapter()] as [any EngineAdapter] {
                guard let m else { continue }
                if case .incompatible(let why) = adapter.compatibility(with: m) {
                    expect(why.contains("could not tell what kind of model"), "\(adapter.id): \(why)")
                } else { expect(false, "\(adapter.id) offered for \(name)") }
            }
        }
    }),
    ("inspect: a user override can correct the kind", {
        let hf = tempDir()
        let snap = hf + "/models--o--Mystery/snapshots/r1"
        writeFile(snap + "/model.safetensors", bytes: 10)
        let models = Registry.scan(ScanRoots(huggingFaceCache: hf), overrides: [snap: ModelOverride(kind: .image)])
        expectEqual(models.first?.kind, .image)
        expectEqual(models.first?.engines, ["comfyui"])
    }),
    ("trash: Hugging Face models go as a whole repo folder; checks run first", {
        let hf = tempDir()
        let repo = hf + "/models--o--Pic"
        writeFile(repo + "/blobs/abc", bytes: 500)
        writeFile(repo + "/snapshots/r1/model.safetensors", bytes: 10)
        let roots = ScanRoots(huggingFaceCache: hf)
        let model = Registry.scan(roots)[0]
        expectEqual(Library.trashTarget(for: model), repo)
        let (trashDir, mover) = fakeTrash()

        expectThrowsLibrary(.confirmationMismatch) {
            try Library.moveToTrash(model, confirmName: "o/pic", roots: roots, running: [], mover: mover)
        }
        expectThrowsLibrary(.inUse(engine: "Splash")) {
            try Library.moveToTrash(model, confirmName: "o/Pic", roots: roots, running: [(model.path, "Splash")], mover: mover)
        }
        expect(FileManager.default.fileExists(atPath: repo), "untouched after refusals")
        let r = try Library.moveToTrash(model, confirmName: "o/Pic", roots: roots, running: [], mover: mover)
        expect(!FileManager.default.fileExists(atPath: repo), "repo folder gone")
        expect(FileManager.default.fileExists(atPath: trashDir + "/models--o--Pic/blobs/abc"), "blobs went too")
        expectEqual(r.freedBytes, 510)
    }),
    ("trash: never touches anything outside the scanned folders", {
        let inside = tempDir(), outside = tempDir()
        writeGGUF(outside + "/Secret-Q4_K_M.gguf")
        let roots = ScanRoots(localDirectories: [inside])
        // A model record that claims a path outside the roots (for example from a stale list).
        let stray = ModelRecord(id: "x", name: "Secret-Q4_K_M", path: outside + "/Secret-Q4_K_M.gguf", sizeBytes: 1,
                                format: .gguf, quant: "", source: "", sourceKind: .local, engines: [], notes: "")
        let (_, mover) = fakeTrash()
        expectThrowsLibrary(.outsideLibrary(stray.path)) {
            try Library.moveToTrash(stray, confirmName: stray.name, roots: roots, running: [], mover: mover)
        }
        expect(FileManager.default.fileExists(atPath: stray.path), "file outside roots kept")
        // A symlink inside the roots that points outside: only the link goes, never its target.
        try FileManager.default.createSymbolicLink(atPath: inside + "/Link-Q4_K_M.gguf", withDestinationPath: stray.path)
        let link = Registry.scan(roots).first { $0.name == "Link-Q4_K_M" }!
        _ = try Library.moveToTrash(link, confirmName: link.name, roots: roots, running: [], mover: mover)
        expect(FileManager.default.fileExists(atPath: stray.path), "link target kept")
        expect((try? FileManager.default.destinationOfSymbolicLink(atPath: inside + "/Link-Q4_K_M.gguf")) == nil, "link removed")
    }),
    ("library: summary adds up by kind and finds the volume", {
        let dir = tempDir()
        writeGGUF(dir + "/A-Q4_K_M.gguf")
        writeFile(dir + "/engram/B.gguf_file", bytes: 1000)
        let roots = ScanRoots(localDirectories: [dir])
        let models = Registry.scan(roots)
        let s = Library.summary(models: models, roots: roots)
        expectEqual(s.modelCount, 2)
        expectEqual(s.bytesByKind["component"], 1000)
        expectEqual(s.totalBytes, models.reduce(0) { $0 + $1.sizeBytes })
        expectEqual(s.volumes.count, 1)
        expect((s.volumes.first?.freeBytes ?? 0) > 0, "free space")
        expectEqual(s.volumes.first?.modelBytes, s.totalBytes)
    }),
    ("api: library summary and trash with confirmation", {
        let (trashDir, mover) = fakeTrash()
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                              trash: mover)
        defer { h.server.stop() }
        let lib = try await h.client.library()
        expectEqual(lib.modelCount, 3)
        let tiny = try await h.client.models().first { $0.name == "Tiny-Q4_K_M" }!
        do { _ = try await h.client.trash(modelID: tiny.id, confirmName: "tiny"); expect(false, "mismatch accepted") }
        catch { expect("\(error)".contains("Confirmation"), "\(error)") }
        // Running models are refused.
        let job = try await h.client.start(engineID: "fa", modelID: tiny.id)
        _ = try await h.client.job(job.id, wait: true)
        do { _ = try await h.client.trash(modelID: tiny.id, confirmName: tiny.name); expect(false, "running model trashed") }
        catch { expect("\(error)".contains("running"), "\(error)") }
        _ = try await h.client.job(try await h.client.stop(engineID: "fa").id, wait: true)
        let r = try await h.client.trash(modelID: tiny.id, confirmName: tiny.name)
        expect(FileManager.default.fileExists(atPath: trashDir + "/Tiny-Q4_K_M.gguf"), "in fake trash")
        expectEqual(r.freedBytes, 1000)
        let after = try await h.client.models()
        expect(after.first { $0.name == "Tiny-Q4_K_M" } == nil, "list refreshed")
    }),
] }

func expectThrowsLibrary(_ expected: LibraryError, file: StaticString = #fileID, line: UInt = #line, _ body: () throws -> Any) {
    do { _ = try body(); Results.shared.fail("\(file):\(line) expected \(expected), nothing thrown") }
    catch let e as LibraryError { if e != expected { Results.shared.fail("\(file):\(line) expected \(expected), got \(e)") } }
    catch { Results.shared.fail("\(file):\(line) expected \(expected), got \(error)") }
}
