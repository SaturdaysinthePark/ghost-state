import CryptoKit
import Foundation
import GhostCore

/// A stand-in for huggingface.co: search, file listing, and downloads with Range support.
/// Repositories under "gated/" need the token "secret".
final class FakeHub: @unchecked Sendable {
    let files: [String: Data]          // "owner/repo/path" → content
    let server: HTTPServer
    let port: Int
    let requests = LockedBox<[String]>([])
    var base: URL { URL(string: "http://127.0.0.1:\(port)")! }

    init(files: [String: Data], corrupt: Set<String> = [], slow: Set<String> = [], readme: String? = nil) throws {
        self.files = files
        let requests = self.requests
        server = HTTPServer(port: 0) { req in
            requests.update { $0.append("\(req.method) \(req.path) auth=\(req.headers["authorization"] != nil)") }
            let p = req.path
            if p.hasSuffix("/raw/main/README.md") {
                return readme.map { HTTPResponse(status: 200, headers: ["Content-Type": "text/plain"], body: .data(Data($0.utf8))) } ?? .error(404, "none")
            }
            if p == "/api/models" {
                return .json([["id": "o/Tiny-GGUF", "downloads": 10, "likes": 2, "pipeline_tag": "text-generation"],
                              ["id": "gated/Locked-GGUF", "downloads": 5, "gated": "manual"]] as JSONValue)
            }
            if p.hasPrefix("/api/models/"), p.hasSuffix("/tree/main") {
                let repo = String(p.dropFirst("/api/models/".count).dropLast("/tree/main".count))
                let entries: [JSONValue] = files.filter { $0.key.hasPrefix(repo + "/") }.sorted { $0.key < $1.key }.map { key, data in
                    let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    return ["type": "file", "path": .string(String(key.dropFirst(repo.count + 1))), "size": .number(Double(data.count)),
                            "lfs": ["oid": .string(sha), "size": .number(Double(data.count))]]
                }
                return .json(JSONValue.array(entries))
            }
            if let r = p.range(of: "/resolve/main/") {
                let repo = String(p[p.index(after: p.startIndex)..<r.lowerBound])
                let key = repo + "/" + p[r.upperBound...]
                if repo.hasPrefix("gated/"), req.headers["authorization"] != "Bearer secret" { return .error(401, "gated") }
                guard var data = files[key] else { return .error(404, "no file") }
                if slow.contains(key) { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                if corrupt.contains(key) { data[0] ^= 0xFF }
                if let range = req.headers["range"], range.hasPrefix("bytes="), let start = Int(range.dropFirst(6).dropLast()) {
                    return HTTPResponse(status: 206, headers: ["Content-Type": "application/octet-stream"], body: .data(data.subdata(in: start..<data.count)))
                }
                return HTTPResponse(status: 200, headers: ["Content-Type": "application/octet-stream"], body: .data(data))
            }
            return .error(404, "not found")
        }
        port = Int(try server.start())
    }
}

func makeHubChecks() -> [Check] { [
    ("names: lists show a readable title and the quantization as a chip (UX O7, C3)", {
        func rec(_ name: String, quant: String = "", format: ModelFormat = .gguf, id: String = "x") -> ModelRecord {
            ModelRecord(id: id, name: name, path: "/m/\(name)", sizeBytes: 1, format: format, quant: quant, source: "",
                        sourceKind: .local, engines: [], notes: "")
        }
        let cases: [(ModelRecord, String, String)] = [
            (rec("Qwen4-35B-A3B-Fable-5-Coding-Distilled-GGUF-Q4_K_M-merged", quant: "Q4_K_M"), "Qwen4-35B-A3B-Fable-5-Coding-Distilled", "Q4_K_M · merged"),
            (rec("Qwen4-35B-A3B-Fable-5-Coding-Distilled-GGUF-Q4_K_M", quant: "Q4_K_M"), "Qwen4-35B-A3B-Fable-5-Coding-Distilled", "Q4_K_M"),
            (rec("Qwen3.6-35B-A3B-UD-Q4_K_XL", quant: "Q4_K_XL"), "Qwen3.6-35B-A3B", "Q4_K_XL"),
            (rec("mlx-community/Qwen3-0.6B-4bit", quant: "4-bit", format: .safetensors), "Qwen3-0.6B", "4-bit"),
            (rec("meta-models/Muse-Glimmer-1.5-30B-ExecuTorch", format: .other), "Muse-Glimmer-1.5-30B", "ExecuTorch"),
            (rec("Muse-Glimmer-1.5-30B-INT4-Q4_K"), "Muse-Glimmer-1.5-30B", "Q4_K"),
            (rec("pack-of-pups-PTQ1_S"), "pack-of-pups", "PTQ1_S"),
            (rec("Pack-of-Pups-Q2_K", quant: "Q2_K"), "Pack-of-Pups", "Q2_K"),
            (rec("Qwen3-0.6B-Q8_0", quant: "Q8_0"), "Qwen3-0.6B", "Q8_0"),
            (rec("Systran/faster-whisper-small", format: .other), "faster-whisper-small", ""),
            (rec("FLiTo · flito_1step", format: .other), "FLiTo · flito_1step", ""),
            (rec("Apple on-device", format: .other, id: AppleOnDevice.modelID), "Apple on-device", "Built into macOS"),
        ]
        for (m, title, chip) in cases {
            expect(ModelNames.title(m) == title, "\(m.name): title \(ModelNames.title(m))")
            expect(ModelNames.chip(m) == chip, "\(m.name): chip \(ModelNames.chip(m))")
        }
        expect(ModelNames.title(name: "Q4-Chat") == "Q4-Chat", "a name that is only a quant-like word is kept")
    }),
    ("connect: tools on this Mac are found by program, app or editor extension (UX K1)", {
        let home = "/Users/x"
        let found = ConnectGuide.Tool.detected(home: home,
            program: { ["opencode", "codex"].contains($0) },
            exists: { $0 == "/Applications/Xcode.app" || $0 == home + "/.claude/local/claude" },
            list: { $0 == home + "/.vscode/extensions" ? ["continue.continue-1.2.3-darwin-arm64", "ms-python.python-2026.1"] : [] })
        expect(found == [.claudeCode, .openCode, .codex, .xcode, .continueDev], "\(found)")
        let none = ConnectGuide.Tool.detected(home: home, program: { _ in false }, exists: { _ in false }, list: { _ in [] })
        expect(none.isEmpty, "scripts are never 'found': \(none)")
    }),
    ("glossary: every term has a title and a short explanation (UX W2)", {
        for t in Glossary.Term.allCases {
            let sentences = t.explanation.split(whereSeparator: { ".!?".contains($0) }).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            expect(!t.title.isEmpty && (1...3).contains(sentences.count) && t.explanation.count < 260, "\(t): \(sentences.count) sentences, \(t.explanation.count) chars")
        }
    }),
    ("names: quantizations get plain tiers (UX D3)", {
        let cases = ["IQ1_S": "Smallest", "UD-Q2_K_XL": "Smallest", "IQ3_XXS": "Small", "Q4_K_M": "Balanced", "4-bit": "Balanced",
                     "Q5_K_M": "High quality", "Q6_K": "High quality", "Q8_0": "Best quality", "BF16": "Best quality", "": "",
                     "MXFP4": "Balanced", "PTQ1_S": "Smallest"]
        for (q, want) in cases { expect(QuantTier.label(q) == want, "\(q): \(QuantTier.label(q))") }
    }),
    ("names: parts are told apart from models, and a model says what it brings in (UX M1)", {
        var m = ModelRecord(id: "a", name: "SuperMuse-Glimmer-1.5-Q4_K_M", path: "/m/a.gguf", sizeBytes: 1, format: .gguf, quant: "Q4_K_M",
                            source: "", sourceKind: .lmstudio, engines: [], notes: "", kind: .text)
        m.companions = ModelCompanions(engram: nil, visionProjector: "/m/mmproj.gguf", draftIDs: ["d"])
        func label(_ path: String, _ kind: ModelSourceKind = .local, source: String = "") -> String {
            ModelRecord(id: "p", name: "p", path: path, sizeBytes: 1, format: .gguf, quant: "", source: source, sourceKind: kind, engines: [], notes: "", kind: .text).publisherLabel(downloads: "/g/models")
        }
        expectEqual([label("/g/models/LoyalAI/Loyal-6GB/a.gguf"), label("/g/models/a.gguf"), label("/me/a.gguf"), label("/me/a.gguf", source: "https://huggingface.co/Qwen/Q"), label("/g/models/x/y.gguf", .lmstudio)],
                    ["LoyalAI", "Your folder", "Your folder", "Qwen", "LM Studio"])
        expect(!m.isPart && m.usesSummary == "vision · draft" && m.sourceLabel == "LM Studio", "\(m.usesSummary) \(m.sourceLabel)")
        for k in [ModelKind.component, .draft] {
            let p = ModelRecord(id: "p", name: "mmproj-x", path: "/m/p.gguf", sizeBytes: 1, format: .gguf, quant: "", source: "",
                                sourceKind: .local, engines: [], notes: "", kind: k)
            expect(p.isPart, "\(k) is a part")
        }
    }),
    ("hub: a dropped connection is tried again; other errors are not", {
        let tries = LockedBox(0)
        try await Hub.retryingDrops(tries: 3, isCancelled: { false }) {
            tries.update { $0 += 1 }
            if tries.get() < 2 { throw URLError(.networkConnectionLost) }
        }
        expectEqual(tries.get(), 2)
        let other = LockedBox(0)
        do {
            try await Hub.retryingDrops(tries: 3, isCancelled: { false }) { other.update { $0 += 1 }; throw URLError(.badURL) }
        } catch {}
        expectEqual(other.get(), 1)
    }),
    ("hub: README summaries leave out code blocks and empty links", {
        let md = "This model was converted to MLX format from [small](), a speech recognition model by OpenAI.\n\n```\ngit clone https://github.com/ml-explore/mlx-examples.git\npip install -r requirements.txt\n```\n"
        let s = Hub.summary(of: md)
        expect(s.hasPrefix("This model was converted to MLX format from small,"), s)
        expect(!s.contains("git clone") && !s.contains("[small]"), s)
    }),
    ("hub: signing in checks the token first, keeps it private, and says what a gated model needs", {
        let server = HTTPServer(port: 0) { r in
            let good = r.headers["authorization"] == "Bearer hf_good_token_1234"
            if r.path == "/api/whoami-v2" { return good ? .json(["name": "pat"] as JSONValue) : .error(401, "no") }
            if r.path == "/api/models/o/open/auth-check" { return good ? .json([:] as JSONValue) : .error(401, "no") }
            return .error(good ? 403 : 401, "no")
        }
        let base = URL(string: "http://127.0.0.1:\(Int(try server.start()))")!; defer { server.stop() }
        let home = tempDir(), file = HubAccount.file(environment: [:], home: home)
        expectEqual(await HubAccount.status(environment: [:], home: home, base: base), .signedOut)
        for (bad, why) in [("password", HubAccount.SignInError.notAToken), ("hf_wrong_token_999", .refused)] {
            do { _ = try await HubAccount.signIn(token: bad, environment: [:], home: home, base: base); expect(false, bad) } catch { expectEqual(error as? HubAccount.SignInError, why) }
        }
        expect(!Files.isFile(atPath: file.path), "a refused token is not kept")
        expectEqual(try await HubAccount.signIn(token: " hf_good_token_1234\n", environment: [:], home: home, base: base), "pat")
        expectEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        let token = Hub.storedToken(environment: [:], home: home)
        expectEqual(token, "hf_good_token_1234")
        expectEqual(await HubAccount.status(environment: [:], home: home, base: base), .signedIn(name: "pat", fixed: false))
        expectEqual(await HubAccount.access(repo: "o/open", token: token, base: base), .granted)
        expectEqual(await HubAccount.access(repo: "o/shut", token: token, base: base), .licenceNeeded)
        expectEqual(await HubAccount.access(repo: "o/shut", token: nil, base: base), .signInNeeded)
        try HubAccount.signOut(environment: [:], home: home)
        expectEqual(await HubAccount.status(environment: [:], home: home, base: base), .signedOut)
    }),
    ("hub: likes are models only, newest first, over every page; renamed ones keep their date and gone ones are counted", {
        let asked = LockedBox(0), port = LockedBox(0)
        let server = HTTPServer(port: 0) { r in
            func like(_ n: String, _ t: String, _ day: Int) -> JSONValue { ["createdAt": .string("2026-12-\(day)T10:00:00.000Z"), "repo": ["name": .string(n), "type": .string(t)]] }
            switch r.path {
            case "/api/users/pat/likes" where r.query["cursor"] == nil:
                var a = HTTPResponse.json([like("a/New-8B", "model", 20), like("a/data", "dataset", 19), like("a/Old-Name", "model", 18)] as JSONValue)
                a.headers["Link"] = "<http://127.0.0.1:\(port.get())/api/users/pat/likes?limit=1000&cursor=2>; rel=\"next\""
                return a
            case "/api/users/pat/likes": return .json([like("b/Gone", "model", 12), like("b/Flaky", "model", 11)] as JSONValue)
            case "/api/models/a/New-8B": asked.update { $0 += 1 }; return .json(["id": "a/New-8B", "library_name": "transformers", "tags": ["transformers", "safetensors"]] as JSONValue)
            case "/api/models/a/Old-Name": return .json(["id": "a/New-Name", "tags": ["gguf"]] as JSONValue)
            case "/api/models/b/Flaky": return .error(500, "later")
            default: return .error(404, "no")
            }
        }
        let p = Int(try server.start()); port.update { $0 = p }; defer { server.stop() }
        let reader = HubLikesReader(base: URL(string: "http://127.0.0.1:\(p)")!)
        let all = try await reader.read(user: "pat")
        expectEqual(all.likes.map(\.repo), ["a/New-8B", "a/New-Name", "b/Gone", "b/Flaky"])
        expectEqual(all.models.map(\.id), ["a/New-8B", "a/New-Name", "b/Flaky"])
        expectEqual(all.gone, ["b/Gone"])
        expect(all.models[0].isOriginal && !all.models[1].isOriginal, "the original is told from a copy")
        let some = try await reader.read(user: "pat", query: "new 8b", limit: 1)
        expectEqual(some.matching, 1); expectEqual(some.models.map(\.id), ["a/New-8B"])
        expectEqual(asked.get(), 1)   // remembered
        expectEqual(try await reader.read(user: "pat", limit: 0).models.count, 0)
        do { _ = try await reader.read(user: "nobody"); expect(false, "no such user") } catch { expectEqual(error as? HubError, .http(404, "/api/users/nobody/likes")) }
        for (typed, user) in [("pat", "pat"), (" @pat ", "pat"), ("https://huggingface.co/pat/", "pat"), ("pat/model", nil), ("", nil), ("a b", nil), ("..", nil)] as [(String, String?)] {
            expectEqual(HubLikes.user(fromInput: typed), user)
        }
    }),
    ("hub: a model says the same in the app as in the helper that read it", {
        var m = HubModel(id: "u/trellis-thing", pipelineTag: "image-to-3d", tags: ["mlx"], gated: true)
        m.libraryName = "trellis"; m.lastModified = Date(timeIntervalSince1970: 1_790_000_000); m.createdAt = m.lastModified
        expectEqual(try GhostJSON.decoder().decode(HubModel.self, from: GhostJSON.encoder().encode(m)), m)
        m.pipelineTag = "text-generation"
        for (library, runs) in [("trellis", false), ("omlx", true), ("mlx", true)] { m.libraryName = library; expectEqual(m.runnable == .mlx, runs) }
    }),
    ("hub: copies of an original are the ones that run here, uncensored repacks last", {
        let server = HTTPServer(port: 0) { r in
            guard r.path == "/api/models" else { return .error(404, "no") }
            func m(_ id: String, _ lib: String, _ tag: String, _ n: Int) -> JSONValue { ["id": .string(id), "library_name": .string(lib), "tags": [.string(tag), "safetensors"], "downloads": .number(Double(n)), "pipeline_tag": "image-text-to-text"] }
            let library = r.query["filter"]   // the last of the two
            if library == "gguf" { return .json([m("z/Q-8B-Uncensored-GGUF", "gguf", "gguf", 900), m("u/Q-8B-GGUF", "gguf", "gguf", 500), m("q/Q-8B-GGUF", "gguf", "gguf", 5)] as JSONValue) }
            if library == "mlx" { return .json([m("lmstudio-community/Q-8B-MLX-4bit", "transformers", "mlx", 700), m("t/Q-8B-odd", "trellis", "mlx", 800)] as JSONValue) }
            return .json([] as JSONValue)
        }
        let base = URL(string: "http://127.0.0.1:\(Int(try server.start()))")!; defer { server.stop() }
        expectEqual(try await Hub.copies(of: "q/Q-8B", base: base).map(\.id), ["q/Q-8B-GGUF", "lmstudio-community/Q-8B-MLX-4bit", "u/Q-8B-GGUF", "z/Q-8B-Uncensored-GGUF"])
    }),
    ("hub: an original Transformers release says so, and its base name finds its GGUF and MLX versions", {
        var orig = HubModel(id: "meta-models/Muse-Glimmer-1.5-30B", pipelineTag: "image-text-to-text", tags: ["transformers", "safetensors"])
        orig.libraryName = "transformers"
        guard case .no(let why) = orig.runnable else { expect(false, "should not run"); return }
        expect(why.contains("original full-precision release") && !why.contains("ComfyUI"), "reason, with what Ghost State runs kept apart")
        expectEqual(orig.baseName, "Muse-Glimmer-1.5-30B")
        expectEqual(HubModel(id: "meta-models/Muse-Glimmer-1.5-30B-GGUF").baseName, "Muse-Glimmer-1.5-30B")
        expectEqual(HubModel(id: "x/Qwen3-8B-MLX-4bit").baseName, "Qwen3-8B")
        // A bundled DFlash drafter comes along with the model; it is not a quality choice.
        let files = [HubFile(path: "Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf", size: 15_690_000_000),
                     HubFile(path: "dflash-Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf", size: 1_880_000_000),
                     HubFile(path: "mmproj-Muse-Glimmer-1.5-30B-INT4.gguf", size: 1_660_000_000)]
        let v = Hub.variants(from: files)
        expectEqual(v.map(\.name), ["Muse-Glimmer-1.5-30B-INT4-Q4_K"])
        expectEqual(v.first?.files.count, 3)
    }),
    ("hub: search, files and download choices", {
        let hub = try FakeHub(files: [
            "o/Tiny-GGUF/Tiny-Q4_K_M.gguf": randomBytes(3000, seed: 1),
            "o/Tiny-GGUF/Tiny-Q8_0.gguf": randomBytes(5000, seed: 2),
            "o/Tiny-GGUF/big/Tiny-BF16-00001-of-00002.gguf": randomBytes(6000, seed: 3),
            "o/Tiny-GGUF/big/Tiny-BF16-00002-of-00002.gguf": randomBytes(6000, seed: 4),
            "o/Tiny-GGUF/mmproj-Tiny-F16.gguf": randomBytes(500, seed: 5),
            "o/Tiny-GGUF/mmproj-Tiny-F32.gguf": randomBytes(900, seed: 6),
            "o/Tiny-GGUF/README.md": Data("hi".utf8),
            "o/Tiny-GGUF/Tiny-Repair-LoRA-F16.gguf": randomBytes(100, seed: 9),
        ])
        defer { hub.server.stop() }
        let found = try await Hub.search("tiny", base: hub.base)
        expectEqual(found.map(\.id), ["o/Tiny-GGUF", "gated/Locked-GGUF"])
        expectEqual(found.map(\.gated), [false, true])
        let files = try await Hub.files(repo: "o/Tiny-GGUF", base: hub.base)
        expectEqual(files.count, 8)
        let variants = Hub.variants(from: files)
        expectEqual(variants.map(\.name), ["Tiny-Q4_K_M", "Tiny-Q8_0", "Tiny-BF16"])
        expectEqual(variants.map(\.quant), ["Q4_K_M", "Q8_0", "BF16"])
        expectEqual(variants[2].files.count, 3)                                   // two shards + projector
        expect(variants.allSatisfy { $0.files.last?.path == "mmproj-Tiny-F16.gguf" }, "smallest projector added")
        expectEqual(variants[0].totalBytes, 3500)
    }),
    ("hub: downloads verify checksums, resume, and refuse corrupt data", {
        let a = randomBytes(200_000, seed: 7), b = randomBytes(1000, seed: 8)
        let hub = try FakeHub(files: ["o/R/A.gguf": a, "o/R/B.gguf": b, "o/R/C.gguf": b], corrupt: ["o/R/C.gguf"])
        defer { hub.server.stop() }
        let dir = tempDir()
        let files = try await Hub.files(repo: "o/R", base: hub.base)
        // Half of A is already here from an interrupted download.
        FileManager.default.createFile(atPath: dir + "/A.gguf.partial", contents: a.prefix(100_000))
        let last = LockedBox<Int64>(0)
        let paths = try await Hub.download(repo: "o/R", files: files.filter { $0.path != "C.gguf" }, to: dir, base: hub.base, token: nil,
                                           progress: { done, _ in last.set(done) })
        expectEqual(paths.map { ($0 as NSString).lastPathComponent }, ["A.gguf", "B.gguf"])
        expectEqual(FileManager.default.contents(atPath: dir + "/A.gguf"), a)
        expect(!FileManager.default.fileExists(atPath: dir + "/A.gguf.partial"), "partial renamed")
        expectEqual(last.get(), 201_000)
        expect(hub.requests.get().contains { $0.contains("A.gguf") }, "A requested")
        // Already complete: nothing is fetched again.
        let before = hub.requests.get().count
        _ = try await Hub.download(repo: "o/R", files: files.filter { $0.path == "B.gguf" }, to: dir, base: hub.base, token: nil)
        expectEqual(hub.requests.get().count, before)
        // Corrupt data is caught by the checksum and discarded.
        do {
            _ = try await Hub.download(repo: "o/R", files: files.filter { $0.path == "C.gguf" }, to: dir, base: hub.base, token: nil)
            expect(false, "corrupt file accepted")
        } catch let e as HubError { expectEqual(e, .checksumMismatch("C.gguf")) }
        expect(!FileManager.default.fileExists(atPath: dir + "/C.gguf") && !FileManager.default.fileExists(atPath: dir + "/C.gguf.partial"), "nothing kept")
    }),
    ("hub: gated models need a token, which is sent only when asked for", {
        let data = randomBytes(100, seed: 9)
        let hub = try FakeHub(files: ["gated/Locked-GGUF/L.gguf": data, "o/Open/O.gguf": data])
        defer { hub.server.stop() }
        let gated = [HubFile(path: "L.gguf", size: 100, sha256: nil)]
        do { _ = try await Hub.download(repo: "gated/Locked-GGUF", files: gated, to: tempDir(), base: hub.base, token: nil); expect(false, "no token") }
        catch let e as HubError { expectEqual(e, .needsAccess("gated/Locked-GGUF")) }
        let dir = tempDir()
        _ = try await Hub.download(repo: "gated/Locked-GGUF", files: gated, to: dir, base: hub.base, token: "secret")
        expectEqual(FileManager.default.contents(atPath: dir + "/L.gguf"), data)
        // Public files never carry the token.
        _ = try await Hub.download(repo: "o/Open", files: [HubFile(path: "O.gguf", size: 100)], to: tempDir(), base: hub.base, token: "secret")
        expect(hub.requests.get().filter { $0.contains("O.gguf") }.allSatisfy { $0.hasSuffix("auth=false") }, "\(hub.requests.get())")
        expectEqual(Hub.storedToken(environment: ["HF_TOKEN": "x"], home: tempDir()), "x")
        expectEqual(Hub.storedToken(environment: [:], home: tempDir()), nil)
    }),
    ("api: hub choices with fit, and a download job that adds the model", {
        let hub = try FakeHub(files: ["o/Tiny-GGUF/Tiny-Q4_K_M.gguf": GGUFBytes.model()])
        defer { hub.server.stop() }
        let own = tempDir()
        let dir = URL(fileURLWithPath: tempDir())
        let service = try GhostService(stateDirectory: dir, adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                       roots: ScanRoots(ghostStateModels: own), healthInterval: 0.1, hubBase: hub.base)
        let server = HTTPServer(port: 0) { await service.handle($0) }
        let port = Int(try server.start())
        defer { server.stop() }
        let client = GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: await service.authToken())
        expectEqual(try await client.hubSearch("tiny").first?.id, "o/Tiny-GGUF")
        let choices = try await client.hubVariants(repo: "o/Tiny-GGUF")
        expectEqual(choices.first?.variant.name, "Tiny-Q4_K_M")
        // Discover's list: the same version and size as the card, read once and then remembered.
        let sizes = try await client.hubSizes(repos: ["o/Tiny-GGUF", "o/None-GGUF"])
        expect(sizes.count == 1 && sizes["o/Tiny-GGUF"]?.bytes == choices.first?.variant.totalBytes && sizes["o/Tiny-GGUF"]?.count == choices.count, "\(sizes)")
        let before = hub.requests.get().count
        _ = try await client.hubSizes(repos: ["o/Tiny-GGUF"])
        expectEqual(hub.requests.get().count, before)
        // Loyal's Puli files can't run here; helper files for guessing ahead aren't a model; the whole of an unknown format is added up.
        expect(GGUFHeader.puliName("a/Loyal-Puli-30B-PULI_T1.gguf") == .other && GGUFHeader.puliName("X-TQ1_G.gguf") == .loyal && GGUFHeader.puliName("X-PTQ1_0.gguf") == nil, "names")
        expect(Hub.isDraft("DeepSeek-V4.1-Flash-1214-DSpark.gguf"), "a draft model listed as a download")
        expectEqual(Hub.whole([HubFile(path: "layer-00.st", size: 5), HubFile(path: "head.st", size: 7), HubFile(path: "README.md", size: 9)], repo: "o/P").first?.totalBytes, 12)
        let few = HubSizesReader(base: hub.base, budget: 1)
        expectEqual(await few.variants(of: ["o/Tiny-GGUF", "o/Tiny2-GGUF", "o/Tiny3-GGUF"]).count, 1)
        // The verdict depends on this machine's free memory (CI machines have little), so check
        // the estimate is attached and sized from the download; verdicts have their own check.
        expectEqual(choices.first?.fit.weightsBytes, choices.first?.variant.totalBytes)
        expect(!(choices.first?.fit.message ?? "").isEmpty, "fit message")
        expectEqual(choices.first?.downloaded, false)
        let job = try await client.hubDownload(repo: "o/Tiny-GGUF", variant: "Tiny-Q4_K_M")
        let done = try await client.job(job.id, wait: true)
        expectEqual(done.status, .done)
        expectEqual(done.progress, 1)
        expect(FileManager.default.fileExists(atPath: own + "/o/Tiny-GGUF/Tiny-Q4_K_M.gguf"), "in ~/.ghoststate/models/OWNER/REPO")
        let listed = try await client.models()
        expect(listed.contains { $0.name == "Tiny-Q4_K_M" && $0.engines == ["fa"] }, "listed and runnable")
        expectEqual(try await client.hubVariants(repo: "o/Tiny-GGUF").first?.downloaded, true)
        do { _ = try await client.hubVariants(repo: "../etc"); expect(false, "bad repo accepted") } catch {}
    }),
    ("api: queued downloads carry on after the helper restarts, paused ones stay paused (LIFE-02)", {
        let hub = try FakeHub(files: ["o/A-GGUF/A-Q4_K_M.gguf": GGUFBytes.model(), "o/B-GGUF/B-Q4_K_M.gguf": GGUFBytes.model(),
                                      "o/C-GGUF/C-Q4_K_M.gguf": GGUFBytes.model()],
                              slow: ["o/A-GGUF/A-Q4_K_M.gguf"])
        defer { hub.server.stop() }
        let own = tempDir(), state = URL(fileURLWithPath: tempDir())
        func helper() async throws -> (GhostService, HTTPServer, GhostClient) {
            let service = try GhostService(stateDirectory: state, adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                           roots: ScanRoots(ghostStateModels: own), healthInterval: 0.1, hubBase: hub.base)
            let server = HTTPServer(port: 0) { await service.handle($0) }
            let port = Int(try server.start())
            return (service, server, GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: await service.authToken()))
        }
        // The first helper: A downloading (slowly), B queued, C queued and paused.
        let saved: Data?
        do {
            let (_, server, client) = try await helper()
            let a = try await client.hubDownload(repo: "o/A-GGUF", variant: "A-Q4_K_M")
            try await Task.sleep(nanoseconds: 200_000_000)
            let b = try await client.hubDownload(repo: "o/B-GGUF", variant: "B-Q4_K_M")
            let c = try await client.hubDownload(repo: "o/C-GGUF", variant: "C-Q4_K_M")
            try await client.pauseDownload(c.id)
            try await Task.sleep(nanoseconds: 100_000_000)
            // The helper process ends here, mid-download. A real exit runs no code, so keep what was on disk
            // then, and stop this test helper's jobs (which, being cancelled by hand, leave the queue).
            saved = FileManager.default.contents(atPath: state.appendingPathComponent("downloads.json").path)
            for j in [a, b, c] { try? await client.cancel(jobID: j.id) }
            try await Task.sleep(nanoseconds: 300_000_000)
            server.stop()
        }
        expect(saved != nil, "the queue was not saved")
        if let saved { try saved.write(to: state.appendingPathComponent("downloads.json")) }
        // A new helper on the same state folder picks the queue up again.
        let (service, server, client) = try await helper()
        defer { server.stop() }
        await service.restore()
        var labels: [String] = []
        for _ in 0..<50 {
            labels = try await client.state().jobs.filter { $0.kind == "download" }.map(\.label)
            if labels.count >= 3 { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        expectEqual(Set(labels), ["Download A-Q4_K_M", "Download B-Q4_K_M", "Download C-Q4_K_M"])
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: own + "/o/B-GGUF/B-Q4_K_M.gguf") { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        expect(FileManager.default.fileExists(atPath: own + "/o/A-GGUF/A-Q4_K_M.gguf"), "A did not finish after the restart")
        expect(FileManager.default.fileExists(atPath: own + "/o/B-GGUF/B-Q4_K_M.gguf"), "B did not finish after the restart")
        let cJob = try await client.state().jobs.first { $0.label == "Download C-Q4_K_M" && $0.status == .running }
        expect(cJob?.paused == true, "C should still be waiting, paused: \(String(describing: cJob))")
        expect(!FileManager.default.fileExists(atPath: own + "/o/C-GGUF/C-Q4_K_M.gguf"), "a paused download ran")
        if let cJob { try await client.cancel(jobID: cJob.id) }
    }),
    ("api: downloads queue one at a time, can be cancelled, and can start the model when done", {
        let hub = try FakeHub(files: ["o/A-GGUF/A-Q4_K_M.gguf": GGUFBytes.model(), "o/B-GGUF/B-Q4_K_M.gguf": GGUFBytes.model(),
                                      "o/C-GGUF/C-Q4_K_M.gguf": GGUFBytes.model()],
                              slow: ["o/A-GGUF/A-Q4_K_M.gguf"])
        defer { hub.server.stop() }
        let own = tempDir()
        let service = try GhostService(stateDirectory: URL(fileURLWithPath: tempDir()), adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                       roots: ScanRoots(ghostStateModels: own), healthInterval: 0.1, hubBase: hub.base)
        let server = HTTPServer(port: 0) { await service.handle($0) }
        let port = Int(try server.start())
        defer { server.stop() }
        let client = GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: await service.authToken())
        let a = try await client.hubDownload(repo: "o/A-GGUF", variant: "A-Q4_K_M")
        try await Task.sleep(nanoseconds: 200_000_000)
        let b = try await client.hubDownload(repo: "o/B-GGUF", variant: "B-Q4_K_M")     // queued, not refused
        try await Task.sleep(nanoseconds: 300_000_000)
        expectEqual(try await client.job(b.id).waiting, true)
        do { _ = try await client.hubDownload(repo: "o/B-GGUF", variant: "B-Q4_K_M"); expect(false, "duplicate accepted") } catch {}
        try await client.cancel(jobID: b.id)
        let cancelled = try await client.job(b.id, wait: true)
        expectEqual(cancelled.status, .failed)
        expectEqual(cancelled.error, "Cancelled")
        expectEqual(try await client.job(a.id, wait: true).status, .done)
        let c = try await client.hubDownload(repo: "o/C-GGUF", variant: "C-Q4_K_M", startWhenDone: true)
        let cDone = try await client.job(c.id, wait: true)
        expectEqual(cDone.status, .done)
        expectEqual(cDone.result?["started"], "C-Q4_K_M")
        expectEqual(await service.engines.currentRuns().map(\.modelName), ["C-Q4_K_M"])
        for r in await service.engines.currentRuns() { _ = try? await service.engines.stop(engineID: r.engineID) }
    }),
    ("api: queued downloads can be reordered, paused and resumed", {
        let names = ["A", "B", "C", "D"]
        var files: [String: Data] = [:]
        for n in names { files["o/\(n)-GGUF/\(n)-Q4_K_M.gguf"] = GGUFBytes.model() }
        files["o/E-GGUF/E-Q4_K_M.gguf"] = GGUFBytes.model()
        let hub = try FakeHub(files: files, slow: ["o/A-GGUF/A-Q4_K_M.gguf", "o/E-GGUF/E-Q4_K_M.gguf"])
        defer { hub.server.stop() }
        let own = tempDir()
        let service = try GhostService(stateDirectory: URL(fileURLWithPath: tempDir()), adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                       roots: ScanRoots(ghostStateModels: own), healthInterval: 0.1, hubBase: hub.base)
        let server = HTTPServer(port: 0) { await service.handle($0) }
        let port = Int(try server.start())
        defer { server.stop() }
        let client = GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: await service.authToken())
        var ids: [String: String] = [:]
        for n in names {
            ids[n] = try await client.hubDownload(repo: "o/\(n)-GGUF", variant: "\(n)-Q4_K_M").id
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        expectEqual(try await client.job(ids["A"]!).position, 0)
        expectEqual(try await client.job(ids["D"]!).position, 3)
        try await client.moveDownload(ids["D"]!, to: 0)          // asks for the front; lands just after the running one
        try await client.pauseDownload(ids["C"]!)
        expectEqual(try await client.job(ids["D"]!).position, 1)
        expectEqual(try await client.job(ids["C"]!).paused, true)
        do { try await client.moveDownload(ids["A"]!, to: 3); expect(false, "running download moved") } catch {}
        let d = try await client.job(ids["D"]!, wait: true), b = try await client.job(ids["B"]!, wait: true)
        expect(d.finished! <= b.finished!, "D went before B")
        let c = try await client.job(ids["C"]!)
        expectEqual(c.status, .running); expectEqual(c.waiting, true)   // paused: skipped, still queued
        try await client.resumeDownload(ids["C"]!)
        expectEqual(try await client.job(ids["C"]!, wait: true).status, .done)
        // Pausing the one downloading now stops the transfer; resuming finishes it from what arrived.
        let e = try await client.hubDownload(repo: "o/E-GGUF", variant: "E-Q4_K_M")
        try await Task.sleep(nanoseconds: 400_000_000)
        try await client.pauseDownload(e.id)
        try await Task.sleep(nanoseconds: 1_800_000_000)
        let paused = try await client.job(e.id)
        expectEqual(paused.status, .running); expectEqual(paused.paused, true); expectEqual(paused.waiting, true)
        expect(!FileManager.default.fileExists(atPath: own + "/o/E-GGUF/E-Q4_K_M.gguf"), "not finished while paused")
        try await client.resumeDownload(e.id)
        expectEqual(try await client.job(e.id, wait: true).status, .done)
        expect(FileManager.default.fileExists(atPath: own + "/o/E-GGUF/E-Q4_K_M.gguf"), "finished after resume")
    }),
    ("hub: an MLX repository is one download, and lands as a model folder MLX runs", {
        let files: [String: Data] = ["o/Tiny-MLX-4bit/config.json": Data(#"{"model_type":"qwen3","num_hidden_layers":2}"#.utf8),
                                     "o/Tiny-MLX-4bit/model.safetensors": randomBytes(4000, seed: 11),
                                     "o/Tiny-MLX-4bit/tokenizer.json": Data("{}".utf8),
                                     "o/Tiny-MLX-4bit/.gitattributes": Data("x".utf8),
                                     "o/Tiny-MLX-4bit/sample.png": randomBytes(50, seed: 12)]
        let hub = try FakeHub(files: files)
        defer { hub.server.stop() }
        let listed = try await Hub.files(repo: "o/Tiny-MLX-4bit", base: hub.base)
        let v = Hub.variants(from: listed, repo: "o/Tiny-MLX-4bit")
        expectEqual(v.count, 1)
        expectEqual(v.first?.format, "mlx")
        expectEqual(v.first?.name, "Tiny-MLX-4bit")
        expectEqual(v.first?.quant, "4-bit")
        expectEqual(v.first?.files.map(\.path), ["config.json", "model.safetensors", "tokenizer.json"])   // no images, no .gitattributes
        let own = tempDir()
        let service = try GhostService(stateDirectory: URL(fileURLWithPath: tempDir()), adapters: [MLXAdapter()],
                                       roots: ScanRoots(ghostStateModels: own), healthInterval: 0.1, hubBase: hub.base)
        let server = HTTPServer(port: 0) { await service.handle($0) }
        let port = Int(try server.start())
        defer { server.stop() }
        let client = GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: await service.authToken())
        let choices = try await client.hubVariants(repo: "o/Tiny-MLX-4bit")
        expectEqual(choices.first?.variant.format, "mlx")
        let job = try await client.hubDownload(repo: "o/Tiny-MLX-4bit", variant: "Tiny-MLX-4bit")
        expectEqual(try await client.job(job.id, wait: true).status, .done)
        let model = try await client.models().first { $0.name == "o/Tiny-MLX-4bit" }
        expectEqual(model?.format, .safetensors)
        expectEqual(model?.path, own + "/o/Tiny-MLX-4bit")
        if let m = model, case .compatible = MLXAdapter().compatibility(with: m) {} else { expect(false, "MLX can run the folder") }
        expectEqual(try await client.hubVariants(repo: "o/Tiny-MLX-4bit").first?.downloaded, true)
    }),
    ("hub: a model's family, from what it was made from or its name", {
        func family(_ id: String, _ base: String? = nil) -> String { ModelFamily.of(HubModel(id: id, tags: base.map { ["base_model:" + $0, "base_model:quantized:" + $0] } ?? [])) }
        for (id, base, want) in [
            ("unsloth/Qwen4-35B-A3B-GGUF", "Qwen/Qwen4-35B-A3B", "Qwen4"), ("joshuaswarren/SelfForge-35B", "Qwen/Qwen4-35B-A3B", "Qwen4"),
            ("divinetribe/Qwen3.6-27B-abliterated-4bit-mlx", "huihui-ai/Huihui-Qwen3.6-27B-abliterated", "Qwen3.6"),
            ("unsloth/Qwen3-Coder-30B-A3B-Instruct-GGUF", nil, "Qwen3"), ("x/Qwen-7B-Chat", nil, "Qwen"), ("unsloth/gemma-4-E2B-it-GGUF", nil, "Gemma 4"),
            ("AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF", nil, "Muse Glimmer 1.5"), ("mlx-community/Muse-Glimmer-30B-bf16", nil, "Muse Glimmer"),
            ("unsloth/DeepSeek-V4.1-Flash-1214-GGUF", nil, "DeepSeek V4.1"), ("x/Llama-3.1-8B-Instruct", nil, "Llama 3.1"), ("x/Mixtral-8x7B-v0.1", nil, "Mixtral"),
            ("bartowski/MiMo-V2.6-Distill-Qwen-9B-GGUF", nil, "MiMo V2.6"), ("LiquidAI/LFM2.5-24B-A2B", nil, "LFM2.5"), ("google/gemma-7b", nil, "Gemma"),
            ("migtissera/Tess-4.5-27B-GGUF", nil, "Tess 4.5"), ("divinetribe/AesCode-32B-MLX-4bit", nil, "AesCode"),
        ] as [(String, String?, String)] { expectEqual(id + ": " + family(id, base), id + ": " + want) }
    }),
    ("hub: facts from names, README summaries, recommended quantization", {
        let f = HubModel(id: "unsloth/Qwen3-Coder-30B-A3B-Instruct-GGUF", tags: ["gguf"]).facts
        expectEqual(f.billions, 30); expectEqual(f.activeBillions, 3); expectEqual(f.publisher, "unsloth")
        expectEqual(f.capabilities, [.coding])
        expectEqual(HubFacts.parameters(in: "gemma-3-270m-it").0, 0.27)
        expectEqual(HubFacts.parameters(in: "Mixtral-8x7B-v0.1").0, 56)
        expectEqual(HubFacts.parameters(in: "Llama-3.1-8B-Instruct").0, 8)
        expectEqual(HubModel(id: "x/Qwen2.5-VL-7B-Instruct-GGUF", pipelineTag: "image-text-to-text").facts.capabilities, [.vision])
        expectEqual(HubModel(id: "x/DeepSeek-R1-Distill-Qwen-14B-GGUF").facts.capabilities, [.reasoning])
        expectEqual(f.likelyFits(MemoryInfo(totalBytes: 36 << 30, availableBytes: 0)), true)
        expectEqual(HubModel(id: "x/Big-235B-A22B").facts.likelyFits(MemoryInfo(totalBytes: 36 << 30, availableBytes: 0)), false)
        let md = "---\nlicense: mit\n---\n# Title\n\n![badge](x.png)\n\nThis model is a **small** coder tuned from [Qwen](https://q) for fast local use on laptops.\n\n## Usage\n\n```\nrun it\n```\n"
        expectEqual(Hub.summary(of: md), "This model is a small coder tuned from Qwen for fast local use on laptops.")
        let flito = "---\nlicense: x\n---\n\n# FLiTo\n\n[Paper](https://arxiv.org) <!-- TODO(release): arXiv URL --> ·\n[Project page](https://p) ·\n[Code](https://c)\n\nFLiTo is a fast one-step image-to-3D model that runs on a MacBook in seconds.\n"
        expectEqual(Hub.summary(of: flito), "FLiTo is a fast one-step image-to-3D model that runs on a MacBook in seconds.")
        func choice(_ name: String, _ quant: String, _ gb: Int64, _ v: FitEstimate.Verdict) -> HubChoice {
            var fit = FitEstimate.estimate(model: ModelRecord(id: "h", name: name, path: "", sizeBytes: gb << 30, format: .gguf, quant: quant,
                                                              source: "", sourceKind: .local, engines: [], notes: "", kind: .text),
                                           contextTokens: 4096, memory: SystemStats.memory(), freedByStopping: 0)
            fit.verdict = v
            return HubChoice(variant: HubVariant(name: name, quant: quant, files: [HubFile(path: name + ".gguf", size: gb << 30)]), fit: fit, downloaded: false)
        }
        expectEqual(Hub.recommended([choice("Q3", "Q3_K_M", 3, .fits), choice("Q4", "Q4_K_M", 4, .fits), choice("Q8", "Q8_0", 8, .fits)]), "Q4")
        expectEqual(Hub.recommended([choice("Q3", "Q3_K_M", 3, .fits), choice("Q4", "Q4_K_M", 4, .tight), choice("F16", "F16", 16, .tooBig)]), "Q3")
        expectEqual(Hub.recommended([choice("Q4", "Q4_K_M", 4, .tight), choice("Q8", "Q8_0", 8, .tooBig)]), "Q4")
        expectEqual(Hub.recommended([choice("Q8", "Q8_0", 8, .tooBig)]), nil)
        for (name, repo, want) in [("Loyal-Puli-1.5-30B-TQ1_G", "LoyalAI/Loyal-Puli-1.5-30B-GGUF", "TQ1_G"), ("loyal-6gb", "LoyalAI/loyal-6gb", "loyal-6gb"), ("Other-X", "a/B-GGUF", "Other-X")] {
            expectEqual(HubVariant(name: name, quant: "", files: []).shortLabel(repo: repo), want)
        }
        // The maker's own small format, once its engine is here, before a bigger unpacked copy.
        for v in [FitEstimate.Verdict.fits, .tight] {
            var own = choice("Own", "", 7, v); own.onlyEngine = "puli"
            expectEqual(Hub.recommended([own, choice("Q4", "Q4_K_M", 16, v)]), "Own")
            own.needsEngine = "puli"
            expectEqual(Hub.recommended([own, choice("Q4", "Q4_K_M", 16, v)]), "Q4")
        }
    }),
    ("hub: a quantization repeated in a subfolder is its own choice, never added to the root one (DISC-01)", {
        let v = Hub.variants(from: qwen4UncensoredFiles, repo: "AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF")
        expectEqual(Set(v.map(\.name)).count, v.count)
        // Every choice's model files come from one folder; only the shared projector may sit elsewhere.
        for c in v {
            let folders = Set(c.files.filter { !$0.path.contains("mmproj") }.map { ($0.path as NSString).deletingLastPathComponent })
            expect(folders.count == 1, "one folder: " + c.name)
        }
        let root = v.first { $0.name == "Qwen4-35B-A3B-Uncensored-AD-Q4_K_M" }
        expectEqual(root?.files.map(\.path), ["Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-00001-of-00002.gguf",
                                              "Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-00002-of-00002.gguf", "mmproj-Qwen4-35B-A3B-F16.gguf"])
        expectEqual(root?.totalBytes, 24_496_398_624 + 14_080_315_584 + 899_283_104)
        let again = v.first { $0.name == "recompute-20261205/gguf/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M" }
        expectEqual(again?.files.map(\.path), ["recompute-20261205/gguf/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M.gguf", "mmproj-Qwen4-35B-A3B-F16.gguf"])
        expectEqual(again?.quant, "Q4_K_M")
        expect(root?.label != again?.label, "the two Q4_K_M choices read differently")
        expectEqual(again?.label, "Q4_K_M · recompute-20261205")
        let iq3 = v.first { $0.name == "Qwen4-35B-A3B-Uncensored-AD-IQ3_S" }
        expectEqual(iq3?.totalBytes, 19_568_091_424 + 11_520_258_240 + 899_283_104)
        expectEqual(v.last?.name, "Qwen4-35B-A3B-Uncensored-Q8_0")                    // the biggest quantization last
        expect(!v.contains { $0.name.lowercased().contains("lora") }, "adapters are not choices")
        // A quantization only in a subfolder keeps its plain name (BF16/ in the Gemma repository).
        expect(Hub.variants(from: gemma4MTPFiles).contains { $0.name == "gemma-4-26B-A4B-it-BF16" && $0.label == "BF16" }, "BF16 folder")
    }),
    ("hub: a folder copy with the same file names downloads beside the top-level one, not over it", {
        let rootA = randomBytes(3000, seed: 21), rootB = randomBytes(3000, seed: 22)
        let subA = randomBytes(3100, seed: 23), subB = randomBytes(3000, seed: 24), proj = randomBytes(400, seed: 25)
        let hub = try FakeHub(files: ["o/Dup-GGUF/Dup-IQ3_S-00001-of-00002.gguf": rootA,
                                      "o/Dup-GGUF/Dup-IQ3_S-00002-of-00002.gguf": rootB,
                                      "o/Dup-GGUF/redo/gguf/Dup-IQ3_S-00001-of-00002.gguf": subA,
                                      "o/Dup-GGUF/redo/gguf/Dup-IQ3_S-00002-of-00002.gguf": subB,
                                      "o/Dup-GGUF/mmproj-Dup-F16.gguf": proj])
        defer { hub.server.stop() }
        let own = tempDir()
        let service = try GhostService(stateDirectory: URL(fileURLWithPath: tempDir()), adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                       roots: ScanRoots(ghostStateModels: own), healthInterval: 0.1, hubBase: hub.base)
        let server = HTTPServer(port: 0) { await service.handle($0) }
        let port = Int(try server.start())
        defer { server.stop() }
        let client = GhostClient(baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, token: await service.authToken())
        let names = try await client.hubVariants(repo: "o/Dup-GGUF").map(\.variant.name)
        expectEqual(names, ["Dup-IQ3_S", "redo/gguf/Dup-IQ3_S"])
        for name in names {
            let job = try await client.hubDownload(repo: "o/Dup-GGUF", variant: name)
            expectEqual(try await client.job(job.id, wait: true).status, .done)
        }
        let dir = own + "/o/Dup-GGUF"
        expectEqual(FileManager.default.contents(atPath: dir + "/Dup-IQ3_S-00001-of-00002.gguf"), rootA)
        expectEqual(FileManager.default.contents(atPath: dir + "/redo/gguf/Dup-IQ3_S-00001-of-00002.gguf"), subA)
        // The folder copy has its own projector beside it, where the model looks for one.
        expectEqual(FileManager.default.contents(atPath: dir + "/redo/gguf/mmproj-Dup-F16.gguf"), proj)
        expectEqual(try await client.hubVariants(repo: "o/Dup-GGUF").map(\.downloaded), [true, true])
    }),
    ("hub: a small version nothing here reads says why, and why the ones that run are bigger", {
        func file(_ type: UInt8, _ bytes: Int) -> Data {
            let path = tempDir() + "/m.gguf"
            writeTensorGGUF(path, tensors: [("zz", randomBytes(bytes, seed: 31))])
            var d = FileManager.default.contents(atPath: path)!
            d[d.range(of: Data("zz".utf8))!.upperBound + 12] = type   // after the name: dimensions (4), size (8), type
            return d
        }
        let hub = try FakeHub(files: ["o/Odd-30B-GGUF/Odd-30B-TQ1_G.gguf": file(144, 4096), "o/Odd-30B-GGUF/Odd-30B-Q4_K_M.gguf": file(0, 9000)])
        defer { hub.server.stop() }
        let service = try GhostService(stateDirectory: URL(fileURLWithPath: tempDir()), adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                       roots: ScanRoots(ghostStateModels: tempDir()), healthInterval: 0.1, hubBase: hub.base)
        let choices = try await service.hubVariants(repo: "o/Odd-30B-GGUF")
        func why(_ name: String) -> String? { choices.first { $0.variant.name.hasSuffix(name) }?.unsupported }
        expect(why("TQ1_G")?.contains("Loyal's Puli format") == true && why("TQ1_G")?.contains("what makes them bigger") == true, "\(String(describing: why("TQ1_G")))")
        expect(choices.count == 2 && why("Q4_K_M") == nil, "\(choices.map(\.variant.name))")
        // Someone else's PULI_T1: an ordinary-looking header, or none read yet, does not make it an ordinary file.
        let other = try FakeHub(files: ["o/Odd-30B-GGUF/Odd-30B-PULI_T1.gguf": file(0, 4096)])
        defer { other.server.stop() }
        let s2 = try GhostService(stateDirectory: URL(fileURLWithPath: tempDir()), adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort())],
                                  roots: ScanRoots(ghostStateModels: tempDir()), healthInterval: 0.1, hubBase: other.base)
        for check in [true, false] {
            let why = try await s2.hubVariants(repo: "o/Odd-30B-GGUF", check: check).first?.unsupported
            expect(why?.contains("PULI_T1") == true, "PULI_T1, checked: \(check)")
        }
    }),
    ("hub: multi-token prediction helpers are not choices and are never recommended (DISC-06)", {
        let v = Hub.variants(from: gemma4MTPFiles, repo: "unsloth/gemma-4-26B-A4B-it-GGUF")
        expect(!v.contains { $0.name.lowercased().contains("mtp") }, "no MTP choice")
        expect(!v.contains { $0.files.contains { $0.path.lowercased().contains("mtp") } }, "MTP files ride along with no choice")
        expectEqual(v.count, 21)                                                         // 20 at the top, BF16 in its folder
        expectEqual(v.first?.name, "gemma-4-26B-A4B-it-UD-IQ2_XXS")
        expectEqual(v.first?.totalBytes, 9_922_480_608 + 1_193_058_784)
        // The audited Mac: about 14 GB free, so only a tiny file "fits" comfortably.
        let choices = v.map { variant -> HubChoice in
            var fit = FitEstimate.estimate(model: ModelRecord(id: "h", name: variant.name, path: "", sizeBytes: variant.totalBytes, format: .gguf,
                                                              quant: variant.quant, source: "", sourceKind: .local, engines: [], notes: "", kind: .text),
                                           contextTokens: 4096, memory: SystemStats.memory(), freedByStopping: 0)
            fit.verdict = variant.totalBytes < 5_000_000_000 ? .fits : variant.totalBytes < 14_000_000_000 ? .tight : .tooBig
            return HubChoice(variant: variant, fit: fit, downloaded: false)
        }
        expectEqual(Hub.recommended(choices), "gemma-4-26B-A4B-it-UD-Q3_K_M")     // the largest that fits once apps are closed
    }),
    ("hub: Discover's filter and its card give one answer to \"does it fit\" (DISC-02)", {
        // The audited case: a 36 GB Mac with 14.7 GB free, Discover opening on Qwen4-35B-A3B.
        let gib: UInt64 = 1 << 30
        let busy = MemoryInfo(totalBytes: 36 * gib, availableBytes: 147 * gib / 10)
        let facts = HubModel(id: "AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF").facts
        expectEqual(facts.likelyFits(MemoryInfo(totalBytes: busy.totalBytes, availableBytes: 0)), true)
        let v = Hub.variants(from: qwen4UncensoredFiles)
        let smallest = HubChoice.judge(v[0], memory: busy, freedByStopping: 0)
        expectEqual(v[0].name, "Qwen4-35B-A3B-Uncensored-AD-IQ2_XXS")
        // It fits the Mac, not what is free this second: amber, never the red "too big".
        expectEqual(smallest.verdict, .tight)
        expect(smallest.message.hasPrefix("Fits this Mac if you close apps"), smallest.message)
        // Nothing is running, so there is no model to stop; with one running, stopping it is offered.
        expect(!smallest.message.contains("running model"), smallest.message)
        expect(HubChoice.judge(v[0], memory: busy, freedByStopping: 2 << 30).message.contains("stop the running model"), "offered when one runs")
        // The list's mark says the same as the card: the Mac can hold it, but not with 14.7 GB free (amber).
        let typical = facts.typicalBytes ?? 0
        expectEqual(FitEstimate.fitsNow(fileBytes: typical, availableBytes: Int64(busy.availableBytes)), false)
        expectEqual(FitEstimate.fitsNow(fileBytes: 4 << 30, availableBytes: Int64(busy.availableBytes)), true)
        // Recommended: the largest the Mac can hold (its Q4_K_M is 38.6 GB, too big here), not the worst one.
        let choices = v.map { HubChoice(variant: $0, fit: HubChoice.judge($0, memory: busy, freedByStopping: 0), downloaded: false) }
        expectEqual(Hub.recommended(choices), "Qwen4-35B-A3B-Uncensored-AD-IQ2_XS")
        expectEqual(choices.first { $0.variant.name == "Qwen4-35B-A3B-Uncensored-AD-Q4_K_M" }?.fit.verdict, .tooBig)
        // Red only for what this Mac cannot hold at all, and then the list agrees.
        let q8 = choices.first { $0.variant.name == "Qwen4-35B-A3B-Uncensored-Q8_0" }
        expectEqual(q8?.fit.verdict, .tooBig)
        expect(q8?.fit.message.contains("more than this Mac's 36 GB") == true, q8?.fit.message ?? "")
        let small = MemoryInfo(totalBytes: 16 * gib, availableBytes: 12 * gib)
        expectEqual(facts.likelyFits(MemoryInfo(totalBytes: small.totalBytes, availableBytes: 0)), false)
        expect(choices.map { HubChoice.judge($0.variant, memory: small, freedByStopping: 0).verdict }.allSatisfy { $0 == .tooBig }, "all too big on 16 GB")
        // Free memory now still decides green.
        let idle = MemoryInfo(totalBytes: 36 * gib, availableBytes: 32 * gib)
        expectEqual(HubChoice.judge(v[0], memory: idle, freedByStopping: 0).verdict, .fits)
        // The list and the card use the same yardstick: a model the list calls too big has no
        // download the card would call anything but too big, and the reverse.
        for (billions, ram) in [(8.0, 8), (14.0, 16), (32.0, 24), (35.0, 36), (70.0, 48), (70.0, 64), (120.0, 96)] {
            let mem = MemoryInfo(totalBytes: UInt64(ram) * gib, availableBytes: 0)
            let q4 = Int64(billions * 1e9 * 4.85 / 8)
            let card = HubChoice.judge(HubVariant(name: "m-Q4_K_M", quant: "Q4_K_M", files: [HubFile(path: "m-Q4_K_M.gguf", size: q4)]),
                                       memory: mem, freedByStopping: 0).verdict
            let list = HubModel(id: "o/M-\(Int(billions))B-GGUF").facts.likelyFits(MemoryInfo(totalBytes: mem.totalBytes, availableBytes: 0))
            expectEqual(list, card != .tooBig)
        }
    }),
    ("discover: the opening list shows each model once, through a known copy, and skips unused repos (DISC-04)", {
        let picks = HubOpening.picks(trendingDec19)
        // Seven Qwen4-35B-A3B GGUF copies trend at once (two uncensored, one a repack of unsloth's): one row.
        let qwen = picks.filter { $0.baseModel == "Qwen/Qwen4-35B-A3B" && $0.model.runnable == .gguf }
        expectEqual(qwen.map(\.id), ["unsloth/Qwen4-35B-A3B-GGUF"])
        expectEqual(qwen.first?.versions, 7)
        expectEqual(Set(picks.map { ($0.model.runnable == .mlx ? "mlx:" : "") + ($0.baseModel ?? $0.id) }).count, picks.count)
        // A fine-tune is its own model, not a version of its base.
        expect(picks.contains { $0.id == "banyohavlusu23/Qwen4-35B-A3B-Fable-5-Coding-Distilled-GGUF" }, "fine-tune kept")
        // The lab's own copy (or a known quantizer's) is the face, never the uncensored repack.
        expectEqual(picks.first { $0.baseModel == "meta-models/Muse-Glimmer-1.5-30B" }?.id, "meta-models/Muse-Glimmer-1.5-30B-GGUF")
        expectEqual(picks.first { $0.baseModel == "meta-models/Muse-Glimmer-1.5-30B" }?.versions, 3)
        // Repositories almost nobody has downloaded are left out (0, 124 and 850 downloads).
        for gone in ["orcarouter/Qwen4-35B-A3B-abliterated-MLX", "apple/dStreamer", "rapid-mlx/Adaptive-Harmonic-Inkling-2-Mini-4bit-MLX"] {
            expect(!picks.contains { $0.id == gone }, gone)
        }
        expect(picks.allSatisfy { ($0.model.downloads ?? 0) >= HubOpening.minimumDownloads }, "download floor")
        // The top eight, as Discover's "Trending now" shows them, name eight different models.
        expectEqual(Set(picks.prefix(8).map { $0.baseModel ?? $0.id }).count, 8)
        // Opening: never an uncensored repack, even on the audit's day when one trended first.
        expectEqual(HubOpening.firstChoice(picks), "unsloth/Qwen4-35B-A3B-GGUF")
        var auditDay = trendingDec19
        auditDay.swapAt(0, 1)
        expectEqual(HubOpening.firstChoice(HubOpening.picks(auditDay)), "unsloth/Qwen4-35B-A3B-GGUF")
        let onlyRepacks = [trendingRow("x/Big-Uncensored-GGUF", downloads: 50_000, trending: 9, tags: ["gguf", "base_model:quantized:lab/Big"]),
                           trendingRow("y/Small-GGUF", downloads: 50_000, trending: 8, tags: ["gguf"])]
        expectEqual(HubOpening.firstChoice(HubOpening.picks(onlyRepacks)), "y/Small-GGUF")
    }),
    ("discover: README summaries leave out link rows and API promotions (UIB-14)", {
        let readme = """
        ---
        base_model: Qwen/Qwen4-35B-A3B
        ---

        # Read our guide: [How to Run It Locally](https://example.com/guide)
        <div>
          <p><em>Dynamic GGUFs of Qwen4-35B-A3B Uncensored. Choose the original 1.8 release or v6 with a separate Repair LoRA.</em></p>
          <ul>
            <li>Explore the <a href="https://hf.co/c">Uncensored collection</a> or <a href="https://api.example.com">try Qwen4 Uncensored via API for free</a>.</li>
          </ul>
        </div>

        ---

        # Qwen4-35B-A3B Uncensored GGUF

        ## Choose a GGUF version

        [**v6 — current GGUFs**](https://hf.co/x/tree/v6) · [**v1.8 — original GGUFs**](https://hf.co/x/tree/v1.8) · [Compare benchmark results](#bench)
        """
        let s = Hub.summary(of: readme)
        expect(!s.localizedCaseInsensitiveContains("via API"), s)
        expect(!s.contains("current GGUFs"), s)
        expect(s.hasPrefix("Dynamic GGUFs of Qwen4-35B-A3B Uncensored."), s)
    }),
    ("hub: a tiny GGUF beside a model (a steering file) is not a choice, and sizes under 1 MB never read 0 MB", {
        // mehmetmilly/Pack-of-Pups-Mac-GGUF, 2026-12-19: a 17.1 GB model and pups-uncensor.gguf, 321 KB,
        // an "uncensor" direction applied with runtime/uncensor-ablation.patch. Discover offered it as
        // the recommended quality, "0 MB", with "model 0 MB" in the fit.
        let files = [HubFile(path: ".gitattributes", size: 1_635), HubFile(path: "README.md", size: 9_173), HubFile(path: "SHA256SUMS", size: 176),
                     HubFile(path: "bin/pups", size: 9_869), HubFile(path: "bin/pupsd.py", size: 11_905), HubFile(path: "bin/xmltools.py", size: 4_596),
                     HubFile(path: "pack-of-pups-PTQ1_S.gguf", size: 17_131_740_704), HubFile(path: "pups-uncensor.gguf", size: 321_376),
                     HubFile(path: "runtime/mac-metal-neon-ptq1s.patch", size: 25_406), HubFile(path: "runtime/prism-llama-cpp-commit.txt", size: 41),
                     HubFile(path: "runtime/uncensor-ablation.patch", size: 1_982), HubFile(path: "setup.sh", size: 3_017)]
        let v = Hub.variants(from: files, repo: "mehmetmilly/Pack-of-Pups-Mac-GGUF")
        expectEqual(v.map(\.name), ["pack-of-pups-PTQ1_S"])
        // A repository of only small models keeps them: the rule is relative to the largest.
        let tiny = Hub.variants(from: [HubFile(path: "stories15M-Q8_0.gguf", size: 16_000_000), HubFile(path: "stories15M-F16.gguf", size: 31_000_000)])
        expectEqual(tiny.count, 2)
        expectEqual(ByteFormat.disk(Int64(321_376)), "321 KB")
        expectEqual(ByteFormat.memory(Int64(321_376)), "314 KB")
        expectEqual(ByteFormat.disk(Int64(500)), "500 bytes")
        expectEqual(ByteFormat.memory(Int64(0)), "0 MB")
    }),
    ("updates: versions compare numerically, pre-releases sort lower", {
        expect(UpdateCheck.isNewer("v0.10.0", than: "0.9.1"), "0.10 > 0.9")
        expect(UpdateCheck.isNewer("0.1.0", than: "0.1.0-dev"), "release > dev")
        expect(!UpdateCheck.isNewer("0.1.0-dev", than: "0.1.0"), "dev < release")
        expect(!UpdateCheck.isNewer("v0.1.0", than: "0.1.0"), "same")
        expect(UpdateCheck.isNewer("1.0", than: "0.99.99"), "major")
        expect(UpdateCheck.isNewer("v0.3.0-beta.10", than: "0.3.0-beta.9") && !UpdateCheck.isNewer("0.3.0-beta.1", than: "0.3.0-beta.1"), "a later beta")
        expect(UpdateCheck.isNewer("0.3.5-beta.1", than: "0.3.0-beta.1") && UpdateCheck.isNewer("0.4.0", than: "0.3.5"), "0.3.5 sits between 0.3.0 and 0.4")
        expect(UpdateCheck.isNewer("0.4.0", than: "0.3.0-beta.1") && UpdateCheck.isNewer("0.3.0", than: "0.3.0-beta.2"), "a release after a beta")
    }),
    ("updates: previews go only to those who want them", {
        func r(_ tag: String, draft: Bool = false) -> String {
            #"{"tag_name":"\#(tag)","draft":\#(draft),"html_url":"https://example.com/\#(tag)","assets":[{"name":"a.dmg.sha256","browser_download_url":"no"},{"name":"a.dmg","browser_download_url":"https://example.com/\#(tag).dmg"}]}"#
        }
        func newest(_ json: String, _ previews: Bool) throws -> UpdateCheck.Release? {
            UpdateCheck.newest(in: try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)), previews: previews, current: "0.3.5-beta.4")
        }
        // A fix to an older main release can be published after a newer preview.
        let list = "[" + [r("v0.5.0", draft: true), r("v0.3.6"), r("v0.4.0-beta.2"), r("v0.4.0-beta.10"), r("v0.3.5")].joined(separator: ",") + "]"
        let preview = try newest(list, true)
        expectEqual(preview?.version, "v0.4.0-beta.10"); expectEqual(preview?.downloadURL, "https://example.com/v0.4.0-beta.10.dmg"); expectEqual(preview?.isNewer, true)
        expectEqual(try newest(list, false)?.version, "v0.3.6")
        expectEqual(try newest("[" + r("v0.4.0-beta.1") + "," + r("v0.4.0") + "]", true)?.version, "v0.4.0")
        expectEqual(try newest(r("v0.3.5"), false)?.version, "v0.3.5")
        let mistaken = try newest(r("v0.4.0-beta.1"), false), none = try newest("[]", true)
        expect(mistaken == nil && none == nil, "a preview marked as the latest by mistake, and nothing yet")
        let found = UpdateCheck.Memory(release: preview)
        expect(found.offer(previews: false, current: "0.3.5") == nil && found.offer(previews: true, current: "0.3.5") != nil, "previews turned off")
    }),
    ("updates: a found update stays on offer, and a failed check is tried again within the day", {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3_600) }
        typealias Memory = UpdateCheck.Memory
        expect(Memory().isDue(now: now), "never checked")
        expect(!Memory(answered: ago(5), asked: ago(5)).isDue(now: now), "answered today")
        expect(Memory(answered: ago(25), asked: ago(25)).isDue(now: now), "answered yesterday")
        expect(!Memory(answered: ago(30), asked: ago(0.5)).isDue(now: now), "failed just now")
        expect(Memory(answered: ago(30), asked: ago(2)).isDue(now: now), "failed two hours ago")
        expect(Memory(answered: ago(-48), asked: ago(-48)).isDue(now: now), "a clock that was set back")
        let found = UpdateCheck.Release(version: "v0.3.5-beta.3", pageURL: "https://example.com", downloadURL: nil, isNewer: true)
        let kept = try JSONDecoder().decode(Memory.self, from: JSONEncoder().encode(Memory(answered: ago(1), asked: ago(1), release: found)))
        expectEqual(kept.offer(previews: true, current: "0.3.5-beta.2")?.version, "v0.3.5-beta.3")
        expect(kept.offer(previews: true, current: "0.3.5-beta.3") == nil, "installed")
        expect(kept.offer(previews: true, current: "0.3.5") == nil, "a later version is running")
        // The notification: once for each version, and never for one that isn't offered.
        var said = kept
        expectEqual(said.news(previews: true, current: "0.3.5-beta.2")?.version, "v0.3.5-beta.3")
        expect(said.news(previews: false, current: "0.3.5-beta.2") == nil && said.news(previews: true, current: "0.3.5-beta.3") == nil, "not offered")
        said.told = "v0.3.5-beta.3"
        said = try JSONDecoder().decode(Memory.self, from: JSONEncoder().encode(said))
        expect(said.news(previews: true, current: "0.3.5-beta.2") == nil && said.offer(previews: true, current: "0.3.5-beta.2") != nil, "said once, still on offer")
        said.release?.version = "v0.3.5-beta.4"
        expectEqual(said.news(previews: true, current: "0.3.5-beta.2")?.version, "v0.3.5-beta.4")
    }),
    ("updates: Check for Updates… says what it found and offers the way that works for this copy", {
        func release(_ v: String, dmg: String? = "https://example.com/a.dmg") -> UpdateCheck.Release {
            UpdateCheck.Release(version: v, pageURL: "https://example.com", downloadURL: dmg, isNewer: true)
        }
        func notice(_ r: UpdateCheck.Release?, _ way: SelfUpdate.Way = .install) -> UpdateNotice { UpdateNotice(release: r, way: way, current: "0.3.5-beta.3") }
        let new = notice(release("v0.3.5-beta.4"))
        expectEqual(new.title, "Ghost State 0.3.5-beta.4 is out")
        expect(new.detail.contains("You have 0.3.5-beta.3."), new.detail)
        expectEqual(new.actions, [.install, .whatsNew, .later])
        expectEqual(notice(release("v0.3.5-beta.4", dmg: nil)).actions, [.whatsNew, .later])
        expectEqual(notice(release("v0.3.5-beta.4"), .manual("Unsigned.")).actions, [.download, .whatsNew, .later])
        expectEqual(notice(release("v0.3.5-beta.4"), .homebrew(command: "brew x")).actions, [.copyCommand("brew x"), .whatsNew, .later])
        for r in [nil, release("v0.3.5-beta.3"), release("v0.3.0")] {
            expectEqual(notice(r).title, "You're up to date")
            expectEqual(notice(r).actions, [.ok])
        }
        expectEqual(UpdateNotice(failure: "No internet.").detail, "No internet.")
    }),
] }

