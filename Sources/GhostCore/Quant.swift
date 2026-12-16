import Foundation

/// Recognises quantization labels in model file and repository names.
public enum Quant {
    /// Known labels. Matching is whole-token and the longest label wins,
    /// so "Q4_K_M" beats "Q4_K" and "BF16" is never reported as "F16".
    public static let known: [String] = [
        "IQ1_S", "IQ1_M", "IQ2_XXS", "IQ2_XS", "IQ2_S", "IQ2_M",
        "IQ3_XXS", "IQ3_XS", "IQ3_S", "IQ3_M", "IQ4_NL", "IQ4_XS",
        "Q2_K", "Q2_K_XL", "Q3_K_S", "Q3_K_M", "Q3_K_L", "Q3_K_XL",
        "Q4_0", "Q4_1", "Q4_K_S", "Q4_K_M", "Q4_K_XL",
        "Q5_0", "Q5_1", "Q5_K_S", "Q5_K_M", "Q5_K_XL",
        "Q6_K", "Q6_K_XL", "Q8_0", "Q8_K_XL",
        "BF16", "F16", "F32", "FP8", "NVFP4", "MXFP4",
    ]

    private static let labelBytes: [[UInt8]] = known.map { Array($0.utf8) }
    private static let bitPattern = try! NSRegularExpression(pattern: #"(\d+)\s*[-_]?\s*bit"#, options: [.caseInsensitive])

    /// The quantization label in `name`, a normalised "<n>-bit" form, or "" when none is present.
    public static func guess(_ name: String) -> String {
        guard !name.isEmpty else { return "" }
        let upper = Array(name.uppercased().utf8)
        var best = ""
        for (index, label) in labelBytes.enumerated() where label.count > best.utf8.count {
            if containsToken(upper, label) { best = known[index] }
        }
        if !best.isEmpty { return best }
        let range = NSRange(name.startIndex..., in: name)
        if let m = bitPattern.firstMatch(in: name, range: range), let r = Range(m.range(at: 1), in: name) {
            return name[r] + "-bit"
        }
        return ""
    }

    private static func isAlnum(_ b: UInt8) -> Bool {
        (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
    }

    private static func containsToken(_ hay: [UInt8], _ needle: [UInt8]) -> Bool {
        guard needle.count <= hay.count else { return false }
        var i = 0
        while i + needle.count <= hay.count {
            if hay[i] == needle[0], Array(hay[i..<(i + needle.count)]) == needle {
                let beforeOK = i == 0 || !isAlnum(hay[i - 1])
                let end = i + needle.count
                let afterOK = end >= hay.count || !isAlnum(hay[end])
                if beforeOK && afterOK { return true }
            }
            i += 1
        }
        return false
    }
}
