import Foundation

/// A model Ghost State suggests to someone who has none.
public struct StarterModel: Sendable, Hashable, Identifiable {
    public var title: String
    public var about: String
    public var repo: String
    /// The choice in the repository, as Discover names it.
    public var variant: String
    /// Everything it downloads: the model and the part that reads pictures.
    public var bytes: Int64
    /// The smallest Mac it is the first suggestion for.
    public var macGB: Int
    public var id: String { variant }

    /// Smallest first.
    public static let all = [
        StarterModel(title: "Qwen3.5 2B", about: "Quick, simple answers", repo: "unsloth/Qwen3.5-2B-GGUF", variant: "Qwen3.5-2B-Q4_K_M", bytes: 1_949_063_104, macGB: 0),
        StarterModel(title: "Qwen3.5 4B", about: "Writing, questions and light coding", repo: "unsloth/Qwen3.5-4B-GGUF", variant: "Qwen3.5-4B-Q4_K_M", bytes: 3_413_361_504, macGB: 16),
        StarterModel(title: "Qwen3.5 9B", about: "Better answers, and coding", repo: "unsloth/Qwen3.5-9B-GGUF", variant: "Qwen3.5-9B-Q4_K_M", bytes: 6_598_688_544, macGB: 24),
        StarterModel(title: "Gemma 4 26B", about: "The most capable of these", repo: "unsloth/gemma-4-26B-A4B-it-GGUF", variant: "gemma-4-26B-A4B-it-UD-Q4_K_M", bytes: 18_140_600_512, macGB: 48)
    ]

    /// About what it holds in memory while it runs.
    public var memoryBytes: Int64 { FitEstimate.roughNeed(fileBytes: bytes) }
    public func fits(_ memory: MemoryInfo) -> Bool { FitEstimate.fitsNow(fileBytes: bytes, availableBytes: Int64(memory.availableBytes)) }

    /// The one for this Mac, or the largest under it that fits in what is free now, and one smaller to choose instead.
    /// `freeDisk` nil: not known.
    public static func suggest(memory: MemoryInfo, freeDisk: Int64?) -> (first: StarterModel, other: StarterModel?) {
        let gb = Int((Double(memory.totalBytes) / 1_073_741_824).rounded())
        let forMac = all.lastIndex { $0.macGB <= gb } ?? 0
        let room = { (s: StarterModel) in freeDisk.map { $0 > s.bytes + 5_000_000_000 } ?? true }
        let i = (0...forMac).last { all[$0].fits(memory) && room(all[$0]) } ?? 0
        return (all[i], i > 0 ? all[i - 1] : nil)
    }
}

/// What the first run found on this Mac, and the one step that makes the most sense from there.
public struct FirstRun: Sendable {
    public enum Step: Sendable, Hashable {
        /// A model here is ready to go; `other` is a smaller one.
        case start(ModelRecord, other: ModelRecord?)
        /// A model is here, but nothing to run it with: this engine first.
        case installEngine(String, then: ModelRecord, other: ModelRecord?)
        /// Nothing here to start with: get one, and this engine first when it is missing.
        case download(StarterModel, other: StarterModel?, engine: String?)
    }
    public var step: Step
    /// Models with files of their own.
    public var modelCount: Int
    public var hasHomebrew: Bool

    /// In order: a model that fits and can run now, one that only lacks its engine, then a download.
    /// `engineFor` names the engine Ghost State could install to run a model that has none.
    public static func plan(models: [ModelRecord], hasLlamaCpp: Bool, hasHomebrew: Bool, memory: MemoryInfo, freeDisk: Int64?,
                            fits: (ModelRecord) -> Bool, engineFor: (ModelRecord) -> String?) -> FirstRun {
        let files = models.filter { !$0.path.hasPrefix("apple://") }
        var seen = Set<String>()
        // Largest first: the best answers this Mac can give right now. One copy of each model.
        let fitting = files.filter { $0.kind == .text && $0.sizeBytes > 0 && fits($0) }.sorted { ($0.sizeBytes, $1.name) > ($1.sizeBytes, $0.name) }
        func distinct(_ list: [ModelRecord]) -> (ModelRecord, ModelRecord?)? {
            seen = []
            let one = list.filter { seen.insert(ModelNames.title($0).lowercased()).inserted }
            return one.first.map { ($0, one.count > 1 ? one.last : nil) }
        }
        let step: Step
        if let (best, small) = distinct(fitting.filter { !$0.engines.isEmpty }) {
            step = .start(best, other: small)
        } else if let best = distinct(fitting.filter { engineFor($0) != nil })?.0, let engine = engineFor(best) {
            step = .installEngine(engine, then: best, other: distinct(fitting.filter { engineFor($0) == engine })?.1)
        } else {
            let s = StarterModel.suggest(memory: memory, freeDisk: freeDisk)
            step = .download(s.first, other: s.other, engine: hasLlamaCpp ? nil : "llamacpp")
        }
        return FirstRun(step: step, modelCount: files.count, hasHomebrew: hasHomebrew)
    }

    /// An engine Ghost State can install here for a model nothing on this Mac runs.
    public static func installable(for model: ModelRecord, adapters: [any EngineAdapter], hasHomebrew: Bool, hasUV: Bool) -> String? {
        ["llamacpp", "mlx"].first { id in
            guard let a = adapters.first(where: { $0.id == id }), !a.detect().installed, a.compatibility(with: model).isCompatible else { return false }
            switch a.install?.method {
            case .homebrew?: return hasHomebrew
            case .uvTool?: return hasUV
            case .release?: return true
            default: return false
            }
        }
    }
}
