import Foundation

/// The family a repository's model belongs to ("Qwen3.8", "Gemma 4", "Muse Glimmer 1.5"), for a table to sort by.
/// From the model it says it was made from when it says so, as a repack's own name can be anything; else from its name.
public enum ModelFamily {
    public static func of(_ m: HubModel) -> String {
        let own = m.id.split(separator: "/").last.map(String.init) ?? m.id
        let bases = (m.tags ?? []).filter { $0.hasPrefix("base_model:") }.compactMap { $0.split(separator: "/").last.map(String.init) }
        // A name that says its family outright, in either place, beats guessing at words.
        for name in bases + [own] { if let f = known(name) { return f } }
        return guess(bases.first ?? own)
    }

    /// Families as they are written in names (separators as spaces), how to show them, and what goes before the version.
    private static let families: [(name: String, title: String, gap: String)] = [
        ("qwen", "Qwen", ""), ("qwq", "QwQ", " "), ("gemma", "Gemma", " "), ("codellama", "Code Llama", " "), ("llama", "Llama", " "),
        ("muse glimmer", "Muse Glimmer", " "), ("deepseek", "DeepSeek", " "), ("nemochonk", "NemoChonk", " "), ("nemotron", "Nemotron", " "),
        ("mixtral", "Mixtral", " "), ("ministral", "Ministral", " "), ("mistral", "Mistral", " "), ("magistral", "Magistral", " "),
        ("devstral", "Devstral", " "), ("codestral", "Codestral", " "), ("voxtral", "Voxtral", " "), ("pixtral", "Pixtral", " "),
        ("gpt oss", "gpt-oss", " "), ("glm", "GLM", " "), ("mimo", "MiMo", " "), ("minimax", "MiniMax", " "), ("kimi", "Kimi", " "),
        ("lfm", "LFM", ""), ("granite", "Granite", " "), ("phi", "Phi", " "), ("ornith", "Ornith", " "), ("inkling", "Inkling", " "),
        ("smollm", "SmolLM", ""), ("olmo", "OLMo", " "), ("command", "Command", " "), ("whisper", "Whisper", " "), ("parakeet", "Parakeet", " "),
        ("kokoro", "Kokoro", " "), ("flux", "FLUX", " "), ("z image", "Z-Image", " "), ("ideogram", "Ideogram", " "), ("wan", "Wan", " "),
    ]

    /// A known family anywhere in a name, the first one named, with its version: "Huihui-Qwen3.6-27B" is Qwen3.6.
    static func known(_ name: String) -> String? {
        let s = name.lowercased().replacingOccurrences(of: "[-_ ]+", with: " ", options: .regularExpression)
        var best: (at: String.Index, title: String)?
        for f in families {
            // The version follows at once; "27b" and "2507" are a size and a date, not versions.
            let pattern = "(?<![a-z])" + f.name + "(?![a-z]) ?(v?[0-9]{1,2}(?:\\.[0-9]{1,2})?(?![0-9]|\\.[0-9]|x[0-9]|[bm](?![a-z])))?"
            guard let r = s.range(of: pattern, options: .regularExpression), best.map({ r.lowerBound < $0.at }) ?? true else { continue }
            let version = s[r].dropFirst(f.name.count).trimmingCharacters(in: .whitespaces)
            best = (r.lowerBound, version.isEmpty ? f.title : f.title + f.gap + version.uppercased())
        }
        return best?.title
    }

    /// Any other name: its words up to its size, format or version (which is kept), three at most.
    static func guess(_ name: String) -> String {
        let stop: Set<String> = ["gguf", "mlx", "instruct", "it", "chat", "base", "preview", "uncensored", "abliterated", "heretic", "bf16", "fp16", "fp8", "mtp"]
        var words: [String] = []
        for w in name.split(whereSeparator: { "-_ ".contains($0) }).map(String.init) {
            let l = w.lowercased()
            if stop.contains(l) || l.range(of: "^([ae]?[0-9.]+[bm]|[0-9]+bit|i?q[0-9].*)$", options: .regularExpression) != nil { break }
            words.append(w)
            if words.count == 3 || (words.count > 1 && l.range(of: "^v?[0-9]+(\\.[0-9]+)?$", options: .regularExpression) != nil) { break }
        }
        return words.isEmpty ? name : words.joined(separator: " ")
    }
}
