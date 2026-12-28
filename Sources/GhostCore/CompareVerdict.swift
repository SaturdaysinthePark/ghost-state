import Foundation

/// One side of a comparison in numbers, for its verdict.
public struct CompareFigures: Sendable {
    public var name: String
    public var tokensPerSecond: Double?
    public var firstToken: Double?
    public var cutOff = false
    public var memoryBytes: UInt64?
    /// Rounds of several requests at once; empty when only one was sent.
    public var levels: [LoadLevel] = []
    /// Coding tests: how many it passed, and how long they all took.
    public var passed: Int?
    public var testSeconds: Double?
    public init(name: String) { self.name = name }
}

/// How two sides came out, in a sentence: who did better, by how much, and what the other does better.
public struct CompareVerdict: Sendable, Hashable {
    /// 0 for the left side, 1 for the right, nil when there is nothing in it.
    public var winner: Int?
    /// The sentence in three parts; the middle one stands out.
    public var lead = ""
    public var emphasis = ""
    public var tail = ""
    public var note = ""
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
        var v = CompareVerdict(), good: [String] = [], also: [String] = []
        v.difference = max(x, y) / min(x, y)
        let w = x >= y ? 0 : 1, l = 1 - w
        if v.difference < same {
            v.lead = "\(s[0].name) and \(s[1].name) are "; v.emphasis = "about equally fast"; v.short = "About the same"
        } else {
            v.winner = w
            v.lead = "\(s[w].name) answered "; v.emphasis = "\(times(v.difference)) as fast"; v.figure = times(v.difference); v.short = "\(s[w].name) \(v.figure)"
            if let mine = s[w].firstToken, let other = s[l].firstToken {
                if other < mine * 0.8, mine - other >= 0.1 { good.append("starts answering sooner") }
                if mine < other * 0.8, other - mine >= 0.1 { also.append("starts answering sooner") }
            }
        }
        v.note = note(s, winner: v.winner, good: good, also: also, warnings: s.filter(\.cutOff).map { "\($0.name)’s answer was cut off at its length limit." })
        return v
    }

    private static func ofSeveral(_ s: [CompareFigures]) -> CompareVerdict? {
        func total(_ f: CompareFigures, _ n: Int) -> Double? {
            f.levels.last { $0.requests == n && $0.failed == 0 && $0.finished == n }?.tokensPerSecond
        }
        let asked = s.flatMap(\.levels).map(\.requests).max() ?? 1
        let both = Set(s.flatMap(\.levels).map(\.requests)).filter { total(s[0], $0) != nil && total(s[1], $0) != nil }.sorted()
        var v = CompareVerdict()
        let whole = [total(s[0], asked) != nil, total(s[1], asked) != nil]
        if whole[0] != whole[1] {
            let w = whole[0] ? 0 : 1
            guard !s[1 - w].levels.isEmpty else { return nil }   // still to run, or never started
            v.winner = w; v.lead = "Only \(s[w].name) "; v.emphasis = "answered all \(asked) requests"; v.tail = " at once"
            v.figure = "finished"; v.short = "Only \(s[w].name)"; v.difference = Double(asked)
            return v
        }
        guard let n = both.last, let x = total(s[0], n), let y = total(s[1], n), x > 0, y > 0 else { return nil }
        v.difference = max(x, y) / min(x, y)
        let w = x >= y ? 0 : 1
        v.tail = n == 1 ? " with 1 request" : " with \(n) requests at once"
        var good: [String] = []
        if v.difference < same {
            v.lead = "\(s[0].name) and \(s[1].name) got "; v.emphasis = "about the same done"; v.short = "About the same"
        } else {
            v.winner = w
            v.lead = "\(s[w].name) got "; v.emphasis = "\(times(v.difference)) as much done"; v.figure = times(v.difference); v.short = "\(s[w].name) \(v.figure)"
            let better = both.filter { (total(s[1 - w], $0) ?? 0) > (total(s[w], $0) ?? 0) * same }
            if !better.isEmpty { good.append("is faster with " + list(better)) }
        }
        let queued = s.compactMap { f in f.levels.last { $0.requests == n }?.queuedAt.map { "\(f.name) answered \($0) at a time, so the others waited their turn." } }
        v.note = note(s, winner: v.winner, good: good, also: [], warnings: queued)
        return v
    }

    private static func ofTests(_ s: [CompareFigures], _ tests: Int) -> CompareVerdict? {
        guard let x = s[0].passed, let y = s[1].passed else { return nil }
        var v = CompareVerdict(), good: [String] = []
        let quick = s.map(\.testSeconds)
        let faster: Int? = quick[0].flatMap { q in quick[1].flatMap { r in q * same < r ? 0 : r * same < q ? 1 : nil } }
        if x == y {
            v.lead = "Both passed "; v.emphasis = "\(x) of \(tests)"; v.tail = " coding tests"; v.short = "\(x) tests each"
            if let f = faster, let q = quick[f], let r = quick[1 - f], q > 0 { v.note = "\(s[f].name) finished them \(times(r / q)) as fast." }
            return v
        }
        let w = x > y ? 0 : 1
        v.winner = w; v.difference = Double(max(x, y) + 1) / Double(min(x, y) + 1)
        v.lead = "\(s[w].name) passed "; v.emphasis = "\(max(x, y)) of \(tests)"; v.tail = " coding tests; \(s[1 - w].name) passed \(min(x, y))"
        v.figure = "\(max(x, y)) to \(min(x, y))"; v.short = "\(s[w].name) \(v.figure)"
        if faster == 1 - w { good.append("finished sooner") }
        v.note = note(s, winner: w, good: good, also: faster == w ? ["finished sooner"] : [], warnings: [])
        return v
    }

    /// What to know besides: anything that went wrong, then what the other side does better, or else what the winner adds.
    private static func note(_ s: [CompareFigures], winner: Int?, good: [String], also: [String], warnings: [String]) -> String {
        var good = good, also = also, alone = ""
        if let x = s[0].memoryBytes, let y = s[1].memoryBytes, x > 0, y > 0 {
            let light = x <= y ? 0 : 1, gap = max(x, y) - min(x, y)
            if Double(max(x, y)) >= Double(min(x, y)) * same, gap >= 100 << 20 {
                let says = "uses \(ByteFormat.memory(gap)) less memory"
                if winner == nil { alone = "\(s[light].name) \(says)." } else if light == winner { also.append(says) } else { good.append(says) }
            }
        }
        var out = warnings
        if let w = winner {
            if !good.isEmpty { out.append("\(s[1 - w].name) \(good.joined(separator: ", and ")).") }
            else if !also.isEmpty { out.append("It also \(also.joined(separator: ", and ")).") }
        } else if !alone.isEmpty { out.append(alone) }
        return out.joined(separator: " ")
    }

    /// "1", "1 or 2", "1, 2 or 4".
    static func list(_ n: [Int]) -> String {
        let t = n.map(String.init)
        return t.count < 2 ? t.joined() : t.dropLast().joined(separator: ", ") + " or " + t[t.count - 1]
    }
}
