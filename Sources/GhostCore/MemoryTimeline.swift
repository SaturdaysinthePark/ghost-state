import Foundation

/// The Mac's memory in the parts Ghost State shows everywhere: macOS itself, apps, the running models, and what is free.
public struct MemoryParts: Sendable, Hashable {
    public var macOS: UInt64
    public var apps: UInt64
    public var models: UInt64
    public var free: UInt64
    public var total: UInt64

    /// The models come off first: their weights are wired, which macOS would otherwise seem to hold.
    public init(memory m: MemoryInfo, engines: [EngineState]) {
        let live = engines.filter { $0.run != nil }
        let used = m.totalBytes - min(m.availableBytes, m.totalBytes)
        let footprint = min(live.compactMap(\.footprintBytes).reduce(0, +), used)
        // What of the models is in memory now (a mixture-of-experts model holds only the experts it has used).
        let weights = min(footprint, live.compactMap { $0.weightsInMemoryBytes ?? $0.weightsBytes }.reduce(0, +))
        let split = m.systemSplit(systemBytes: used - footprint, modelWeightsBytes: weights)
        macOS = split.macOS; apps = split.apps; models = footprint; free = m.totalBytes - used; total = m.totalBytes
    }
}

/// Memory samples laid out as the columns of a chart that ends now, and what happened along it.
public enum MemoryTimeline {
    public struct Column: Sendable, Hashable {
        /// Nil for samples from before the helper recorded macOS's own share: then `apps` holds both.
        public var macOS: Double?
        public var apps: Double
        public var models: Double
        public init(macOS: Double?, apps: Double, models: Double) { self.macOS = macOS; self.apps = apps; self.models = models }
        public var used: Double { (macOS ?? 0) + apps + models }
    }

    /// `count` columns covering `seconds` up to `end`. Column numbers are fixed to the clock (`first` is the leftmost's), so as
    /// time passes the chart moves along whole columns instead of shimmering. A column nobody sampled repeats the one before
    /// it for a short while; a longer gap (the helper was not running) stays empty.
    public static func columns(_ samples: [HistorySample], end: Date, seconds: Double, count: Int, totalBytes: UInt64) -> (first: Int, columns: [Column?]) {
        guard count > 0, seconds > 0 else { return (0, []) }
        let width = seconds / Double(count)
        let first = Int((end.timeIntervalSince1970 / width).rounded(.down)) - count + 1
        var sums: [(macOS: Double, split: Bool, apps: Double, models: Double, n: Double)?] = Array(repeating: nil, count: count)
        let total = Double(totalBytes)
        for s in samples {
            let i = Int((s.time.timeIntervalSince1970 / width).rounded(.down)) - first
            guard i >= 0, i < count else { continue }
            let used = max(0, total - Double(s.availableBytes)), models = min(used, Double(s.engineBytes ?? 0))
            let macOS = min(used - models, Double(s.macOSBytes ?? 0))
            var c = sums[i] ?? (0, true, 0, 0, 0)
            c.macOS += macOS; c.split = c.split && s.macOSBytes != nil; c.apps += used - models - macOS; c.models += models; c.n += 1
            sums[i] = c
        }
        var out: [Column?] = sums.map { c in
            c.map { c in
                c.split ? Column(macOS: c.macOS / c.n, apps: c.apps / c.n, models: c.models / c.n)
                    : Column(macOS: nil, apps: (c.apps + c.macOS) / c.n, models: c.models / c.n)
            }
        }
        // Samples come every 5 seconds, or one per bucket of a longer range.
        let reach = max(3, Int((15 / width).rounded(.up)))
        var last = -1
        for i in out.indices {
            if out[i] != nil { last = i } else if last >= 0, i - last <= reach { out[i] = out[last] }
        }
        return (first, out)
    }

    /// The stretches of columns that hold nothing, left to right: Ghost State was closed then, or the Mac was asleep.
    public static func gaps(_ columns: [Column?]) -> [Range<Int>] {
        var out: [Range<Int>] = [], start: Int?
        for (i, c) in columns.enumerated() {
            if c == nil { start = start ?? i } else if let s = start { out.append(s..<i); start = nil }
        }
        if let s = start { out.append(s..<columns.count) }
        return out
    }

    public struct Event: Sendable, Hashable {
        public enum Kind: Sendable { case started, stopped, crashed, asked }
        public var time: Date
        public var kind: Kind
        /// The model, the engine that was stopped, or the tool that asked.
        public var name: String
    }

    /// What to mark on the chart since `since`, oldest first: models starting and stopping, and a tool's first request after a quiet half hour.
    public static func events(jobs: [JobRecord], requests: [RequestRecord], since: Date) -> [Event] {
        var out: [Event] = jobs.compactMap { j in
            guard let t = j.finished, t >= since else { return nil }
            switch (j.kind, j.status) {
            case ("start", .done): return Event(time: t, kind: .started, name: between(j.label, "Start ", [" for an API request", " on "]))
            case ("stop", .done): return Event(time: t, kind: .stopped, name: between(j.label, "Stop ", []))
            case ("idle-stop", .done): return Event(time: t, kind: .stopped, name: between(j.label, "Unloaded ", [" after "]))
            case ("crash", _): return Event(time: t, kind: .crashed, name: between(j.label, "", [" stopped unexpectedly"]))
            default: return nil
            }
        }
        let quiet: TimeInterval = 1800
        var last: [String: Date] = [:]
        for r in requests.filter({ $0.time >= since.addingTimeInterval(-quiet) }).sorted(by: { $0.time < $1.time }) {
            if r.time >= since, last[r.tool].map({ r.time.timeIntervalSince($0) > quiet }) ?? true { out.append(Event(time: r.time, kind: .asked, name: r.tool)) }
            last[r.tool] = r.time
        }
        return out.sorted { $0.time < $1.time }
    }

    /// A job label's subject: what follows `prefix`, up to the last of the first ending it contains.
    static func between(_ label: String, _ prefix: String, _ endings: [String]) -> String {
        var s = label.hasPrefix(prefix) ? String(label.dropFirst(prefix.count)) : label
        for e in endings { if let r = s.range(of: e, options: .backwards) { s = String(s[..<r.lowerBound]); break } }
        return s
    }
}
