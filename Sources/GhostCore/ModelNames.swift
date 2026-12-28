import Foundation

/// Short, readable names for models, for lists and pickers. The full file or repository name
/// stays available (`ModelRecord.name`) for tooltips, the model panel and the API.
public enum ModelNames {
    /// "Qwen4-35B-A3B-Fable-5-Coding-Distilled" for "Qwen4-35B-A3B-Fable-5-Coding-Distilled-GGUF-Q4_K_M-merged".
    /// Drops the publisher ("mlx-community/"), the quantization and packaging words the chip shows instead.
    public static func title(_ m: ModelRecord) -> String {
        if m.id == AppleOnDevice.modelID || m.path.hasPrefix("apple://") { return "Apple on-device" }
        return title(name: m.name, quant: m.quant)
    }

    public static func title(name: String, quant: String = "") -> String {
        var s = name
        if let slash = s.lastIndex(of: "/") { s = String(s[s.index(after: slash)...]) }
        // "FLiTo · flito_1step" style names are already readable.
        if s.contains(" · ") { return s }
        var words = s.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
        let q = quant.lowercased()
        func isPackaging(_ w: String) -> Bool {
            let l = w.lowercased()
            if !q.isEmpty, l == q || l == q.replacingOccurrences(of: "-", with: "") { return true }
            if ["gguf", "mlx", "executorch", "ud", "merged", "imatrix", "i1"].contains(l) { return true }
            if looksLikeQuant(w) { return true }
            if l.hasSuffix("bit"), Int(l.dropLast(3)) != nil { return true }          // 4bit
            if ["bf16", "fp16", "f16", "fp8", "fp32", "f32", "int4", "int8"].contains(l) { return true }
            return false
        }
        // Trim packaging words from the end only, so names such as "Q4-Chat" keep their meaning.
        while words.count > 1, let last = words.last, isPackaging(last) { words.removeLast() }
        // "Name-GGUF_Q4_K_M" glues the packaging with an underscore.
        if let last = words.last, let us = last.firstIndex(of: "_"), isPackaging(String(last[..<us])) || isPackaging(String(last[last.index(after: us)...])) {
            let head = String(last[..<us])
            if isPackaging(head) { words.removeLast() } else { words[words.count - 1] = head }
            while words.count > 1, let l = words.last, isPackaging(l) { words.removeLast() }
        }
        let out = words.joined(separator: "-")
        return out.isEmpty ? s : out
    }

    /// A quantization label such as "Q4_K_M", "IQ4_NL", "Q4_K" or PrismML's "PTQ1_S".
    static func looksLikeQuant(_ w: String) -> Bool {
        let u = w.uppercased()
        if Quant.known.contains(u) { return true }
        return u.range(of: #"^(I?Q\d|PTQ\d|PQ\d)(_[A-Z0-9]+)*$"#, options: .regularExpression) != nil
    }

    /// The quantization label the name carries when the record has none ("PTQ1_S").
    static func quantInName(_ name: String) -> String {
        let base = name.split(separator: "/").last.map(String.init) ?? name
        for w in base.split(separator: "-").reversed() where looksLikeQuant(String(w)) { return String(w) }
        return Quant.guess(base)
    }

    /// The short facts beside a title: "Q4_K_M · merged", "4-bit", "Built into macOS".
    public static func chip(_ m: ModelRecord) -> String {
        if m.id == AppleOnDevice.modelID || m.path.hasPrefix("apple://") { return "Built into macOS" }
        if m.isServed { return "on \(m.source)" }
        var parts: [String] = []
        let q = m.quant.isEmpty ? quantInName(m.name) : m.quant
        if !q.isEmpty { parts.append(q) }
        let lower = m.name.lowercased()
        if lower.hasSuffix("-merged") || lower.contains("-merged-") { parts.append("merged") }
        if lower.contains("executorch") { parts.append("ExecuTorch") }
        return parts.joined(separator: " · ")
    }

    /// Title and chip on one line, for pickers that hold a single string.
    public static func line(_ m: ModelRecord) -> String {
        let c = chip(m)
        return c.isEmpty ? title(m) : "\(title(m)) · \(c)"
    }

    /// Size for lists: "Built into macOS" rather than "0 MB" for a model with no files.
    public static func size(_ m: ModelRecord) -> String {
        m.sizeBytes <= 0 ? "—" : ByteFormat.disk(m.sizeBytes)
    }
}

extension ModelRecord {
    /// A file that only helps another model run (vision projector, draft, engram table or other
    /// component): the Models list tucks these under their model instead of listing them as peers.
    public var isPart: Bool { kind == .component || kind == .draft }

    /// What this model brings in with it, for a list's second line: "vision · draft · engram table".
    public var usesSummary: String {
        var out: [String] = []
        if companions.visionProjector != nil { out.append("vision") }
        if !companions.draftIDs.isEmpty { out.append("draft") }
        if companions.engram != nil { out.append("engram table") }
        return out.joined(separator: " · ")
    }

    /// Where the file came from, in words: "LM Studio", "Hugging Face", "Ollama", "Your folder".
    public var sourceLabel: String {
        if path.hasPrefix("apple://") { return "Built into macOS" }
        if isServed { return "Your server" }
        switch sourceKind {
        case .lmstudio: return "LM Studio"
        case .huggingface: return "Hugging Face"
        case .ollama: return "Ollama"
        case .comfyui: return "ComfyUI"
        case .local: return "Your folder"
        }
    }

    /// The line under a model's name: who published it, for one Ghost State downloaded (kept as publisher/model/file
    /// in its models folder, or known by its page on Hugging Face), else where the file came from.
    public func publisherLabel(downloads: String = GhostPaths.modelsDirectory) -> String {
        guard sourceKind == .local else { return sourceLabel }
        for (text, root) in [(source, "https://huggingface.co/"), (path, downloads + "/")] where text.hasPrefix(root) {
            let parts = text.dropFirst(root.count).split(separator: "/")
            if parts.count >= 2, let owner = parts.first { return String(owner) }
        }
        return sourceLabel
    }
}

/// Plain words for a quantization, for people who don't read "IQ3_XXS" (UX D3).
public enum QuantTier {
    /// "Smallest", "Small", "Balanced", "High quality" or "Best quality"; "" when the label says nothing.
    public static func label(_ quant: String) -> String {
        let u = quant.uppercased()
        guard let bits = bits(u) else { return "" }
        switch bits {
        case ..<2.5: return "Smallest"
        case ..<3.5: return "Small"
        case ..<4.5: return "Balanced"
        case ..<7: return "High quality"
        default: return "Best quality"
        }
    }

    /// Roughly how many bits a weight takes, read from the label.
    static func bits(_ u: String) -> Double? {
        if u.contains("BF16") || u.contains("F16") || u.contains("F32") { return 16 }
        if u.contains("FP8") || u.contains("Q8") || u.contains("INT8") || u.contains("8-BIT") || u.contains("8BIT") { return 8 }
        if u.contains("FP4") || u.contains("INT4") { return 4 }
        if let r = u.range(of: #"(\d+)\s*-?\s*BIT"#, options: .regularExpression) {
            return Double(u[r].filter(\.isNumber))
        }
        // Q4_K_M, IQ3_XXS, UD-Q2_K_XL, PTQ1_S: the digit after the Q.
        if let r = u.range(of: #"Q(\d)"#, options: .regularExpression) {
            return Double(u[r].dropFirst())
        }
        return nil
    }
}
