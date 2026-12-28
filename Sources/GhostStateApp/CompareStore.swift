import GhostCore
import SwiftUI

/// One column of a comparison: a model, and optionally the engine and context to run it with.
/// The same model can sit in both columns on different engines or contexts.
struct CompareSide: Codable, Hashable {
    var model: String
    /// "" lets Ghost State pick the engine, as a tool's request would.
    var engine: String = ""
    /// nil uses the context the router would start the model with.
    var context: Int? = nil

    /// How results are keyed: the model's name alone for a plain column (as older comparisons were saved).
    var key: String {
        engine.isEmpty && context == nil ? model : [model, engine.isEmpty ? "auto" : engine, context.map { "\($0 / 1024)K" } ?? "default"].joined(separator: " · ")
    }
}

/// What starting a column's setup cost.
struct CompareMeasure: Codable, Hashable {
    var engine: String?
    /// What it was called, for when it is no longer on this Mac.
    var engineName: String?
    var loadSeconds: Double?
    var memoryBytes: UInt64?
    /// The most it held while answering.
    var peakBytes: UInt64?
    /// Tokens per second all through the newest round, one figure every `trailStep` seconds.
    var trail: [Double]?
    /// The engine's version when it ran.
    var version: String?
    /// Each round of several requests at once.
    var levels: [LoadLevel]?
    /// Every request of the last round of several.
    var answers: [LoadAnswer]?
    static let trailStep = 0.5
}

/// A finished comparison, kept as JSON in Ghost State's data folder so it can be reopened later.
struct SavedComparison: Identifiable, Codable, Hashable {
    var id = UUID()
    var prompt: String
    var models: [String]
    var answers: [String: ChatTurn]
    var suite: [String: [CodingSuite.Result]]
    var updated: Date
    /// The model, engine and context each column ran with (older comparisons have none: models only).
    var sides: [CompareSide]? = nil
    /// Load time and memory for each column, keyed like `answers`.
    var measures: [String: CompareMeasure]? = nil

    var title: String {
        let line = prompt.split(separator: "\n").first.map(String.init) ?? prompt
        return line.count > 60 ? String(line.prefix(57)) + "…" : line
    }

    static var folder: URL { GhostPaths.defaultStateDirectory.appendingPathComponent("comparisons", isDirectory: true) }

    static func loadAll() -> [SavedComparison] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }
            .compactMap { try? GhostJSON.decoder().decode(SavedComparison.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updated > $1.updated }
    }

    /// The most requests either side was sent together.
    var requests: Int { measures?.values.flatMap { $0.levels ?? [] }.map(\.requests).max() ?? 1 }
    var kind: CompareKind { requests > 1 ? .several : answers.isEmpty && !suite.isEmpty ? .tests : .one }
    /// Whether a side answered fewer together than it was sent.
    var queued: Bool { measures?.values.contains { $0.levels?.last?.queuedAt != nil } == true }

    var columns: [CompareSide] { sides ?? models.map { CompareSide(model: $0) } }

    func save() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let data = try? GhostJSON.encoder().encode(self) {
            try? data.write(to: Self.folder.appendingPathComponent(id.uuidString + ".json"), options: .atomic)
        }
    }

    func delete() { try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(id.uuidString + ".json")) }
}

extension AppModel {
    /// An engine's name now, or as it was when it ran.
    func compareEngine(_ id: String, _ m: CompareMeasure?) -> String {
        let now = engineName(id)
        return now == id && m?.engine == id ? m?.engineName ?? id : now
    }

    /// What to call each side: the engine when both run one model, else the model.
    func compareNames(_ sides: [CompareSide], _ measures: [String: CompareMeasure]) -> [String] {
        let engines = sides.map { s in (measures[s.key]?.engine ?? (s.engine.isEmpty ? nil : s.engine)).map { compareEngine($0, measures[s.key]) } ?? "Ghost State picks" }
        func differ(_ n: [String]) -> Bool { Set(n).count == n.count }
        guard Set(sides.map(\.model)).count > 1 else {
            return differ(engines) ? engines : zip(engines, sides).map { e, s in s.context.map { "\(e), \($0 / 1024)K" } ?? e }
        }
        let known = sides.map { s in textModels.first { $0.name == s.model } }
        let short = zip(known, sides).map { m, s in m.map { ModelNames.title($0) } ?? ModelNames.title(name: s.model) }
        return differ(short) ? short : zip(known, sides).map { m, s in m.map { ModelNames.line($0) } ?? s.model }
    }

    /// What both have in common, for under the names: the model, or the engines.
    func compareSubject(_ sides: [CompareSide], _ measures: [String: CompareMeasure]) -> String {
        guard Set(sides.map(\.model)).count > 1, let first = sides.first else {
            let name = sides.first?.model ?? ""
            return textModels.first { $0.name == name }.map { ModelNames.line($0) } ?? ModelNames.title(name: name)
        }
        let engines = sides.compactMap { s in (measures[s.key]?.engine ?? (s.engine.isEmpty ? nil : s.engine)).map { compareEngine($0, measures[s.key]) } }
        guard engines.count == sides.count, !first.model.isEmpty else { return "" }
        return "on " + (Set(engines).count == 1 ? engines[0] : engines.joined(separator: " and "))
    }

    func compareVerdict(_ c: SavedComparison) -> CompareVerdict? { compareVerdict(c.columns, answers: c.answers, suite: c.suite, measures: c.measures ?? [:]) }

    func compareEntry(_ c: SavedComparison) -> CompareEntry {
        let measures = c.measures ?? [:], names = compareNames(c.columns, measures), subject = compareSubject(c.columns, measures)
        let engines = c.columns.map { s in compareEngine(measures[s.key]?.engine ?? s.engine, measures[s.key]) }
        return CompareEntry(id: c.id, kind: c.kind, date: c.updated, names: names, subject: subject, models: c.columns.map { ModelNames.title(name: $0.model) }, engines: engines.filter { !$0.isEmpty },
                            words: (names + [subject, c.prompt] + engines + c.models).joined(separator: " "), difference: compareVerdict(c)?.difference)
    }

    func compareVerdict(_ sides: [CompareSide], answers: [String: ChatTurn], suite: [String: [CodingSuite.Result]], measures: [String: CompareMeasure]) -> CompareVerdict? {
        guard sides.count == 2 else { return nil }
        let names = compareNames(sides, measures)
        let f = zip(sides, names).map { s, name in
            var f = CompareFigures(name: name)
            let stats = answers[s.key]?.stats, m = measures[s.key]
            f.tokensPerSecond = stats?.tokensPerSecond; f.firstToken = stats?.timeToFirstToken; f.cutOff = stats?.stoppedAtLimit == true
            f.memoryBytes = m?.memoryBytes; f.levels = m?.levels ?? []
            // Older comparisons may hold both an answer and tests: the answer is what the page leads with.
            if answers.isEmpty, let r = suite[s.key] { f.passed = r.filter(\.passed).count; f.testSeconds = r.reduce(0) { $0 + $1.seconds } }
            return f
        }
        return CompareVerdict.of(f[0], f[1])
    }
}
