import Foundation

/// What one round of a comparison did: some number of requests sent to a model together.
public struct LoadLevel: Codable, Sendable, Hashable, Identifiable {
    public var requests: Int
    public var finished = 0
    public var failed = 0
    public var tokens = 0
    /// From sending them to the last answer.
    public var seconds: Double = 0
    /// Every answer's tokens over that time.
    public var tokensPerSecond: Double?
    /// The middle request's own speed once it began.
    public var eachTokensPerSecond: Double?
    /// How long the unluckiest request waited for its first word.
    public var longestWait: Double?
    /// The most requests that were being answered at the same moment.
    public var together: Int?
    public var memoryBytes: UInt64?
    /// Why the first of the failed ones failed, or why the round was stopped.
    public var problem: String?
    public var id: Int { requests }
    public init(requests: Int) { self.requests = requests }

    /// How many were really answered at a time, when that is clearly fewer than were sent: the rest queued.
    public var queuedAt: Int? {
        guard requests > 1, failed == 0, finished == requests else { return nil }
        if let together { return together * 4 <= requests * 3 ? max(1, together) : nil }
        // Saved before that was counted: only one at a time is certain.
        guard requests >= 4, let all = tokensPerSecond, let each = eachTokensPerSecond, let wait = longestWait else { return nil }
        return all < each * 1.3 && wait > seconds / 2 ? 1 : nil
    }

    /// The most of these spans that overlap. Each is trimmed a little: one that starts as another ends came after it.
    public static func overlap(_ spans: [(from: Double, to: Double)]) -> Int {
        let s = spans.map { a -> (from: Double, to: Double) in
            let trim = max(0, a.to - a.from) * 0.1
            return (a.from + trim, a.to - trim)
        }
        return s.map { a in s.filter { $0.from <= a.from && a.from <= $0.to }.count }.max() ?? 0
    }
}

extension RouterChat.Stats {
    /// Figures kept from an answer, to be shown again.
    public init(seconds: Double) { self.init(promptTokens: nil, completionTokens: nil, timeToFirstToken: nil, seconds: seconds) }
}

/// One request of a round: when it was answered, how fast, and what came back.
public struct LoadAnswer: Codable, Sendable, Hashable {
    /// Seconds from sending to the first word, and to the last (or to failing).
    public var wait: Double?
    public var seconds: Double?
    public var tokensPerSecond: Double?
    public var tokens: Int?
    public var thinking = ""
    public var text = ""
    public var error: String?
    public init() {}
}

/// Follows requests while they are answered. Written by the requests, read by the screen as often as it likes.
public final class LoadMeter: Sendable {
    public enum Stage: String, Codable, Sendable { case waiting, writing, done, failed }
    public struct Snapshot: Sendable {
        public var stages: [Stage]
        /// Pieces of answer received: about a token each.
        public var pieces = 0
        /// The first request's answer.
        public var thinking = ""
        public var text = ""
        public var stats: RouterChat.Stats?
        public var error: String?
        /// Every request, in the order they were sent.
        public var answers: [LoadAnswer] = []
    }
    private let began = Date()
    private let box: LockedBox<Snapshot>
    public init(requests: Int) { box = LockedBox(Snapshot(stages: Array(repeating: .waiting, count: requests), answers: Array(repeating: LoadAnswer(), count: requests))) }
    public var now: Snapshot { box.get() }

    /// Seconds since the round began.
    public var elapsed: Double { Date().timeIntervalSince(began) }

    func hear(_ i: Int, _ e: RouterChat.Event) {
        let t = elapsed
        box.update { s in
            if s.answers[i].wait == nil { s.answers[i].wait = t }
            switch e {
            case .thinking(let t): s.answers[i].thinking += t
            case .text(let t): s.answers[i].text += t
            case .done(let d):
                // Its own clock started when it was sent, so it is the better one.
                s.answers[i].wait = d.timeToFirstToken ?? s.answers[i].wait
                s.answers[i].seconds = d.seconds; s.answers[i].tokensPerSecond = d.tokensPerSecond; s.answers[i].tokens = d.completionTokens
            }
            switch e {
            case .thinking(let t): s.pieces += 1; s.stages[i] = .writing; if i == 0 { s.thinking += t }
            case .text(let t): s.pieces += 1; s.stages[i] = .writing; if i == 0 { s.text += t }
            case .done(let d): s.stages[i] = .done; if i == 0 { s.stats = d }
            }
        }
    }
    func fail(_ i: Int, _ why: String) { let t = elapsed; box.update { s in s.stages[i] = .failed; s.answers[i].error = why; s.answers[i].seconds = t; if i == 0 { s.error = why } } }
}

