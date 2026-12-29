import Foundation

/// Gives each model a place in a chart's colours, so that models used around the same time never look alike.
public enum ModelColors {
    /// `days`: the days each model was used, as whole numbers. `order`: who chooses first (the busiest).
    /// Each takes the first of `count` colours that no model used on the same day or the one beside it has;
    /// when all are taken, the one fewest of those have. With few models, everyone differs.
    public static func assign(days: [String: Set<Int>], order: [String], count: Int) -> [String: Int] {
        var out: [String: Int] = [:], taken: [Int] = Array(repeating: 0, count: max(1, count))
        for m in order where out[m] == nil {
            let mine = days[m] ?? [], near = mine.union(mine.map { $0 - 1 }).union(mine.map { $0 + 1 })
            var clashes = Array(repeating: 0, count: taken.count)
            for (other, c) in out where !near.isDisjoint(with: days[other] ?? []) { clashes[c] += 1 }
            let pick = taken.indices.min { (clashes[$0], taken[$0], $0) < (clashes[$1], taken[$1], $1) } ?? 0
            out[m] = pick; taken[pick] += 1
        }
        return out
    }
}