/// A small valid GGUF model file, as bytes.
enum GGUFBytes {
    static func model() -> Data {
        let path = tempDir() + "/m.gguf"
        writeTensorGGUF(path, arch: "llama", vocab: 10, tensors: [("w", randomBytes(64, seed: 1))])
        return FileManager.default.contents(atPath: path)!
    }
}

/// AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF (Hugging Face file list, December 2026; safetensors folders and metrics left out).
let qwen4UncensoredFiles: [HubFile] = [
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00001-of-00002.gguf", size: 12709689632),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00002-of-00002.gguf", size: 11520258240),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-IQ2_XXS-00001-of-00002.gguf", size: 11619170592),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-IQ2_XXS-00002-of-00002.gguf", size: 11520258240),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-IQ3_S-00001-of-00002.gguf", size: 19568091424),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-IQ3_S-00002-of-00002.gguf", size: 11520258240),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-IQ4_XS-00001-of-00002.gguf", size: 22629933344),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-IQ4_XS-00002-of-00002.gguf", size: 12800286912),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-00001-of-00002.gguf", size: 24496398624),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-00002-of-00002.gguf", size: 14080315584),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-Q5_K_M-00001-of-00002.gguf", size: 28292243744),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-Q5_K_M-00002-of-00002.gguf", size: 15360344256),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-Q6_K-00001-of-00002.gguf", size: 32381690144),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-AD-Q6_K-00002-of-00002.gguf", size: 21760487616),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-LoRA.gguf", size: 107287392),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-Q8_0-00001-of-00002.gguf", size: 38232744224),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-Q8_0-00002-of-00002.gguf", size: 21760487616),
    HubFile(path: "Qwen4-35B-A3B-Uncensored-Repair-LoRA.gguf", size: 4006208),
    HubFile(path: "README.md", size: 26504),
    HubFile(path: "mmproj-Qwen4-35B-A3B-BF16.gguf", size: 902822048),
    HubFile(path: "mmproj-Qwen4-35B-A3B-F16.gguf", size: 899283104),
    HubFile(path: "recompute-20261205/Qwen4-35B-A3B-Uncensored-LoRA.gguf", size: 107287328),
    HubFile(path: "recompute-20261205/README.md", size: 1056),
    HubFile(path: "recompute-20261205/gguf/Qwen4-35B-A3B-Uncensored-AD-IQ3_S-00001-of-00002.gguf", size: 19568091840),
    HubFile(path: "recompute-20261205/gguf/Qwen4-35B-A3B-Uncensored-AD-IQ3_S-00002-of-00002.gguf", size: 11520258240),
    HubFile(path: "recompute-20261205/gguf/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M.gguf", size: 38576714432),
]

