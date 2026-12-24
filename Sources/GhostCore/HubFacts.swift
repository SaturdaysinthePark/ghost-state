import Foundation

/// What Discover can tell about a repository from its name and tags alone, before listing its
/// files: size in parameters, what it is good at, who published it, and a rough memory need.
public struct HubFacts: Codable, Sendable, Hashable {
    public enum Capability: String, Codable, Sendable, CaseIterable { case coding, vision, reasoning, embedding, tools, images }

    /// Total parameters, in billions (for mixture-of-experts models, all experts).
    public var billions: Double?
    /// Active parameters per token for mixture-of-experts models ("A3B" → 3).
    public var activeBillions: Double?
    public var capabilities: [Capability]
    public var publisher: String
    /// The download's size where Hugging Face's list says it (HubModel.listedBytes); else about what the usual
    /// Q4_K_M download takes, from the parameter count.
    public var typicalBytes: Int64?

    public init(model: HubModel) {
        let id = model.id
        let parts = id.split(separator: "/")
        publisher = parts.count > 1 ? String(parts[0]) : ""
        let name = String(parts.last ?? Substring(id))
        let (total, active) = Self.parameters(in: name)
        // The file Hugging Face describes may be a small helper beside the model (a picture reader, a steering file):
        // its count is used only when it agrees with the name, or, where the name gives none, when it is 1B or more.
        // (In steps, with their types said: Xcode 16 gives up on it as one expression.)
        var counted: Double?
        if let n = model.parameterCount {
            let b = Double(n) / 1e9
            let agrees: Bool
            if let total { agrees = b > total * 0.6 && b < total * 1.6 } else { agrees = b >= 1 }
            if agrees { counted = b }
        }
        var rounded: Double?
        if let c = counted {
            let r: Double = c >= 10 ? c.rounded() : (c * 10).rounded() / 10
            if r > 0 { rounded = r }
        }
        billions = total ?? rounded
        activeBillions = active
        typicalBytes = model.listedBytes ?? (counted ?? total).map { (b: Double) -> Int64 in Int64(b * 1e9 * 4.85 / 8) }   // Q4_K_M averages about 4.85 bits a weight
        let lower = (name + " " + (model.tags ?? []).joined(separator: " ") + " " + (model.pipelineTag ?? "")).lowercased()
        var caps: [Capability] = []
        if ["coder", "code", "devstral", "codestral", "starcoder", "swe"].contains(where: lower.contains) { caps.append(.coding) }
        if ["image-text-to-text", "vision", "-vl", "vl-", "llava", "pixtral", "gemma-3", "gemma3", "multimodal"].contains(where: lower.contains) { caps.append(.vision) }
        if ["reasoning", "thinking", "-r1", "r1-", "qwq", "magistral", "deepseek-r"].contains(where: lower.contains) { caps.append(.reasoning) }
        if ["embedding", "feature-extraction", "sentence-similarity", "embed"].contains(where: lower.contains) { caps.append(.embedding) }
        if ["tool", "function-calling", "agent"].contains(where: lower.contains) { caps.append(.tools) }
        capabilities = model.isImage ? [.images] : caps
    }

    /// "Qwen3-30B-A3B" → (30, 3); "gemma-3-270m" → (0.27, nil); "Llama-3.1-8B" → (8, nil).
    public static func parameters(in name: String) -> (Double?, Double?) {
        let s = name.replacingOccurrences(of: "_", with: "-")
        var total: Double?, active: Double?
        let pattern = try! NSRegularExpression(pattern: #"(?i)(?<![a-z0-9.])(a)?(\d+(?:\.\d+)?)\s?([bm])(?![a-z])"#)
        for m in pattern.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let numR = Range(m.range(at: 2), in: s), let unitR = Range(m.range(at: 3), in: s), let n = Double(s[numR]) else { continue }
            let value = s[unitR].lowercased() == "m" ? n / 1000 : n
            if m.range(at: 1).location != NSNotFound { active = value }
            else if total == nil || value > total! { total = value }
        }
        // "8x7B": experts times size.
        if let r = s.range(of: #"(?i)(\d+)x(\d+(?:\.\d+)?)b"#, options: .regularExpression) {
            let bits = s[r].lowercased().dropLast().split(separator: "x")
            if bits.count == 2, let a = Double(bits[0]), let b = Double(bits[1]) { total = a * b }
        }
        return (total, active)
    }

    /// Whether a typical (Q4) download can run on a Mac with `memoryBytes` in all, by the same
    /// rule Discover's card uses for each download.
    public func likelyFits(_ memory: MemoryInfo) -> Bool? {
        guard let b = typicalBytes else { return nil }
        return FitEstimate.macCanHold(FitEstimate.roughNeed(fileBytes: b), memory)
    }
}

