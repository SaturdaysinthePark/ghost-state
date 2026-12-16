import Foundation

/// Joins GGUF files into one: a model plus a separate part (an engram / per-layer embedding
/// table), or a model split into numbered shards. Some engines (Splash) only load single files.
///
/// The output keeps the first file's metadata (minus split bookkeeping) and every tensor from
/// every file, re-laid out with fresh offsets. Tensor data is copied byte for byte, streamed,
/// so memory use stays small even for 40 GB models.
public enum GGUFMerge {
    public enum MergeError: Error, LocalizedError, Equatable {
        case notGGUF(String)
        case duplicateTensor(String)
        case alignmentMismatch(String)
        case notEnoughSpace(needed: Int64, free: Int64)
        case outputExists(String)
        case io(String)

        public var errorDescription: String? {
            switch self {
            case .notGGUF(let p): return "\((p as NSString).lastPathComponent) is not a readable GGUF file."
            case .duplicateTensor(let n): return "Both files contain the tensor “\(n)”, so they cannot be joined."
            case .alignmentMismatch(let p): return "\((p as NSString).lastPathComponent) uses a different data alignment and cannot be joined."
            case .notEnoughSpace(let need, let free):
                return String(format: "Joining needs %.1f GB of free disk space; %.1f GB is free.", Double(need) / 1e9, Double(free) / 1e9)
            case .outputExists(let p): return "\(p) already exists."
            case .io(let why): return why
            }
        }
    }

    public struct TensorInfo: Sendable, Hashable {
        public var name: String
        public var dims: [UInt64]
        public var type: UInt32
        /// Offset inside the data section.
        public var offset: UInt64
    }

    /// The parts of a GGUF header needed to rewrite it.
    public struct Layout: Sendable {
        public var version: UInt32
        /// Each metadata entry's key and its raw bytes (key and value), in file order.
        public var metadata: [(key: String, raw: Data)]
        public var tensors: [TensorInfo]
        public var alignment: UInt64
        /// File offset where tensor data begins.
        public var dataStart: UInt64
        public var fileSize: UInt64
    }

    // MARK: reading

    public static func layout(of path: String) throws -> Layout {
        let size = UInt64(Files.size(atPath: path))
        guard let handle = FileHandle(forReadingAtPath: path) else { throw MergeError.notGGUF(path) }
        defer { try? handle.close() }
        // Headers are usually a few MB (tokenizer vocabularies); read more only if needed.
        for window in [16 << 20, 128 << 20, 512 << 20] {
            try handle.seek(toOffset: 0)
            let data = try handle.read(upToCount: window) ?? Data()
            var cursor = Cursor(data: data)
            if let parsed = try? parseHeader(&cursor, fileSize: size) { return parsed }
            if data.count < window { break }   // whole file read and still not valid
        }
        throw MergeError.notGGUF(path)
    }

    struct Truncated: Error {}

