import Foundation
import GhostCore

/// Writes a small but complete GGUF file: metadata, tensor infos and aligned tensor data.
func writeTensorGGUF(_ path: String, arch: String = "qwen4exp", strings: [(String, String)] = [], counts: [(String, UInt32)] = [],
                     vocab: Int = 0, tensors: [(String, Data)], alignment: Int = 32) {
    var kv = GGUFWriter(kvCount: 0); kv.data = Data()
    var n = 0
    kv.kvString("general.architecture", arch); n += 1
    for (k, v) in strings { kv.kvString(k, v); n += 1 }
    for (k, v) in counts { kv.kvU32(k, v); n += 1 }
    if vocab > 0 { kv.kvStringArray("tokenizer.ggml.tokens", (0..<vocab).map { "t\($0)" }); n += 1 }
    var w = GGUFWriter(kvCount: 0); w.data = Data()
    w.data.append(contentsOf: Array("GGUF".utf8)); w.u32(3); w.u64(UInt64(tensors.count)); w.u64(UInt64(n))
    w.data.append(kv.data)
    var offset: UInt64 = 0
    var offsets: [UInt64] = []
    for (_, bytes) in tensors {
        offsets.append(offset)
        offset += UInt64((bytes.count + alignment - 1) / alignment * alignment)
    }
    for ((name, bytes), off) in zip(tensors, offsets) {
        w.str(name); w.u32(1); w.u64(UInt64(bytes.count / 4)); w.u32(0); w.u64(off)
    }
    let pad = (alignment - w.data.count % alignment) % alignment
    w.data.append(Data(count: pad))
    for (_, bytes) in tensors {
        w.data.append(bytes)
        w.data.append(Data(count: (alignment - bytes.count % alignment) % alignment))
    }
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: w.data)
}

func randomBytes(_ n: Int, seed: UInt8) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }) }

/// Each tensor's exact bytes, read back through the layout.
func tensorBytes(_ path: String) throws -> [String: Data] {
    let l = try GGUFMerge.layout(of: path)
    let file = FileManager.default.contents(atPath: path)!
    var out: [String: Data] = [:]
    for t in l.tensors {
        let start = Int(l.dataStart + t.offset)
        let count = Int(t.dims[0]) * 4
        out[t.name] = file.subdata(in: start ..< start + count)
    }
    return out
}

