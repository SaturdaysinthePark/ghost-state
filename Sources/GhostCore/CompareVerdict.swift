import Foundation

/// One side of a comparison in numbers, for its verdict.
public struct CompareFigures: Sendable {
    public var name: String
    public var tokensPerSecond: Double?
    public var cutOff = false
    /// Rounds of several requests at once; empty when only one was sent.
    public var levels: [LoadLevel] = []
    /// Coding tests: how many it passed.
    public var passed: Int?
    public init(name: String) { self.name = name }
}

/// How two sides came out, in a few words. The figures and charts under it say the rest.
public struct CompareVerdict: Sendable, Hashable {
    /// 0 for the left side, 1 for the right, nil when there is nothing in it.
    public var winner: Int?
    /// The sentence in three parts; the middle one stands out.
    public var lead = ""
    public var emphasis = ""
    public var tail = ""
    /// Only what would make the figures misleading: an answer cut off, requests that queued.
    public var note = ""
    /// Two models were asked, so faster isn't better: nobody is picked out as the winner.
    public var plain = false
    /// For a list: "llama.cpp 1.3×".
    public var short = ""
    /// The figure alone, to stand beside the winner's name: "1.3×".
    public var figure = ""
    /// How far apart they are: 1 is the same, 2 is twice.
    public var difference = 1.0
    public var sentence: String { lead + emphasis + tail }

    /// Under this they are called the same: two runs of one engine differ by about as much.
    static let same = 1.05

    public static func of(_ a: CompareFigures, _ b: CompareFigures, tests: Int = CodingSuite.tasks.count) -> CompareVerdict? {
        if a.passed != nil || b.passed != nil { return ofTests([a, b], tests) }
        return a.levels.isEmpty && b.levels.isEmpty ? ofOne([a, b]) : ofSeveral([a, b])
    }

    static func times(_ r: Double) -> String { r >= 9.95 ? "\(Int(r.rounded()))×" : String(format: "%.1f×", r) }

    private static func ofOne(_ s: [CompareFigures]) -> CompareVerdict? {
        guard let x = s[0].tokensPerSecond, let y = s[1].tokensPerSecond, x > 0, y > 0 else { return nil }
        var v = faster(s, x, y)
        v.note = s.filter(\.cutOff).map { "\($0.name)’s answer was cut off." }.joined(separator: " ")
        return v
    }

    private static func ofSeveral(_ s: [CompareFigures]) -> CompareVerdict? {
        func total(_ f: CompareFigures, _ n: Int) -> Double? {
            f.levels.last { $0.requests == n && $0.failed == 0 && $0.finished == n }?.tokensPerSecond
        }
        let asked = s.flatMap(\.levels).map(\.requests).max() ?? 1
        let whole = [total(s[0], asked) != nil, total(s[1], asked) != nil]
        if whole[0] != whole[1] {
            let w = whole[0] ? 0 : 1
            guard !s[1 - w].levels.isEmpty else { return nil }   // still to run, or never started
            var v = CompareVerdict()
            v.winner = w; v.lead = "Only \(s[w].name) "; v.emphasis = "finished"; v.tail = " all \(asked) requests"
            v.figure = "finished"; v.short = "Only \(s[w].name)"; v.difference = Double(asked)
            return v
        }
        let both = Set(s.flatMap(\.levels).map(\.requests)).filter { total(s[0], $0) != nil && total(s[1], $0) != nil }
        guard let n = both.max(), let x = total(s[0], n), let y = total(s[1], n), x > 0, y > 0 else { return nil }
        var v = faster(s, x, y)
        v.tail = " with \(n) request\(n == 1 ? "" : "s")"
        v.note = s.compactMap { f in f.levels.last { $0.requests == n }?.queuedAt.map { "\(f.name) answered \($0) at a time." } }.joined(separator: " ")
        return v
    }

    private static func faster(_ s: [CompareFigures], _ x: Double, _ y: Double) -> CompareVerdict {
        var v = CompareVerdict()
        v.difference = max(x, y) / min(x, y)
        if v.difference < same {
            v.lead = "\(s[0].name) and \(s[1].name) are "; v.emphasis = "about the same"; v.short = "About the same"
        } else {
            let w = x >= y ? 0 : 1
            v.winner = w; v.lead = "\(s[w].name) is "; v.emphasis = "faster"
            v.figure = times(v.difference); v.short = "\(s[w].name) \(v.figure)"
        }
        return v
    }

    private static func ofTests(_ s: [CompareFigures], _ tests: Int) -> CompareVerdict? {
        guard let x = s[0].passed, let y = s[1].passed else { return nil }
        var v = CompareVerdict()
        if x == y {
            v.lead = "Both passed "; v.emphasis = "\(x) of \(tests)"; v.tail = " tests"; v.short = "\(x) tests each"
            return v
        }
        let w = x > y ? 0 : 1
        v.winner = w; v.difference = Double(max(x, y) + 1) / Double(min(x, y) + 1)
        v.lead = "\(s[w].name) passed "; v.emphasis = "more tests"
        v.figure = "\(max(x, y)) to \(min(x, y))"; v.short = "\(s[w].name) \(v.figure)"
        return v
    }
}
