import Foundation

/// Splash's own word on whether it runs an MLX model. It serves a few models at exact sizes (Qwen3.8 27B, not
/// Qwen3.5 0.8B), and its engine says which in a moment, from the settings and the tables of contents of the files.
public enum SplashCheck {
    public enum Answer: Sendable, Hashable { case runs, refuses(String) }

    private static let known = LockedBox<[String: Answer]>([:])

    /// Nil when it can't be asked: Splash isn't here, or is too old to say.
    public static func ask(_ model: ModelRecord, splash executable: String?) -> Answer? {
        guard let executable, model.format == .safetensors, Files.isFile(atPath: model.path + "/config.json") else { return nil }
        // <prefix>/bin/splash → <prefix>/libexec/engine/splash (Homebrew's layout).
        let engine = ((Files.realPath(executable) as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent + "/libexec/engine/splash"
        guard FileManager.default.isExecutableFile(atPath: engine) else { return nil }
        let changed = (try? FileManager.default.attributesOfItem(atPath: model.path + "/config.json"))?[.modificationDate] as? Date
        let key = "\(engine)|\(model.path)|\(changed?.timeIntervalSince1970 ?? 0)|\(model.sizeBytes)"
        if let k = known.get()[key] { return k }
        guard let answer = check(engine, model.path) else { return nil }
        known.update { $0[key] = answer }
        return answer
    }

    private static func check(_ engine: String, _ folder: String) -> Answer? {
        let config = folder + "/config.json"
        guard let first = run(engine, ["model-check", "mlx-affine", "none", config]) else { return nil }
        if case .refuses = first { return first }
        // The settings are right; now the weights, from each file's table of contents alone.
        let headers = FileManager.default.temporaryDirectory.appendingPathComponent("ghoststate-splash-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: headers) }
        guard (try? FileManager.default.createDirectory(at: headers, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        for f in Files.sortedEntries(folder) where f.hasSuffix(".safetensors") {
            guard let h = Safetensors.headerBytes(folder + "/" + f), (try? h.write(to: headers.appendingPathComponent(f))) != nil else { return nil }
        }
        return run(engine, ["model-check", "mlx-affine", "none", config, headers.path])
    }

    private static func run(_ engine: String, _ arguments: [String]) -> Answer? {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: engine); p.arguments = arguments; p.standardOutput = out; p.standardError = err
        // Not waitUntilExit, which runs the thread's event loop as it waits: on the main thread that draws the app inside its own drawing.
        let ended = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in ended.signal() }
        guard (try? p.run()) != nil else { return nil }
        let late = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: late)
        let said = out.fileHandleForReading.readDataToEndOfFile(), wrong = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ended.wait(); late.cancel()
        if p.terminationStatus == 0, (try? JSONDecoder().decode(JSONValue.self, from: said))?["family"]?.stringValue != nil { return .runs }
        // An older engine has no such command, and answers with how it is used.
        guard p.terminationReason == .exit, wrong.hasPrefix("error: "), !wrong.contains("unknown command") else { return nil }
        return .refuses(String((wrong.split(separator: "\n").first ?? "").dropFirst(7)))
    }
}

/// The table of contents at the start of a safetensors file: eight bytes of length, then JSON.
enum Safetensors {
    static func headerBytes(_ path: String) -> Data? {
        guard let f = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? f.close() }
        guard let n = try? f.read(upToCount: 8), n.count == 8 else { return nil }
        let length = n.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
        guard length > 1, length < 100_000_000, let d = try? f.read(upToCount: Int(length)), d.count == Int(length) else { return nil }
        return n + d
    }
    static func header(_ path: String) -> [String: JSONValue]? {
        guard let d = headerBytes(path), case .object(let h)? = try? JSONDecoder().decode(JSONValue.self, from: d.dropFirst(8)) else { return nil }
        return h
    }

    /// The bytes of the tensors in a model folder whose names `match`, reading only the files that hold some.
    static func bytes(in folder: String, where match: (String) -> Bool) -> Int64 {
        var files: Set<String> = []
        if let d = FileManager.default.contents(atPath: folder + "/model.safetensors.index.json"),
           case .object(let map)? = (try? JSONDecoder().decode(JSONValue.self, from: d))?["weight_map"] {
            for (name, file) in map where match(name) { if let f = file.stringValue, !f.contains("/") { files.insert(f) } }
        } else { files = Set(Files.sortedEntries(folder).filter { $0.hasSuffix(".safetensors") }) }
        var total: Int64 = 0
        for f in files {
            for (name, t) in header(folder + "/" + f) ?? [:] where match(name) {
                if case .array(let at)? = t["data_offsets"], at.count == 2, let a = at[0].numberValue, let b = at[1].numberValue, b > a { total += Int64(b - a) }
            }
        }
        return total
    }
}