/// How Discover sorts search results.
public enum HubSort: String, Codable, Sendable, CaseIterable {
    case downloads, trending, likes, updated, created
    var apiValue: String {
        switch self { case .downloads: "downloads"; case .trending: "trendingScore"; case .likes: "likes"; case .updated: "lastModified"; case .created: "createdAt" }
    }
    /// How Discover names it.
    public var title: String {
        switch self { case .downloads: "Most downloaded"; case .trending: "Trending"; case .likes: "Most liked"
        case .updated: "Recently updated"; case .created: "Newest" }
    }
}

extension Hub {
    /// The first paragraph or two of a repository's README, without its metadata block, images,
    /// badges or HTML. Empty when there is none.
    public static func readmeSummary(repo: String, base: URL = defaultBase, maxLength: Int = 600) async -> String {
        guard let data = try? await get(base.appendingPathComponent("\(repo)/raw/main/README.md")) else { return "" }
        return summary(of: String(decoding: data, as: UTF8.self), maxLength: maxLength)
    }

    public static func summary(of markdown: String, maxLength: Int = 600) -> String {
        var text = markdown
        if text.hasPrefix("---"), let end = text.range(of: "\n---", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex) {
            text = String(text[end.upperBound...])
        }
        // HTML comments (often TODO notes) and tags never belong in a summary. List items are left
        // out, as Markdown lists are (they are links and promotions more often than description);
        // a paragraph's end is a paragraph break.
        text = text.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)<li\b[\s\S]*?</li>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)</p>|<br\s*/?>"#, with: "\n\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        // Code blocks (install commands) are instructions, not a description.
        text = text.replacingOccurrences(of: #"```[\s\S]*?```"#, with: "", options: .regularExpression)
        var paragraphs: [String] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("#") && !$0.hasPrefix("<") && !$0.hasPrefix("![") && !$0.hasPrefix("[![") && !$0.hasPrefix("|")
                    && !$0.hasPrefix("```") && !$0.hasPrefix(">") && !$0.isEmpty && !$0.hasPrefix("- ") && !$0.hasPrefix("* ") }
            var p = lines.joined(separator: " ")
            // Mostly links ("v6 — current GGUFs · v1.8 — original GGUFs · Compare"): navigation.
            let linked = p.matches(of: /\[([^\]]+)\]\([^)]*\)/).reduce(0) { $0 + $1.output.1.count }
            p = p.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            if linked * 2 > p.count { continue }
            // Sales copy for a hosted API is not a description of the model.
            if p.range(of: "via api", options: .caseInsensitive) != nil { continue }
            p = p.replacingOccurrences(of: #"[*_`]{1,3}"#, with: "", options: .regularExpression)
            p = p.trimmingCharacters(in: .whitespaces)
            // Rows of links ("Paper · Project page · Code") are navigation, not a description: a
            // paragraph needs a sentence of real words.
            let words = p.split(whereSeparator: { $0 == " " || $0 == "·" || $0 == "|" }).filter { $0.count > 1 }
            if p.count > 40, words.count >= 8 { paragraphs.append(p) }
            if paragraphs.joined(separator: " ").count > maxLength || paragraphs.count == 2 { break }
        }
        let joined = paragraphs.joined(separator: "\n\n")
        return joined.count > maxLength ? String(joined.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…" : joined
    }

    /// The choice to suggest: Q4_K_M when it fits comfortably, otherwise the largest that fits
    /// comfortably, otherwise the smallest that fits at all.
    /// Q4_K_M when it fits with the memory free now, else the largest quantization that does;
    /// failing that, the same among those that fit once other apps are closed. Never one too big.
    public static func recommended(_ choices: [HubChoice]) -> String? {
        for verdict in [FitEstimate.Verdict.fits, .tight] {
            let ok = choices.filter { $0.fit.verdict == verdict && $0.unsupported == nil }
            // The maker's own small format, when its engine is here: the model as it was made. The ordinary
            // files beside it are unpacked copies, bigger and no better.
            if let own = ok.filter({ $0.onlyEngine != nil && $0.needsEngine == nil }).max(by: { $0.variant.totalBytes < $1.variant.totalBytes }) { return own.variant.name }
            if let q4 = ok.first(where: { $0.variant.quant.uppercased() == "Q4_K_M" }) { return q4.variant.name }
            // Avoid the full-precision copies when a quantized one fits.
            let quantized = ok.filter { !["BF16", "F16", "F32"].contains($0.variant.quant.uppercased()) }
            if let best = (quantized.isEmpty ? ok : quantized).max(by: { $0.variant.totalBytes < $1.variant.totalBytes }) { return best.variant.name }
        }
        return nil
    }
}
