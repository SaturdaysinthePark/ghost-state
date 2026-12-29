import Foundation

/// What the Engines screen works out: the order of its list, and how fast answers came.
public enum EngineScreen {
    /// The list's sections, in the order they are useful.
    public enum Section: String, CaseIterable, Sendable {
        case yours = "Yours", running = "Running", updates = "Updates", ready = "Ready", missing = "Not installed"
    }

    public static func section(_ e: EngineState, updateAvailable: Bool) -> Section {
        if e.run != nil || e.status == .starting || e.status == .stopping { return .running }
        if e.custom != nil { return .yours }
        if !e.installed { return .missing }
        return updateAvailable ? .updates : .ready
    }

    /// One answer, for the chart of speeds.
    public struct Answer: Sendable, Hashable {
        public var time: Date, model: String, speed: Double, tokens: Int
    }
    /// Shorter answers are left out: a few tokens are over too quickly to time.
    public static let shortestAnswer = 16

    /// The answers an engine finished since `since`, oldest first.
    public static func answers(_ requests: [RequestRecord], engineID: String, since: Date) -> [Answer] {
        let id = EngineCopy.base(engineID)
        return requests.compactMap { r in
            guard r.time >= since, r.engine == id, !r.failed, let n = r.completionTokens, n >= shortestAnswer, let s = r.tokensPerSecond else { return nil }
            return Answer(time: r.time, model: r.model, speed: s, tokens: n)
        }
        .sorted { $0.time < $1.time }
    }

    public struct Speed: Sendable, Hashable {
        public var tokensPerSecond: Double
        /// From a benchmark; otherwise the middle of the answers it gave.
        public var benchmarked: Bool
    }

    /// How fast each model ran on this engine, by model id: its last benchmark there, else the middle of three answers or more.
    /// A speed from another engine is never used.
    public static func speeds(_ models: [ModelRecord], engineID: String, benchmarks: [BenchmarkResult], requests: [RequestRecord]) -> [String: Speed] {
        let id = EngineCopy.base(engineID)
        let answers = Dictionary(grouping: answers(requests, engineID: id, since: .distantPast), by: \.model)
        var out: [String: Speed] = [:]
        for m in models {
            if let b = benchmarks.filter({ $0.modelID == m.id && $0.engineID == id }).max(by: { $0.date < $1.date }) {
                out[m.id] = Speed(tokensPerSecond: b.tokensPerSecond, benchmarked: true)
            } else if let seen = answers[m.name]?.map(\.speed).sorted(), seen.count >= 3 {
                out[m.id] = Speed(tokensPerSecond: seen[seen.count / 2], benchmarked: false)
            }
        }
        return out
    }
}
