import CryptoKit
import Foundation

/// The same model file kept more than once (the Hugging Face cache, LM Studio, a downloads folder,
/// Ghost State's own folder…). Copies are matched by exact size and by a hash of their first and
/// last 8 MB; hard links and symbolic links to one file are not counted, since removing them frees
/// nothing.
public struct DuplicateGroup: Codable, Sendable, Hashable, Identifiable {
    public var id: String { fingerprint }
    public var fingerprint: String
    public var sizeBytes: Int64
    /// Model ids of every copy, the one to keep first (the one an engine is using, else Ghost
    /// State's own folder, else the oldest).
    public var modelIDs: [String]
    public var paths: [String]
    /// What removing every copy but the first would free.
    public var reclaimableBytes: Int64 { sizeBytes * Int64(max(0, modelIDs.count - 1)) }
}

public enum Duplicates {
    /// Groups of identical single-file models. `inUse` are model ids an engine has loaded.
    public static func find(_ models: [ModelRecord], inUse: Set<String> = [], ownFolder: String = GhostPaths.modelsDirectory,
                            minBytes: Int64 = 50_000_000) -> [DuplicateGroup] {
        // Single files only; small files (configs, tokenizers) are not worth listing.
        let candidates = models.filter { $0.parts.isEmpty && $0.sizeBytes >= minBytes && Files.isFile(atPath: $0.path) }
        let bySize = Dictionary(grouping: candidates, by: \.sizeBytes).filter { $0.value.count > 1 }
        var groups: [DuplicateGroup] = []
        for (size, same) in bySize {
            // One entry per real file: links to the same inode are one copy.
            var seen = Set<String>(), files: [ModelRecord] = []
            for m in same {
                let real = (m.path as NSString).resolvingSymlinksInPath
                let inode = (try? FileManager.default.attributesOfItem(atPath: real)[.systemFileNumber] as? Int).map(String.init) ?? real
                if seen.insert(inode).inserted { files.append(m) }
            }
            guard files.count > 1 else { continue }
            let byHash = Dictionary(grouping: files) { fingerprint(path: $0.path, size: size) ?? UUID().uuidString }
            for (fp, copies) in byHash where copies.count > 1 {
                let ordered = copies.sorted { a, b in
                    func rank(_ m: ModelRecord) -> Int { inUse.contains(m.id) ? 0 : m.path.hasPrefix(ownFolder) ? 1 : 2 }
                    if rank(a) != rank(b) { return rank(a) < rank(b) }
                    return created(a.path) < created(b.path)
                }
                groups.append(DuplicateGroup(fingerprint: fp, sizeBytes: size, modelIDs: ordered.map(\.id), paths: ordered.map(\.path)))
            }
        }
        return groups.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }

    static func created(_ path: String) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: path)[.creationDate]) as? Date) ?? .distantFuture
    }

    /// SHA-256 of the first and last 8 MB (and the size): enough to tell model files apart.
    public static func fingerprint(path: String, size: Int64) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        let chunk = 8 << 20
        guard let head = try? h.read(upToCount: chunk) else { return nil }
        hasher.update(data: head)
        if size > Int64(chunk) * 2 {
            try? h.seek(toOffset: UInt64(size) - UInt64(chunk))
            guard let tail = try? h.read(upToCount: chunk) else { return nil }
            hasher.update(data: tail)
        }
        hasher.update(data: Data(String(size).utf8))
        return hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// Memory an engine actually used for a model at a context size, measured while it ran. Fit
/// estimates prefer these to the formula once a model has run.
public struct MemoryMeasurement: Codable, Sendable, Hashable {
    public var modelID: String
    public var engineID: String
    public var contextTokens: Int
    public var bytes: Int64
    public var date: Date
    /// The engine's own memory and the weights' share of `bytes`, kept apart so the weights can
    /// be counted with today's rule (`EngineMemory.heldWeights`). Nil in older entries.
    public var workingBytes: Int64?
    public var weightsBytes: Int64?
    public init(modelID: String, engineID: String, contextTokens: Int, bytes: Int64, date: Date,
                workingBytes: Int64? = nil, weightsBytes: Int64? = nil) {
        self.modelID = modelID; self.engineID = engineID; self.contextTokens = contextTokens; self.bytes = bytes; self.date = date
        self.workingBytes = workingBytes; self.weightsBytes = weightsBytes
    }
    /// A measurement no Mac could have made (more than its memory) came from a miscounted
    /// figure, not from the engine: it is dropped.
    public static func plausible(_ m: MemoryMeasurement, totalBytes: UInt64) -> Bool {
        m.bytes > 0 && UInt64(m.bytes) <= totalBytes
    }
}

