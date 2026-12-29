import Foundation

/// What a repository's download really takes, added up from Hugging Face's own file sizes: Discover's list
/// shows it for every model, where the search answer has no sizes.
public struct HubSize: Codable, Sendable, Hashable {
    /// The version suggested for this Mac, the one the model's panel opens on; the smallest when none fits.
    public var name: String
    public var bytes: Int64
    public var smallest: Int64
    public var largest: Int64
    public var count: Int
    /// Whether any version fits this Mac, and fits in what is free now.
    public var fits: Bool
    public var fitsNow: Bool
    /// False when no version can run here, as far as the file names tell.
    public var runs: Bool
    /// The engines that alone run some version, and whether any version is ordinary.
    public var only: [String]
    public var ordinary: Bool

    public init?(_ choices: [HubChoice]) {
        let sizes = choices.map(\.variant.totalBytes).filter { $0 > 0 }
        guard let low = sizes.min(), let high = sizes.max() else { return nil }
        let best = Hub.recommended(choices)
        guard let pick = choices.first(where: { $0.variant.name == best }) ?? choices.first(where: { $0.variant.totalBytes == low }) else { return nil }
        name = pick.variant.label; bytes = pick.variant.totalBytes; smallest = low; largest = high; count = choices.count
        let usable = choices.filter { $0.unsupported == nil }
        fits = usable.contains { $0.fit.verdict != .tooBig }; fitsNow = usable.contains { $0.fit.verdict == .fits }; runs = !usable.isEmpty
        only = Array(Set(usable.compactMap(\.onlyEngine))).sorted(); ordinary = usable.contains { $0.onlyEngine == nil }
    }
}

public extension Hub {
    /// Every weight file of a repository nothing here runs, as one download, so its real size can be shown.
    static func whole(_ files: [HubFile], repo: String) -> [HubVariant] {
        let weights = files.filter { f in [".safetensors", ".st", ".bin", ".pt", ".pth", ".gguf", ".onnx", ".npz"].contains { f.path.lowercased().hasSuffix($0) } }
        return weights.isEmpty ? [] : [HubVariant(name: repo, quant: "", files: weights, format: wholeFormat)]
    }
    static let wholeFormat = "other"
}

/// Looks sizes up one repository at a time (Hugging Face has no way to ask for many) and remembers them.
/// Hugging Face allows 500 requests in 5 minutes without signing in; this keeps to 300, so searching and
/// downloading still work.
public actor HubSizesReader {
    private let base: URL
    private var known: [String: (at: Date, variants: [HubVariant])] = [:]
    private var asked: [Date] = []
    private var pausedUntil = Date.distantPast
    private let budget: Int
    public init(base: URL, budget: Int = 300) { self.base = base; self.budget = budget }

    /// The versions of each of `repos` that could be read; the others are left out, to be asked again later.
    public func variants(of repos: [String]) async -> [String: [HubVariant]] {
        let now = Date()
        var out: [String: [HubVariant]] = [:], missing: [String] = []
        for r in Set(repos) {
            if let k = known[r], now.timeIntervalSince(k.at) < 6 * 3600 { out[r] = k.variants } else { missing.append(r) }
        }
        asked.removeAll { now.timeIntervalSince($0) > 300 }
        guard now > pausedUntil else { return out }
        let going = missing.sorted().prefix(max(0, budget - asked.count)), base = base
        asked += going.map { _ in now }
        await withTaskGroup(of: (String, [HubVariant]?, Bool).self) { group in
            var waiting = going.makeIterator()
            func next() {
                guard let r = waiting.next() else { return }
                group.addTask {
                    do {
                        let files = try await Hub.files(repo: r, base: base), v = Hub.variants(from: files, repo: r)
                        return (r, v.isEmpty ? Hub.whole(files, repo: r) : v, false)
                    }
                    catch HubError.http(429, _) { return (r, nil, true) }
                    catch { return (r, nil, false) }
                }
            }
            for _ in 0..<8 { next() }
            for await (r, v, tooMany) in group {
                if tooMany { pausedUntil = Date().addingTimeInterval(300); continue }   // no more are asked for
                if let v { known[r] = (now, v); out[r] = v }
                if pausedUntil < now { next() }
            }
        }
        return out
    }
}
