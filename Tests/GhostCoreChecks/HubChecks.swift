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

    init(files: [String: Data], corrupt: Set<String> = []) throws {
        self.files = files
        let requests = self.requests
        server = HTTPServer(port: 0) { req in
            requests.update { $0.append("\(req.method) \(req.path) auth=\(req.headers["authorization"] != nil)") }
            let p = req.path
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
    ("hub: search, files and download choices", {
        let hub = try FakeHub(files: [
            "o/Tiny-GGUF/Tiny-Q4_K_M.gguf": randomBytes(3000, seed: 1),
            "o/Tiny-GGUF/Tiny-Q8_0.gguf": randomBytes(5000, seed: 2),
            "o/Tiny-GGUF/big/Tiny-BF16-00001-of-00002.gguf": randomBytes(6000, seed: 3),
            "o/Tiny-GGUF/big/Tiny-BF16-00002-of-00002.gguf": randomBytes(6000, seed: 4),
            "o/Tiny-GGUF/mmproj-Tiny-F16.gguf": randomBytes(500, seed: 5),
            "o/Tiny-GGUF/mmproj-Tiny-F32.gguf": randomBytes(900, seed: 6),
            "o/Tiny-GGUF/README.md": Data("hi".utf8),
        ])
        defer { hub.server.stop() }
        let found = try await Hub.search("tiny", base: hub.base)
        expectEqual(found.map(\.id), ["o/Tiny-GGUF", "gated/Locked-GGUF"])
        expectEqual(found.map(\.gated), [false, true])
        let files = try await Hub.files(repo: "o/Tiny-GGUF", base: hub.base)
        expectEqual(files.count, 7)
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
    ("updates: versions compare numerically, pre-releases sort lower", {
        expect(UpdateCheck.isNewer("v0.10.0", than: "0.9.1"), "0.10 > 0.9")
        expect(UpdateCheck.isNewer("0.1.0", than: "0.1.0-dev"), "release > dev")
        expect(!UpdateCheck.isNewer("0.1.0-dev", than: "0.1.0"), "dev < release")
        expect(!UpdateCheck.isNewer("v0.1.0", than: "0.1.0"), "same")
        expect(UpdateCheck.isNewer("1.0", than: "0.99.99"), "major")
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