extension FitEstimate {
    /// The estimate, corrected by what the model really used last time on the same engine when
    /// that is known (adjusted for a different context size with the model's own cache layout).
    /// A measurement is not used when it is more than the Mac has, or more than half again the
    /// formula; with `engineID` nil, none is (one engine's figure says little about another's).
    public static func estimate(model: ModelRecord, contextTokens: Int, options: LaunchOptions = LaunchOptions(),
                                draft: ModelRecord? = nil, memory: MemoryInfo, freedByStopping: Int64,
                                measured: [MemoryMeasurement], engineID: String? = nil, streamsWeights: Bool = false) -> FitEstimate {
        let model = EngineMemory.asHeld(model, on: engineID, memoryBytes: memory.totalBytes)
        // llama.cpp keeps a prompt cache beside the model (see LlamaCppAdapter.promptCacheMiB).
        let cache = engineID == "llamacpp" ? Int64(LlamaCppAdapter.promptCacheMiB(totalBytes: memory.totalBytes)) << 20 : 0
        var e = estimate(model: model, contextTokens: contextTokens, options: options, draft: draft, memory: memory,
                         freedByStopping: freedByStopping, streamsWeights: streamsWeights, promptCacheBytes: cache)
        guard draft == nil, !streamsWeights, let engineID,
              let m = measured.filter({ $0.modelID == model.id && $0.engineID == engineID && MemoryMeasurement.plausible($0, totalBytes: memory.totalBytes) })
                .min(by: { abs($0.contextTokens - contextTokens) < abs($1.contextTokens - contextTokens) })
        else { return e }
        let ctx = { (n: Int) in model.contextMemory?.bytes(context: n) ?? Int64(n) * 128 * 1024 }
        // In parts: what the engine itself held, plus the weights as they are counted today.
        let measuredHere = m.workingBytes.map { $0 + e.weightsBytes } ?? m.bytes
        let total = max(e.weightsBytes, measuredHere + ctx(contextTokens) - ctx(m.contextTokens))
        guard total * 2 <= e.totalBytes * 3 else { return e }
        let ram = Int64(memory.totalBytes), budget = e.budgetBytes
        e.overheadBytes = max(0, total - e.weightsBytes - e.contextBytes)
        e.totalBytes = total
        e.overGPULimit = nil
        if !FitEstimate.macCanHold(total, memory) { e.verdict = .tooBig; if FitEstimate.overGPULimit(total, memory) { e.overGPULimit = true } }
        else if total + FitEstimate.roomToSpare <= budget { e.verdict = .fits }
        else if total <= budget + total / 4 { e.verdict = .tight }
        else { e.verdict = .tooBig }
        let gb = { (b: Int64) in ByteFormat.memory(b) }
        let need = "Used \(gb(m.bytes)) when it last ran at \(m.contextTokens / 1024)K context; about \(gb(total)) at this context"
        switch e.verdict {
        case .fits: e.message = "\(need). \(gb(budget)) is free."
        case .tight: e.message = "\(need), but only \(gb(budget)) is free: macOS will compress or swap other apps' memory."
        case .tooBig: e.message = e.overGPULimit == true ? limitMessage(need, memory) : FitEstimate.macCanHold(total, memory)
            ? "\(need), but only \(gb(budget)) is free. Close other apps, choose a shorter context, or a smaller model."
            : "\(need), more than this Mac's \(ByteFormat.macMemory(UInt64(ram))) can hold. Choose a shorter context or a smaller model."
        }
        return e
    }
}
