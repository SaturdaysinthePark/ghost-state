import Foundation

/// What a comparison looks at.
public enum CompareKind: String, CaseIterable, Codable, Sendable { case one, several, tests }

/// A saved comparison as the list of them needs it.
public struct CompareEntry: Identifiable, Sendable, Hashable {
    public var id: UUID
    public var kind: CompareKind
    public var date: Date
    public var names: [String]
    public var subject: String
    /// What ran, by name, for the filters.
    public var models: [String]
    public var engines: [String]
    /// Everything a search looks through.
    public var words: String
    /// How far apart the sides were; nil when there was no result.
    public var difference: Double?
    public init(id: UUID, kind: CompareKind, date: Date, names: [String], subject: String, models: [String] = [], engines: [String] = [], words: String, difference: Double?) {
        self.id = id; self.kind = kind; self.date = date; self.names = names; self.subject = subject; self.models = models; self.engines = engines; self.words = words; self.difference = difference
    }

    public enum Sort: String, CaseIterable, Sendable { case newest, oldest, model, difference }

    /// Those that match every word of the search and the type, in the order asked for.
    public static func shown(_ all: [CompareEntry], kind: CompareKind?, model: String? = nil, engine: String? = nil, search: String, sort: Sort) -> [CompareEntry] {
        let wanted = search.split(whereSeparator: \.isWhitespace)
        let found = all.filter { e in 
            (kind == nil || e.kind == kind) && (model.map(e.models.contains) ?? true) && (engine.map(e.engines.contains) ?? true) && wanted.allSatisfy { e.words.localizedCaseInsensitiveContains($0) } }
        // Ties always go newest first.
        return found.sorted { a, b in
            switch sort {
            case .newest: break
            case .oldest: return a.date < b.date
            case .model:
                let order = a.subject.localizedStandardCompare(b.subject)
                if order != .orderedSame { return order == .orderedAscending }
            case .difference:
                let x = a.difference ?? 0, y = b.difference ?? 0
                if x != y { return x > y }
            }
            return a.date > b.date
        }
    }
}
