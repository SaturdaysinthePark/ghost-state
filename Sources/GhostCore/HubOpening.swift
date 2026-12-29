import Foundation

/// One row of Discover's opening sections: a model, shown through its best-known copy, with how
/// many copies of it (quantizations and repacks of the same base model) are trending.
public struct HubPick: Identifiable, Sendable, Hashable {
    public var model: HubModel
    /// Copies of the same base model in this format among the trending rows, this one included.
    public var versions: Int
    /// The model they are all made from ("Qwen/Qwen4-35B-A3B"), when the repositories say.
    public var baseModel: String?
    public var id: String { model.id }
    public init(model: HubModel, versions: Int = 1, baseModel: String? = nil) {
        self.model = model; self.versions = versions; self.baseModel = baseModel
    }
}

/// What Discover opens on. Trending lists are mostly one popular model repacked many times, some
/// of them by accounts nobody knows, with little use: show each model once, through a copy from
/// its own lab or a well-known quantizer, and leave out what almost nobody has downloaded.
public enum HubOpening {
    /// Labs that publish their own weights, and long-standing quantizers. A tiebreak only.
    public static let knownPublishers: Set<String> = [
        "qwen", "google", "meta-llama", "mistralai", "microsoft", "deepseek-ai", "openai", "nvidia", "ibm-granite",
        "allenai", "huggingfacetb", "apple", "unsloth", "bartowski", "lmstudio-community", "mlx-community", "ggml-org",
        "mradermacher",
    ]
    /// Below this, a repository is left out of the opening sections (search still finds it).
    public static let minimumDownloads = 1_000

    /// The model a repository was quantized from, by its `base_model:quantized:` tag, or its plain
    /// `base_model:` tag. A fine-tune is a model of its own, so it is not grouped with its base.
    public static func baseModel(of m: HubModel) -> String? {
        let tags = m.tags ?? []
        if let q = tags.first(where: { $0.hasPrefix("base_model:quantized:") }) { return String(q.dropFirst("base_model:quantized:".count)) }
        if tags.contains(where: { $0.hasPrefix("base_model:finetune:") || $0.hasPrefix("base_model:merge:") || $0.hasPrefix("base_model:adapter:") }) {
            return nil
        }
        return tags.first { $0.hasPrefix("base_model:") && !$0.dropFirst("base_model:".count).contains(":") }
            .map { String($0.dropFirst("base_model:".count)) }
    }

    /// Repacks with safety training removed. Not hidden, but never the face of a model or the
    /// first thing Discover opens.
    public static func isUncensored(_ id: String) -> Bool {
        let n = id.lowercased()
        return ["uncensored", "abliterated", "obliterat", "heretic"].contains(where: n.contains)
    }

    static func publisher(_ id: String) -> String { String(id.split(separator: "/").first ?? "").lowercased() }

    /// From its own lab (the base model's owner) or a known quantizer.
    public static func isKnown(_ m: HubModel, base: String?) -> Bool {
        let p = publisher(m.id)
        return knownPublishers.contains(p) || base.map { publisher($0) == p } == true
    }

    /// `models` in their order, one row per base model and format, each shown through its
    /// best-known copy: its lab's or a known quantizer's, then not an uncensored repack, then the
    /// most downloaded. Repositories under `minimumDownloads` are left out.
    public static func picks(_ models: [HubModel]) -> [HubPick] {
        let kept = models.filter { ($0.downloads ?? 0) >= minimumDownloads }
        let byID = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // A repack of another quantizer's repository (SC117's of unsloth's) belongs with that one's base.
        func root(_ m: HubModel) -> String? {
            guard let b = baseModel(of: m) else { return nil }
            return byID[b].flatMap { baseModel(of: $0) } ?? b
        }
        func key(_ m: HubModel) -> String {
            (m.runnable == .mlx ? "mlx:" : m.runnable == .muse ? "muse:" : m.runnable == .mflux ? "mflux:" : m.runnable == .whisper ? "whisper:" : "gguf:") + (root(m) ?? m.id).lowercased()
        }
        var order: [String] = []
        var groups: [String: [HubModel]] = [:]
        for m in kept {
            let k = key(m)
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(m)
        }
        return order.compactMap { k -> HubPick? in
            guard let members = groups[k], let first = members.first else { return nil }
            let base = root(first)
            let face = members.max { a, b in
                let ra = (isKnown(a, base: base) ? 1 : 0, isUncensored(a.id) ? 0 : 1, a.downloads ?? 0)
                let rb = (isKnown(b, base: base) ? 1 : 0, isUncensored(b.id) ? 0 : 1, b.downloads ?? 0)
                return ra < rb
            } ?? first
            return HubPick(model: face, versions: members.count, baseModel: base)
        }
    }

    /// The row Discover selects when it opens: the first that is not an uncensored repack.
    public static func firstChoice(_ picks: [HubPick]) -> String? {
        picks.first { !isUncensored($0.model.id) }?.id
    }
}
