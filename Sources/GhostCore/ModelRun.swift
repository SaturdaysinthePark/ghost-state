import Foundation

/// One stretch of a model being in memory: a start joined with whatever ended it, and what it answered meanwhile.
public struct ModelRun: Sendable, Hashable, Identifiable {
    public enum Ending: Sendable, Hashable {
        case running, stopped, crashed
        /// Unloaded after a quiet spell, stopped to make room, or replaced: in the words shown.
        case because(String)
        /// Nothing recorded its end (the Mac restarted, say). `end` is then its last answer.
        case unknown
    }
    public var id: String
    public var model: String
    public var engineID: String
    public var start: Date
    public var end: Date
    public var ending: Ending = .unknown
    public var answers = 0
    public var tokens = 0
    /// The crash that ended it, with why.
    public var crash: JobRecord?
    /// The starts and stops this line stands for.
    public var jobs: Set<String> = []

    public init(id: String, model: String, engineID: String, start: Date, end: Date, jobs: Set<String> = []) {
        self.id = id; self.model = model; self.engineID = engineID; self.start = start; self.end = end; self.jobs = jobs
    }

    /// The runs `jobs` tell of, oldest first. `names`: each engine's name by id. `running`: what is loaded now.
    public static func all(jobs: [JobRecord], requests: [RequestRecord], names: [String: String], running: [EngineRun], now: Date) -> [ModelRun] {
        func name(_ id: String) -> String {
            if let n = names[id] { return n }
            let base = EngineCopy.base(id)
            return (names[base] ?? base) + (base == id ? "" : " (\(id.dropFirst(base.count + 1)))")
        }
        var out: [ModelRun] = [], open: [Int] = []
        func close(_ i: Int, _ job: JobRecord, at: Date, _ ending: Ending) {
            out[i].end = max(at, out[i].start); out[i].ending = ending
            open.removeAll { $0 == i }
        }
        for j in jobs.sorted(by: { ($0.finished ?? $0.started) < ($1.finished ?? $1.started) }) {
            guard let at = j.finished else { continue }
            switch (j.kind, j.status) {
            case ("start", .done):
                guard let run = j.result?["run"], let model = run["model_name"]?.stringValue, let engine = run["engine_id"]?.stringValue else { continue }
                // Starting a model that is already loaded changes its settings: the old run ends here too.
                let replaced = j.result?["replaced"]?.stringValue
                var made: [String] = []
                if case .array(let a)? = j.result?["stopped"] { made = a.compactMap(\.stringValue) }
                for i in open {
                    if out[i].engineID == engine {
                        if replaced != nil { close(i, j, at: j.started, .because(out[i].model == model ? "started again" : "replaced by \(ModelNames.title(name: model))")) }
                        else { open.removeAll { $0 == i } }   // it was gone already, and nobody saw it go
                    } else if made.contains(out[i].model) { close(i, j, at: j.started, .because("stopped to make room")) }
                }
                out.append(ModelRun(id: j.id, model: model, engineID: engine, start: at, end: at, jobs: [j.id]))
                open.append(out.count - 1)
            case ("stop", .done):
                guard let i = open.last(where: { j.label == "Stop \(name(out[$0].engineID))" }) else { continue }
                out[i].jobs.insert(j.id); close(i, j, at: at, .stopped)
            case ("idle-stop", .done):
                guard let i = open.last(where: { j.label.hasPrefix("Unloaded \(out[$0].model) after ") }) else { continue }
                out[i].jobs.insert(j.id)
                close(i, j, at: at, .because("unloaded " + j.label.dropFirst("Unloaded \(out[i].model) ".count)))
            case ("crash", _):
                guard let i = open.last(where: { j.label == "\(out[$0].model) stopped unexpectedly on \(name(out[$0].engineID))" }) else { continue }
                out[i].jobs.insert(j.id); out[i].crash = j; close(i, j, at: at, .crashed)
            default: continue
            }
        }
        for i in open where running.contains(where: { $0.engineID == out[i].engineID && $0.modelName == out[i].model }) {
            out[i].end = now; out[i].ending = .running
        }

        // Each answer belongs to the run it finished in. A run without an end lasts, as far as anyone knows, to its last answer.
        let byModel = Dictionary(grouping: out.indices) { out[$0].model }
        for r in requests where !r.failed {
            let done = r.time.addingTimeInterval(r.seconds)
            guard let i = byModel[r.model]?.last(where: { out[$0].start <= done && EngineCopy.base(out[$0].engineID) == r.engine }) else { continue }
            if out[i].ending == .unknown { out[i].end = max(out[i].end, done) } else if r.time > out[i].end { continue }
            out[i].answers += 1; out[i].tokens += r.completionTokens ?? 0
        }
        return out
    }

    /// How long at least one of these was loaded between two times.
    public static func loaded(_ runs: [ModelRun], from: Date, to: Date) -> TimeInterval {
        var total: TimeInterval = 0, reached = from
        for r in runs.sorted(by: { $0.start < $1.start }) {
            let a = max(r.start, reached), b = min(r.end, to)
            if b > a { total += b.timeIntervalSince(a); reached = b }
        }
        return total
    }

    /// Runs laid out in rows so that two loaded at once don't cover each other; past `most` rows they share the last.
    public static func lanes(_ runs: [ModelRun], most: Int) -> [[ModelRun]] {
        var lanes: [[ModelRun]] = []
        for r in runs.sorted(by: { $0.start < $1.start }) {
            if let i = lanes.firstIndex(where: { $0.last!.end <= r.start }) { lanes[i].append(r) }
            else if lanes.count < most { lanes.append([r]) } else { lanes[most - 1].append(r) }
        }
        return lanes
    }
}