func makeMergeChecks() -> [Check] { [
    ("merge: model + engram table become one file with every tensor intact", {
        let dir = tempDir()
        let a = randomBytes(100, seed: 1), b = randomBytes(64, seed: 2), c = randomBytes(37 * 4, seed: 3)
        writeTensorGGUF(dir + "/M.gguf", strings: [("general.name", "M")], vocab: 300, tensors: [("blk.0.w", a), ("blk.1.w", b)])
        writeTensorGGUF(dir + "/engram/E.gguf_file", arch: "engram", strings: [("general.name", "E")], tensors: [("per_layer_token_embd", c)])
        let out = dir + "/merged/M-merged.gguf"
        let r = try GGUFMerge.merge(main: dir + "/M.gguf", parts: [dir + "/engram/E.gguf_file"], output: out)
        expectEqual(r.tensorCount, 3)
        expectEqual(Int64(Files.size(atPath: out)), r.bytes)
        let tensors = try tensorBytes(out)
        expectEqual(tensors["blk.0.w"], a); expectEqual(tensors["blk.1.w"], b); expectEqual(tensors["per_layer_token_embd"], c)
        // The model's metadata is kept, the part's is not.
        let kv = GGUFHeader.read(path: out)
        expectEqual(kv?["general.architecture"]?.stringValue, "qwen4exp")
        expectEqual(kv?["general.name"]?.stringValue, "M")
        expectEqual(kv?["tokenizer.ggml.tokens"], .array(count: 300))
        expect(!FileManager.default.fileExists(atPath: out + ".partial"), "no temp file left")
    }),
    ("merge: numbered shards join and lose their split bookkeeping", {
        let dir = tempDir()
        let t1 = randomBytes(40, seed: 4), t2 = randomBytes(80, seed: 5), t3 = randomBytes(12, seed: 6)
        writeTensorGGUF(dir + "/Big-00001-of-00002.gguf", counts: [("split.count", 2), ("split.no", 0)], vocab: 10,
                        tensors: [("a", t1), ("b", t2)])
        writeTensorGGUF(dir + "/Big-00002-of-00002.gguf", counts: [("split.count", 2), ("split.no", 1)], tensors: [("c", t3)])
        let models = Registry.scan(ScanRoots(localDirectories: [dir]))
        expectEqual(models.count, 1)                          // two files, one model
        expectEqual(models.first?.name, "Big")
        expectEqual(models.first?.parts, [dir + "/Big-00002-of-00002.gguf"])
        expectEqual(models.first?.sizeBytes, Files.size(atPath: dir + "/Big-00001-of-00002.gguf") + Files.size(atPath: dir + "/Big-00002-of-00002.gguf"))
        expect(!SplashAdapter().compatibility(with: models[0]).isCompatible, "Splash needs one file")
        expect(SplashAdapter().runsAfterJoining(models[0]), "…which joining fixes")
        let out = dir + "/merged/Big.gguf"
        _ = try GGUFMerge.merge(main: models[0].path, parts: models[0].parts, output: out)
        let kv = GGUFHeader.read(path: out)
        expect(kv?["split.count"] == nil && kv?["split.no"] == nil, "split keys dropped")
        expectEqual(try tensorBytes(out), ["a": t1, "b": t2, "c": t3])
    }),
    ("merge: refuses clashes and leaves nothing behind on failure", {
        let dir = tempDir()
        writeTensorGGUF(dir + "/A.gguf", tensors: [("x", randomBytes(16, seed: 1))])
        writeTensorGGUF(dir + "/B.gguf", tensors: [("x", randomBytes(16, seed: 2))])
        do { _ = try GGUFMerge.merge(main: dir + "/A.gguf", parts: [dir + "/B.gguf"], output: dir + "/o.gguf"); expect(false, "merged clash") }
        catch let e as GGUFMerge.MergeError { expectEqual(e, .duplicateTensor("x")) }
        writeTensorGGUF(dir + "/C.gguf", tensors: [("y", randomBytes(4096, seed: 3))])
        do {
            _ = try GGUFMerge.merge(main: dir + "/A.gguf", parts: [dir + "/C.gguf"], output: dir + "/o.gguf", isCancelled: { true })
            expect(false, "cancel ignored")
        } catch {}
        expect(!FileManager.default.fileExists(atPath: dir + "/o.gguf"), "no output")
        expect(!FileManager.default.fileExists(atPath: dir + "/o.gguf.partial"), "no partial")
        writeFile(dir + "/junk.gguf", bytes: 50)
        do { _ = try GGUFMerge.plan(main: dir + "/junk.gguf", parts: [dir + "/A.gguf"], output: dir + "/o.gguf"); expect(false, "junk") }
        catch let e as GGUFMerge.MergeError { expectEqual(e, .notGGUF(dir + "/junk.gguf")) }
    }),
    ("companions: engram, vision projector and drafts are matched to their model", {
        let dir = tempDir()
        writeTensorGGUF(dir + "/Qwen4-35B-A3B-Fable-Q4_K_M.gguf", vocab: 500, tensors: [("w", randomBytes(64, seed: 1))])
        // Make the target clearly bigger than its drafts.
        let fh = FileHandle(forWritingAtPath: dir + "/Qwen4-35B-A3B-Fable-Q4_K_M.gguf")!
        fh.seekToEndOfFile(); fh.write(Data(count: 200_000)); try fh.close()
        writeTensorGGUF(dir + "/engram/Qwen4-35B-A3B-engram-IQ4_NL.gguf_file", tensors: [("per_layer_token_embd", randomBytes(16, seed: 2))])
        writeTensorGGUF(dir + "/mmproj-Qwen4-35B-A3B-F16.gguf", arch: "clip", tensors: [("v", randomBytes(16, seed: 3))])
        writeTensorGGUF(dir + "/mmproj-Other-Model-F16.gguf", arch: "clip", tensors: [("v", randomBytes(16, seed: 4))])
        writeTensorGGUF(dir + "/Qwen4-0.6B-Q8_0.gguf", vocab: 500, tensors: [("w", randomBytes(16, seed: 5))])
        writeTensorGGUF(dir + "/Qwen4-1B-WrongVocab-Q8_0.gguf", vocab: 499, tensors: [("w", randomBytes(16, seed: 6))])
        writeTensorGGUF(dir + "/Llama-1B-Q8_0.gguf", arch: "llama", vocab: 500, tensors: [("w", randomBytes(16, seed: 7))])
        let hf = tempDir()
        let dflash = hf + "/models--x--Qwen4-35B-A3B-DFlash2/snapshots/r"
        writeJSON(dflash + "/config.json", ["model_type": "qwen3", "draft_vocab_size": 500, "vocab_size": 500])
        writeFile(dflash + "/model.safetensors", bytes: 100)
        let other = hf + "/models--x--Qwen4-8B-DFlash2/snapshots/r"
        writeJSON(other + "/config.json", ["model_type": "qwen3", "draft_vocab_size": 500, "vocab_size": 500])
        writeFile(other + "/model.safetensors", bytes: 100)

        let models = Registry.scan(ScanRoots(localDirectories: [dir], huggingFaceCache: hf))
        func m(_ n: String) -> ModelRecord? { models.first { $0.name == n } }
        let fable = m("Qwen4-35B-A3B-Fable-Q4_K_M")!
        expectEqual(fable.companions.engram, dir + "/engram/Qwen4-35B-A3B-engram-IQ4_NL.gguf_file")
        expectEqual(fable.companions.visionProjector, dir + "/mmproj-Qwen4-35B-A3B-F16.gguf")
        let drafts = fable.companions.draftIDs.compactMap { id in models.first { $0.id == id }?.name }
        expectEqual(Set(drafts), ["Qwen4-0.6B-Q8_0", "x/Qwen4-35B-A3B-DFlash2"])   // not: wrong vocab, other family, other size
        // Each engine takes the drafts it can use.
        expect(LlamaCppAdapter().acceptsDraft(m("Qwen4-0.6B-Q8_0")!), "gguf draft for llama.cpp")
        expect(!LlamaCppAdapter().acceptsDraft(m("x/Qwen4-35B-A3B-DFlash2")!), "no DFlash for llama.cpp")
        expect(SplashAdapter().acceptsDraft(m("x/Qwen4-35B-A3B-DFlash2")!), "DFlash for Splash")
        var opts = LaunchOptions(); opts.draftModelPath = m("Qwen4-0.6B-Q8_0")!.path
        let args = try LlamaCppAdapter().launchSpec(for: fable, port: 1, options: opts).arguments
        expect(args.contains("--mmproj") && args.contains("-md") && args.contains("--ple"), "\(args)")
        let noVision = try LlamaCppAdapter().launchSpec(for: fable, port: 1, options: LaunchOptions(vision: false)).arguments
        expect(!noVision.contains("--mmproj"), "vision off")
        expect(SplashAdapter().runsAfterJoining(fable), "Splash after joining the engram")
    }),
    ("api: join makes a one-file copy that Splash can run", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort()), SplashAdapter()])
        defer { h.server.stop() }
        writeTensorGGUF(h.modelsDir + "/Q-Q4_K_M.gguf", vocab: 20, tensors: [("w", randomBytes(64, seed: 1))])
        writeTensorGGUF(h.modelsDir + "/engram/Q-engram.gguf_file", tensors: [("per_layer_token_embd", randomBytes(32, seed: 2))])
        let q = try await h.client.models(refresh: true).first { $0.name == "Q-Q4_K_M" }!
        expectEqual(q.enginesAfterJoining, ["splash"])
        expect(!q.engines.contains("splash"), "not before joining")
        let job = try await h.client.join(modelID: q.id)
        let done = try await h.client.job(job.id, wait: true)
        expectEqual(done.status, .done)
        expectEqual(done.progress, 1)
        let after = try await h.client.models()
        let copy = after.first { $0.name == "Q-Q4_K_M-merged" }
        // Whether or not Splash is installed where this runs (GitHub's Macs don't have it).
        let runs = (copy?.engines ?? []) + (copy?.enginesNotInstalled ?? [])
        expect(runs.contains("splash"), "\(runs)")
        // The copy goes to Ghost State's own folder, not next to the original.
        expect(copy?.path.hasPrefix(h.modelsDir) == false, copy?.path ?? "nil")
        expectEqual(copy.map { ($0.path as NSString).lastPathComponent }, "Q-Q4_K_M-merged.gguf")
        expectEqual(copy?.companions.engram, nil)
        expectEqual(after.first { $0.id == q.id }?.joinedCopyPath, copy?.path)
        // A second join is refused rather than overwriting.
        do { _ = try await h.client.join(modelID: q.id); expect(false, "joined twice") }
        catch { expect("\(error.localizedDescription)".contains("already exists"), error.localizedDescription) }
    }),
] }