/// Sends a model several requests together and measures how it copes.
public enum LoadTest {
    public static let most = 64
    /// The longest answer in a round of several: long enough to time, and the same work for every engine.
    public static let answerTokens = 256
    /// Room one request takes in the engine's memory of the conversation: the opening, a task and its answer.
    public static let tokensEach = 2048

    /// 1, 2, 4, 8… and the number itself.
    public static func steps(to n: Int) -> [Int] {
        var out: [Int] = [], k = 1
        while k < n { out.append(k); k *= 2 }
        return out + [max(1, n)]
    }

    /// What each request asks. One is the task alone, unless it is measured against several (`shared`); several share a long opening and end differently, as
    /// agents working on one project do.
    public static func prompts(_ task: String, requests n: Int, shared: Bool = false) -> [String] {
        guard n > 1 || shared else { return [task] }
        return (1...n).map { opening + "\n\n" + ending(task, agent: $0, of: n) }
    }

    /// The part of a request that is its own.
    public static func ending(_ task: String, agent i: Int, of n: Int) -> String {
        "You are agent \(i) of \(n). Begin with a line naming what agent \(i) looks at first.\nYour task: " + task
    }

    public static let opening: String = {
        let parts = ["Accounts", "Billing", "Catalog", "Delivery", "Events", "Forms", "Gateway", "History", "Imports", "Journal", "Keys", "Ledger", "Messages", "Notices", "Orders", "Payments"]
        let rules = ["keeps its own tables and never reads another part's", "answers within 200 ms or returns what it has so far", "writes one line to the log for each change", "takes dates in UTC and shows them in the reader's own time zone"]
        let files = parts.enumerated().map { i, p in
            "- \(p.lowercased())/service.py, \(p.lowercased())/store.py and \(p.lowercased())/tests.py: the \(p) part. It \(rules[i % rules.count]). Its owner reviews every change to its public functions."
        }
        return "Several agents work on one project at the same time. These notes are the same for all of them.\n\nThe parts of the project:\n" + files.joined(separator: "\n")
            + "\n\nHow we write code: small functions with a docstring; type hints on everything public; no new dependencies; errors say what to do next; a test for each bug that is fixed."
    }()

    /// Sends every prompt at once and waits for all the answers. Cancelling stops them.
    public static func round(model: String, prompts: [String], maxTokens: Int? = nil, port: Int, client: String, meter: LoadMeter) async -> LoadLevel {
        let n = prompts.count, began = Date()
        let limit = maxTokens ?? (n > 1 ? answerTokens : RouterChat.answerTokenLimit)
        var level = LoadLevel(requests: n), all: [RouterChat.Stats] = []
        await withTaskGroup(of: (RouterChat.Stats?, String?).self) { group in
            for (i, prompt) in prompts.enumerated() {
                group.addTask {
                    do {
                        var stats: RouterChat.Stats?
                        for try await e in RouterChat.stream(model: model, messages: [.init(role: "user", content: prompt)], maxTokens: limit, temperature: 0, port: port, client: client) {
                            if case .done(let s) = e {
                                // An engine that hangs up without a word has not answered.
                                guard (s.completionTokens ?? 0) > 0 else { break }
                                stats = s
                            }
                            meter.hear(i, e)
                        }
                        if stats == nil, !Task.isCancelled { throw EngineError.requestFailed("The engine ended without an answer.") }
                        return (stats, nil)
                    } catch {
                        if Task.isCancelled { return (nil, nil) }
                        meter.fail(i, error.localizedDescription)
                        return (nil, error.localizedDescription)
                    }
                }
            }
            for await (stats, error) in group {
                if let stats { all.append(stats) }
                if let error { level.failed += 1; if level.problem == nil { level.problem = error } }
            }
        }
        level.seconds = Date().timeIntervalSince(began)
        level.finished = all.count
        level.tokens = all.reduce(0) { $0 + ($1.completionTokens ?? 0) }
        if level.tokens > 0, level.seconds > 0 { level.tokensPerSecond = Double(level.tokens) / level.seconds }
        let speeds = all.compactMap(\.tokensPerSecond).sorted()
        if !speeds.isEmpty { level.eachTokensPerSecond = speeds[speeds.count / 2] }
        level.together = LoadLevel.overlap(all.map { ($0.timeToFirstToken ?? 0, $0.seconds) })
        level.longestWait = all.compactMap(\.timeToFirstToken).max()
        return level
    }
}