    struct Cursor {
        let data: Data
        var pos = 0
        mutating func bytes(_ n: Int) throws -> Data {
            guard n >= 0, pos + n <= data.count else { throw Truncated() }
            defer { pos += n }
            return data.subdata(in: data.startIndex + pos ..< data.startIndex + pos + n)
        }
        mutating func int<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let b = try bytes(MemoryLayout<T>.size)
            return T(truncatingIfNeeded: b.reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) })
        }
        mutating func string() throws -> String {
            let n = try int(UInt64.self)
            guard n < 1 << 24 else { throw Truncated() }
            return String(decoding: try bytes(Int(n)), as: UTF8.self)
        }
        mutating func skipValue(type: UInt32) throws {
            if let size = GGUFHeader.Reader.fixedSize(type) { _ = try bytes(size); return }
            switch type {
            case 8: _ = try string()
            case 9:
                let inner = try int(UInt32.self)
                let count = try int(UInt64.self)
                guard count < 1 << 32 else { throw Truncated() }
                if let size = GGUFHeader.Reader.fixedSize(inner) { _ = try bytes(Int(count) * size) }
                else if inner == 8 { for _ in 0..<count { _ = try string() } }
                else { throw Truncated() }
            default: throw Truncated()
            }
        }
    }

    static func parseHeader(_ c: inout Cursor, fileSize: UInt64) throws -> Layout {
        guard try c.bytes(4) == Data("GGUF".utf8) else { throw Truncated() }
        let version = try c.int(UInt32.self)
        guard (2...3).contains(version) else { throw Truncated() }
        let tensorCount = try c.int(UInt64.self)
        let kvCount = try c.int(UInt64.self)
        guard tensorCount < 1_000_000, kvCount < 100_000 else { throw Truncated() }

        var metadata: [(String, Data)] = []
        var alignment: UInt64 = 32
        for _ in 0..<kvCount {
            let start = c.pos
            let key = try c.string()
            let type = try c.int(UInt32.self)
            if key == "general.alignment", type == 4 {
                let a = UInt64(try c.int(UInt32.self))
                if a > 0 && a.nonzeroBitCount == 1 { alignment = a }
            } else {
                try c.skipValue(type: type)
            }
            metadata.append((key, c.data.subdata(in: c.data.startIndex + start ..< c.data.startIndex + c.pos)))
        }
        var tensors: [TensorInfo] = []
        for _ in 0..<tensorCount {
            let name = try c.string()
            let nDims = try c.int(UInt32.self)
            guard nDims <= 8 else { throw Truncated() }
            var dims: [UInt64] = []
            for _ in 0..<nDims { dims.append(try c.int(UInt64.self)) }
            let type = try c.int(UInt32.self)
            let offset = try c.int(UInt64.self)
            tensors.append(TensorInfo(name: name, dims: dims, type: type, offset: offset))
        }
        let dataStart = align(UInt64(c.pos), alignment)
        guard dataStart <= fileSize else { throw Truncated() }
        return Layout(version: version, metadata: metadata, tensors: tensors, alignment: alignment,
                      dataStart: dataStart, fileSize: fileSize)
    }

    static func align(_ v: UInt64, _ a: UInt64) -> UInt64 { (v + a - 1) / a * a }

    /// Each tensor's byte range in its file: from its offset to the next tensor (or end of file).
    static func slots(_ l: Layout) -> [(info: TensorInfo, start: UInt64, length: UInt64)] {
        let dataSize = l.fileSize - l.dataStart
        let sorted = l.tensors.sorted { $0.offset < $1.offset }
        return sorted.enumerated().map { i, t in
            let end = i + 1 < sorted.count ? sorted[i + 1].offset : dataSize
            return (t, l.dataStart + t.offset, end - t.offset)
        }
    }

    // MARK: planning

    public struct Plan: Sendable {
        public var inputs: [String]
        public var output: String
        public var tensorCount: Int
        /// Size of the joined file.
        public var outputBytes: Int64
    }

    /// Checks the inputs can be joined and works out the size, without writing anything.
    public static func plan(main: String, parts: [String], output: String) throws -> Plan {
        let layouts = try ([main] + parts).map { p -> (String, Layout) in (p, try layout(of: p)) }
        let alignment = layouts[0].1.alignment
        var names = Set<String>()
        var dataBytes: UInt64 = 0
        for (path, l) in layouts {
            guard l.alignment == alignment else { throw MergeError.alignmentMismatch(path) }
            for t in l.tensors where !names.insert(t.name).inserted { throw MergeError.duplicateTensor(t.name) }
            dataBytes += slots(l).reduce(0) { $0 + align($1.length, alignment) }
        }
        let headerBytes = headerData(layouts.map(\.1), offsets: [:]).count
        let total = align(UInt64(headerBytes), alignment) + dataBytes
        return Plan(inputs: layouts.map(\.0), output: output, tensorCount: names.count, outputBytes: Int64(total))
    }

    // MARK: writing

    /// Keys that describe how the original was split; they would be wrong in the joined file.
    static func keep(_ key: String) -> Bool { !key.hasPrefix("split.") && !key.hasPrefix("GGUF.") }

    static func headerData(_ layouts: [Layout], offsets: [String: UInt64]) -> Data {
        let main = layouts[0]
        let kept = main.metadata.filter { keep($0.key) }
        let tensors = layouts.flatMap { slots($0).map(\.info) }
        var d = Data("GGUF".utf8)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put(UInt32(3)); put(UInt64(tensors.count)); put(UInt64(kept.count))
        for kv in kept { d.append(kv.raw) }
        for t in tensors {
            put(UInt64(t.name.utf8.count)); d.append(contentsOf: Array(t.name.utf8))
            put(UInt32(t.dims.count)); t.dims.forEach { put($0) }
            put(t.type); put(offsets[t.name] ?? 0)
        }
        return d
    }

    public struct Result: Sendable, Codable, Hashable {
        public var output: String
        public var tensorCount: Int
        public var bytes: Int64
        public var seconds: Double
    }

    /// Joins `main` and `parts` into `output`. Writes to a temporary file next to `output` and
    /// renames it at the end, so a crash or a full disk never leaves a half-written model behind.
    /// `progress` gets the fraction done, 0…1.
    public static func merge(main: String, parts: [String], output: String,
                             progress: @Sendable (Double) -> Void = { _ in },
                             isCancelled: @Sendable () -> Bool = { false }) throws -> Result {
        let started = Date()
        guard !FileManager.default.fileExists(atPath: output) else { throw MergeError.outputExists(output) }
        let plan = try plan(main: main, parts: parts, output: output)
        let dir = (output as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let free = try? URL(fileURLWithPath: dir).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < plan.outputBytes + (1 << 30) {
            throw MergeError.notEnoughSpace(needed: plan.outputBytes + (1 << 30), free: free)
        }

        let layouts = try ([main] + parts).map { try layout(of: $0) }
        let alignment = layouts[0].alignment
        var offsets: [String: UInt64] = [:]
        var cursor: UInt64 = 0
        for l in layouts {
            for s in slots(l) { offsets[s.info.name] = cursor; cursor += align(s.length, alignment) }
        }

        let temp = output + ".partial"
        try? FileManager.default.removeItem(atPath: temp)
        guard FileManager.default.createFile(atPath: temp, contents: nil),
              let out = FileHandle(forWritingAtPath: temp) else { throw MergeError.io("Cannot write \(temp)") }
        var ok = false
        defer {
            try? out.close()
            if !ok { try? FileManager.default.removeItem(atPath: temp) }
        }
        do {
            var header = headerData(layouts, offsets: offsets)
            header.append(Data(count: Int(align(UInt64(header.count), alignment)) - header.count))
            try out.write(contentsOf: header)

            let total = Double(cursor)
            var written: UInt64 = 0
            let chunk = 8 << 20
            for (path, l) in zip([main] + parts, layouts) {
                guard let input = FileHandle(forReadingAtPath: path) else { throw MergeError.io("Cannot read \(path)") }
                defer { try? input.close() }
                for s in slots(l) {
                    try input.seek(toOffset: s.start)
                    var left = s.length
                    while left > 0 {
                        if isCancelled() { throw MergeError.io("Cancelled") }
                        let n = Int(min(UInt64(chunk), left))
                        guard let data = try input.read(upToCount: n), data.count == n else {
                            throw MergeError.io("\((path as NSString).lastPathComponent) ended early")
                        }
                        try out.write(contentsOf: data)
                        left -= UInt64(n)
                        written += UInt64(n)
                    }
                    let pad = align(s.length, alignment) - s.length
                    if pad > 0 { try out.write(contentsOf: Data(count: Int(pad))); written += pad }
                    progress(total > 0 ? Double(written) / total : 1)
                }
            }
            try out.synchronize()
        } catch let e as MergeError {
            throw e
        } catch {
            throw MergeError.io(error.localizedDescription)
        }

        // Check the result reads back as the model we meant to write.
        let check = try layout(of: temp)
        guard check.tensors.count == plan.tensorCount, Int64(check.fileSize) == plan.outputBytes else {
            throw MergeError.io("The joined file did not check out (\(check.tensors.count) tensors, \(check.fileSize) bytes).")
        }
        try FileManager.default.moveItem(atPath: temp, toPath: output)
        ok = true
        return Result(output: output, tensorCount: plan.tensorCount, bytes: plan.outputBytes,
                      seconds: (Date().timeIntervalSince(started) * 10).rounded() / 10)
    }
}