/// unsloth/gemma-4-26B-A4B-it-GGUF (Hugging Face file list, December 2026; safetensors folders and metrics left out).
let gemma4MTPFiles: [HubFile] = [
    HubFile(path: "BF16/gemma-4-26B-A4B-it-BF16-00001-of-00002.gguf", size: 49923215552),
    HubFile(path: "BF16/gemma-4-26B-A4B-it-BF16-00002-of-00002.gguf", size: 581922272),
    HubFile(path: "MTP/README.md", size: 2175),
    HubFile(path: "MTP/mtp-gemma-4-26B-A4B-it-BF16.gguf", size: 855228576),
    HubFile(path: "MTP/mtp-gemma-4-26B-A4B-it-F16.gguf", size: 855228576),
    HubFile(path: "MTP/mtp-gemma-4-26B-A4B-it-Q8_0.gguf", size: 461766816),
    HubFile(path: "README.md", size: 28516),
    HubFile(path: "config.json", size: 3861),
    HubFile(path: "gemma-4-26B-A4B-it-MXFP4_MOE.gguf", size: 16551048928),
    HubFile(path: "gemma-4-26B-A4B-it-Q8_0.gguf", size: 26859861728),
    HubFile(path: "gemma-4-26B-A4B-it-UD-IQ2_M.gguf", size: 10014755296),
    HubFile(path: "gemma-4-26B-A4B-it-UD-IQ2_XXS.gguf", size: 9922480608),
    HubFile(path: "gemma-4-26B-A4B-it-UD-IQ3_S.gguf", size: 11289671136),
    HubFile(path: "gemma-4-26B-A4B-it-UD-IQ3_XXS.gguf", size: 11416548832),
    HubFile(path: "gemma-4-26B-A4B-it-UD-IQ4_NL.gguf", size: 13613037280),
    HubFile(path: "gemma-4-26B-A4B-it-UD-IQ4_XS.gguf", size: 13597177568),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q2_K_XL.gguf", size: 10546934240),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q3_K_M.gguf", size: 12728497888),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q3_K_XL.gguf", size: 12907280096),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q4_K_M.gguf", size: 16947541728),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q4_K_S.gguf", size: 16487610080),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q4_K_XL.gguf", size: 17010980576),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q5_K_M.gguf", size: 21150365408),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q5_K_S.gguf", size: 18850707168),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q5_K_XL.gguf", size: 21217769184),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q6_K.gguf", size: 23172478688),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q6_K_XL.gguf", size: 23295391456),
    HubFile(path: "gemma-4-26B-A4B-it-UD-Q8_K_XL.gguf", size: 27636232928),
    HubFile(path: "imatrix_unsloth.gguf_file", size: 56941536),
    HubFile(path: "mmproj-BF16.gguf", size: 1194828256),
    HubFile(path: "mmproj-F16.gguf", size: 1193058784),
    HubFile(path: "mmproj-F32.gguf", size: 2291200480),
    HubFile(path: "mtp-gemma-4-26B-A4B-it.gguf", size: 461766816),
]

