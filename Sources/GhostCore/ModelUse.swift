import Foundation

/// How fast a model has been on this Mac, and when it was last used: the Models table's Speed and Last used.
public struct ModelUse: Sendable, Hashable {
    /// Its fastest engine's speed. Nil until it has been measured on one.
    public var speed: EngineScreen.Speed?
    public var engineID: String?
    /// The last time it was started, benchmarked or answered a request.
    public var last: Date?

    /// By model id.
    public static func of(_ models: [ModelRecord], benchmarks: [BenchmarkResult], requests: [RequestRecord], jobs: [JobRecord]) -> [String: ModelUse] {
        var byName: [String: Date] = [:], byID: [String: Date] = [:]
        // A request that was refused (the model would not start) is not a use of it.
        for r in requests where r.error == nil { byName[r.model] = max(byName[r.model] ?? .distantPast, r.time) }
        for j in jobs where j.kind == "start" && j.status == .done {
            guard let name = j.startedModel else { continue }
            byName[name] = max(byName[name] ?? .distantPast, j.finished ?? j.started)
        }
        for b in benchmarks { byID[b.modelID] = max(byID[b.modelID] ?? .distantPast, b.date) }

        var out: [String: ModelUse] = [:]
        for m in models { out[m.id] = ModelUse(speed: nil, engineID: nil, last: [byName[m.name], byID[m.id]].compactMap { $0 }.max()) }
        let text = models.filter { $0.kind == .text }
        for engine in Set(text.flatMap(\.engines)).sorted() {
            for (id, s) in EngineScreen.speeds(text.filter { $0.engines.contains(engine) }, engineID: engine, benchmarks: benchmarks, requests: requests)
            where s.tokensPerSecond > out[id]?.speed?.tokensPerSecond ?? 0 {
                out[id]?.speed = s; out[id]?.engineID = engine
            }
        }
        return out
    }
}

extension JobRecord {
    /// The model a start loaded: from what the start reported, else from its label.
    public var startedModel: String? {
        guard kind == "start" else { return nil }
        return result?["run"]?["model_name"]?.stringValue ?? MemoryTimeline.between(label, "Start ", [" for an API request", " on "])
    }
}