func trendingRow(_ id: String, downloads: Int, trending: Double, tags: [String]) -> HubModel {
    var m = HubModel(id: id, downloads: downloads, pipelineTag: "text-generation", tags: tags)
    m.trendingScore = trending
    m.libraryName = tags.first == "mlx" ? "mlx" : "gguf"
    return m
}

/// Discover's opening rows on 2026-12-19: trending GGUF (top 20) and MLX text models (top 8), as Hugging Face listed them.
let trendingDec19: [HubModel] = [
    trendingRow("unsloth/Qwen4-35B-A3B-GGUF", downloads: 37639329, trending: 509, tags: ["gguf", "base_model:Qwen/Qwen4-35B-A3B", "base_model:quantized:Qwen/Qwen4-35B-A3B"]),
    trendingRow("AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF", downloads: 15230957, trending: 494.9, tags: ["gguf", "base_model:Qwen/Qwen4-35B-A3B", "base_model:quantized:Qwen/Qwen4-35B-A3B"]),
    trendingRow("ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF", downloads: 6040017, trending: 426, tags: ["gguf", "base_model:Qwen/Qwen4-35B-A3B", "base_model:quantized:Qwen/Qwen4-35B-A3B"]),
    trendingRow("LoyalAI/loyal-6gb", downloads: 219511, trending: 407, tags: ["gguf", "base_model:Qwen/Qwen3.8-27B", "base_model:quantized:Qwen/Qwen3.8-27B"]),
    trendingRow("unsloth/DeepSeek-V4.1-Flash-1214-GGUF", downloads: 1469690, trending: 316, tags: ["gguf", "base_model:deepseek-ai/DeepSeek-V4.1-Flash-1214", "base_model:quantized:deepseek-ai/DeepSeek-V4.1-Flash-1214"]),
    trendingRow("banyohavlusu23/Qwen4-35B-A3B-Fable-5-Coding-Distilled-GGUF", downloads: 468812, trending: 294, tags: ["gguf", "base_model:Qwen/Qwen4-35B-A3B", "base_model:finetune:Qwen/Qwen4-35B-A3B"]),
    trendingRow("unsloth/Muse-Glimmer-1.5-30B-GGUF", downloads: 134024, trending: 257, tags: ["gguf", "base_model:meta-models/Muse-Glimmer-1.5-30B", "base_model:quantized:meta-models/Muse-Glimmer-1.5-30B"]),
    trendingRow("AtomicChat/DeepSeek-V4.1-Flash-1214-Uncensored-GSQ-RCO-GGUF", downloads: 446872, trending: 254.1, tags: ["gguf", "base_model:deepseek-ai/DeepSeek-V4.1-Flash-1214", "base_model:quantized:deepseek-ai/DeepSeek-V4.1-Flash-1214"]),
    trendingRow("SC117/Qwen4-35B-A3B-abliterated-UD-GGUF", downloads: 8787759, trending: 198.1, tags: ["gguf", "base_model:unsloth/Qwen4-35B-A3B-GGUF", "base_model:quantized:unsloth/Qwen4-35B-A3B-GGUF"]),
    trendingRow("unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF", downloads: 480233, trending: 173, tags: ["gguf", "base_model:mistralai/NemoChonk-Nano-95B-A7B-Preview", "base_model:quantized:mistralai/NemoChonk-Nano-95B-A7B-Preview"]),
    trendingRow("strata-engine/Qwen4-35B-A3B-Strata", downloads: 2404886, trending: 153, tags: ["gguf", "base_model:Qwen/Qwen4-35B-A3B", "base_model:quantized:Qwen/Qwen4-35B-A3B"]),
    trendingRow("meta-models/Muse-Glimmer-1.5-30B-GGUF", downloads: 160103, trending: 150, tags: ["gguf", "base_model:meta-models/Muse-Glimmer-1.5-30B", "base_model:quantized:meta-models/Muse-Glimmer-1.5-30B"]),
    trendingRow("AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF", downloads: 58407, trending: 135.1, tags: ["gguf", "base_model:meta-models/Muse-Glimmer-1.5-30B", "base_model:quantized:meta-models/Muse-Glimmer-1.5-30B"]),
    trendingRow("ukisai/Swift-Qwen4-35B-A3B-GSQ-RCO-GGUF", downloads: 490768, trending: 125, tags: ["gguf", "base_model:ukisai/Swift-Qwen4-35B-A3B", "base_model:quantized:ukisai/Swift-Qwen4-35B-A3B"]),
    trendingRow("ego-ai/Gemma-4-31B-Persona-Voice-GGUF", downloads: 260205, trending: 115, tags: ["gguf", "base_model:ego-ai/Gemma-4-31B-Persona-Voice", "base_model:quantized:ego-ai/Gemma-4-31B-Persona-Voice"]),
    trendingRow("OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF", downloads: 2163198, trending: 97.3, tags: ["gguf", "base_model:Qwen/Qwen4-35B-A3B", "base_model:quantized:Qwen/Qwen4-35B-A3B"]),
    trendingRow("ukisai/Swift-Qwen4-35B-A3B-GGUF", downloads: 1199534, trending: 96, tags: ["gguf", "base_model:ukisai/Swift-Qwen4-35B-A3B", "base_model:quantized:ukisai/Swift-Qwen4-35B-A3B"]),
    trendingRow("huihui-ai/Huihui-Qwen4-35B-A3B-abliterated-GGUF", downloads: 2860540, trending: 94.5, tags: ["gguf", "base_model:Qwen/Qwen4-35B-A3B", "base_model:quantized:Qwen/Qwen4-35B-A3B"]),
    trendingRow("nokeepai/Qwen4-35B-A3B-Unbound-GGUF", downloads: 2455939, trending: 93.8, tags: ["gguf", "base_model:nokeepai/Qwen4-35B-A3B-Unbound", "base_model:quantized:nokeepai/Qwen4-35B-A3B-Unbound"]),
    trendingRow("chatrlabs/Qwen-Image-2.1-Uncensored-Omni-Quantized", downloads: 1669135, trending: 84.5, tags: ["gguf", "base_model:Qwen/Qwen-Image-2.1", "base_model:quantized:Qwen/Qwen-Image-2.1"]),
    trendingRow("shinmegamiboson/Qwen4-35B-A3B-LookAtMyQuant-3.5-10.6GB", downloads: 128333, trending: 46, tags: ["mlx", "base_model:Qwen/Qwen4-35B-A3B", "base_model:quantized:Qwen/Qwen4-35B-A3B"]),
    trendingRow("shinmegamiboson/Qwen4-35B-A3B-LookAtMyQuant-14.7GB", downloads: 110420, trending: 18, tags: ["mlx", "base_model:Qwen/Qwen4-35B-A3B", "base_model:quantized:Qwen/Qwen4-35B-A3B"]),
    trendingRow("orcarouter/Qwen4-35B-A3B-abliterated-MLX", downloads: 0, trending: 16.099999999999998, tags: ["mlx", "base_model:Qwen/Qwen4-35B-A3B", "base_model:quantized:Qwen/Qwen4-35B-A3B"]),
    trendingRow("apple/dStreamer", downloads: 124, trending: 16, tags: ["mlx", "base_model:Qwen/Qwen3-4B", "base_model:finetune:Qwen/Qwen3-4B"]),
    trendingRow("rapid-mlx/Adaptive-Harmonic-Inkling-2-Mini-4bit-MLX", downloads: 850, trending: 14, tags: ["mlx", "base_model:thinkingmachines/Inkling-2-Mini", "base_model:quantized:thinkingmachines/Inkling-2-Mini"]),
    trendingRow("ddalcu/DeepSeek-V4.1-Flash-1214-MLX-Serve-Lossless", downloads: 2163, trending: 13, tags: ["mlx", "base_model:deepseek-ai/DeepSeek-V4.1-Flash-1214", "base_model:finetune:deepseek-ai/DeepSeek-V4.1-Flash-1214"]),
    trendingRow("OBLITERATUS/Qwen3.8-27B-OBLITERATED", downloads: 720022, trending: 9.1, tags: ["mlx", "base_model:Qwen/Qwen3.8-27B", "base_model:quantized:Qwen/Qwen3.8-27B"]),
    trendingRow("botdevhq/DeepSeek-V4.1-Flash-1214-MLX-256GB", downloads: 2318, trending: 6, tags: ["mlx", "base_model:deepseek-ai/DeepSeek-V4.1-Flash-1214", "base_model:quantized:deepseek-ai/DeepSeek-V4.1-Flash-1214"]),
]
