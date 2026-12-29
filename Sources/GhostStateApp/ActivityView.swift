import GhostCore
import SwiftUI

/// Everything Ghost State did in one list: starts, stops, downloads, crashes, routed requests and
/// comparisons, kept for 30 days, grouped by day, filtered by kind, time range, model and text.
struct ActivityView: View {
    @Environment(AppModel.self) private var app
    @State private var filter: Filter = .all
    @State private var range: Range = .week
    @State private var model = ""
    @State private var search = ""
    @State private var comparisons: [SavedComparison] = []
    @State private var runs: [ModelRun] = []
    /// Models by tokens written, the most first.
    @State private var busiest: [String] = []
    /// Each model's colour, for the chart and the list alike.
    @State private var colors: [String: Int] = [:]

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", models = "Models", downloads = "Downloads", requests = "Requests", compares = "Compares", problems = "Problems"
        var id: String { rawValue }
    }

    enum Range: String, CaseIterable, Identifiable {
        case day = "Today", week = "Last 7 days", month = "Last 30 days"
        var id: String { rawValue }
        var since: Date {
            let cal = Calendar.current, today = cal.startOfDay(for: Date())
            switch self {
            case .day: return today
            case .week: return cal.date(byAdding: .day, value: -6, to: today) ?? today
            case .month: return cal.date(byAdding: .day, value: -29, to: today) ?? today
            }
        }
    }

    /// One row: a model's run (its start and what ended it), another job, a routed request or a finished comparison.
    enum Entry: Identifiable {
        case run(ModelRun)
        case job(JobRecord)
        case request(RequestRecord)
        case compare(SavedComparison)
        var id: String {
            switch self {
            case .run(let r): "u\(r.id)"
            case .job(let j): j.id
            case .request(let r): "r\(r.time.timeIntervalSince1970)\(r.model)\(r.tool)"
            case .compare(let c): "c\(c.id)"
            }
        }
        var time: Date {
            switch self { case .run(let r): r.end; case .job(let j): j.started; case .request(let r): r.time; case .compare(let c): c.updated }
        }
        var text: String {
            switch self {
            case .run(let r): r.model + " " + r.engineID + " " + (r.crash?.error ?? "")
            case .job(let j): j.label + " " + (j.error ?? "")
            case .request(let r): r.model + " " + r.tool + " " + (r.error ?? "")
            case .compare(let c): c.title + " " + c.models.joined(separator: " ")
            }
        }
        /// What the row is, in one word, for the tag at its left.
        var kind: String {
            switch self {
            case .run(let r): return r.ending == .running ? "Running" : r.ending == .crashed ? "Crash" : "Ran"
            case .request: return "Request"
            case .compare: return "Compare"
            case .job(let j):
                switch j.kind {
                case "start": return "Start"
                case "stop", "idle-stop": return "Stop"
                case "download": return "Download"
                case "install", "update": return "Engine"
                case "benchmark": return "Benchmark"
                case "crash": return "Crash"
                case "join": return "Join"
                case "trash": return "Delete"
                default: return j.kind.capitalized
                }
            }
        }
    }

    /// Models to filter by: every model this Mac has that shows up in the chosen range.
    private var modelOptions: [(String, String)] {
        let seen = Set(allEntries.map(\.text))
        let names = app.models.filter { !$0.isPart }.map(\.name).filter { n in seen.contains { $0.contains(n) } }
        return [("", "All models")] + Array(Set(names)).sorted().map { ($0, ModelNames.title(name: $0)) }
    }

    /// Everything in the chosen range, before the kind, model and text filters.
    private var allEntries: [Entry] {
        let joined = runs.reduce(into: Set<String>()) { $0.formUnion($1.jobs) }
        let since = range.since
        return (runs.map(Entry.run) + jobs.filter { !joined.contains($0.id) }.map(Entry.job) + app.requests.map(Entry.request) + comparisons.map(Entry.compare)).filter { $0.time >= since }
    }

    /// Starts, stops, downloads and the rest: those the helper still holds, then those it stored.
    private var jobs: [JobRecord] {
        let live = app.state?.jobs ?? []
        let liveIDs = Set(live.map(\.id))
        return live + app.activity.filter { !liveIDs.contains($0.id) }
    }

    /// What the runs are worked out from; they are worked out again when it changes, and every half minute.
    private struct RunKey: Hashable { var jobs: Int, last: String?, finished: Int, requests: Int, newest: Date?, running: [EngineRun] }
    private var runKey: RunKey {
        let jobs = jobs
        return RunKey(jobs: jobs.count, last: jobs.first?.id, finished: jobs.count { $0.finished != nil }, requests: app.requests.count, newest: app.requests.first?.time,
                      running: app.engines.compactMap(\.run))
    }

    private func joinRuns() {
        runs = ModelRun.all(jobs: jobs, requests: app.requests, names: Dictionary(app.engines.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }),
                            running: app.engines.compactMap(\.run), now: Date())
        var tokens: [String: Int] = [:]
        for r in runs { tokens[r.model, default: 0] += 0 }
        for r in app.requests { tokens[r.model, default: 0] += r.completionTokens ?? 0 }
        func day(_ d: Date) -> Int { Int((d.timeIntervalSinceReferenceDate / 86_400).rounded(.down)) }
        var days: [String: Set<Int>] = [:]
        for r in runs { days[r.model, default: []].formUnion(day(r.start)...max(day(r.start), day(r.end))) }
        for r in app.requests { days[r.model, default: []].insert(day(r.time)) }
        busiest = tokens.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        colors = ModelColors.assign(days: days, order: busiest, count: Spectral.series.count)
    }

    private var entries: [Entry] {
        let out = allEntries.filter { e in
            switch (filter, e) {
            case (.all, _): true
            case (.models, .run): true
            case (.problems, .run(let r)): r.ending == .crashed
            case (.models, .job(let j)): ["start", "stop", "idle-stop", "benchmark", "crash", "join", "trash"].contains(j.kind)
            case (.downloads, .job(let j)): ["download", "install", "update"].contains(j.kind)
            case (.requests, .request): true
            case (.compares, .compare): true
            case (.problems, .job(let j)): j.status == .failed
            case (.problems, .request(let r)): r.failed
            default: false
            }
        }
        .filter { model.isEmpty || $0.text.contains(model) }
        .filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }
        return out.sorted { $0.time > $1.time }
    }

    /// The same failure repeated back to back (a tool retrying a model that will not start) shows as one
    /// row with a count, not a screenful of identical rows (ACT-02).
    private static func failureKey(_ e: Entry) -> String? {
        switch e {
        case .run(let r) where r.ending == .crashed:
            return "u|\(r.model)|\(r.engineID)|\(r.crash?.error?.split(separator: "\n").first ?? "")"
        case .job(let j) where j.status == .failed:
            return "j|\(j.label)|\(j.error?.split(separator: "\n").first ?? "")"
        case .request(let r) where r.failed:
            return "r|\(r.tool)|\(r.model)|\(r.status)|\(r.error?.split(separator: "\n").first ?? "")"
        default: return nil
        }
    }

    private var collapsed: (entries: [Entry], repeats: [String: Int]) {
        var out: [Entry] = [], repeats: [String: Int] = [:], lastKey: String?
        for e in entries.prefix(1500) {
            let key = Self.failureKey(e)
            if let key, key == lastKey, let kept = out.last {
                repeats[kept.id, default: 1] += 1
                continue
            }
            out.append(e); lastKey = key
        }
        return (out, repeats)
    }

    private var days: [(day: Date, entries: [Entry])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: collapsed.entries) { cal.startOfDay(for: $0.time) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.time > $1.time }) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TokensChart(runs: runs, colors: colors, busiest: busiest)
                VStack(alignment: .leading, spacing: 10) {
                    SegmentChips(options: Filter.allCases.map { ($0, $0.rawValue) }, selection: $filter)
                    HStack {
                        SegmentChips(options: Range.allCases.map { ($0, $0.rawValue) }, selection: $range)
                        Dropdown(modelOptions, selection: $model, compact: true).fixedSize()
                        SearchField(text: $search, prompt: "Search activity").frame(maxWidth: 240)
                        Spacer()
                        Text("\(entries.count) in the list · kept for 30 days").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if days.isEmpty {
                    EmptyState(title: filter == .problems ? "No problems" : "Nothing here yet", systemImage: "clock",
                               message: "Starts, stops, downloads and every request sent through the router show up here.")
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
                let repeats = collapsed.repeats
                ForEach(days, id: \.day) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(dayTitle(group.day)).font(.headline)
                        VStack(spacing: 0) {
                            ForEach(group.entries) { e in
                                row(e, repeats: repeats).padding(.vertical, 7).padding(.horizontal, 12)
                                if e.id != group.entries.last?.id { Divider().opacity(0.5) }
                            }
                        }
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
            .padding(Spectral.pageInset)
            .frame(maxWidth: Spectral.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .solidHeader()
        .navigationTitle("Activity")
        .task {
            comparisons = SavedComparison.loadAll()
            // A running model's time goes on, and tools keep asking: look again while this screen is open.
            while !Task.isCancelled {
                await app.refreshActivity()
                joinRuns()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .task(id: runKey) { joinRuns() }
    }

    @ViewBuilder private func row(_ e: Entry, repeats: [String: Int]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(e.kind).font(.caption2.weight(.semibold)).foregroundStyle(Spectral.inkSecondary)
                .frame(width: 62, alignment: .leading)
            switch e {
            case .run(let r): RunRow(run: r, color: Spectral.series(colors[r.model] ?? 0))
            case .job(let j): JobRow(job: j)
            case .request(let r): RequestRow(request: r, color: Spectral.series(colors[r.model] ?? 0))
            case .compare(let c): CompareRow(comparison: c)
            }
            if let n = repeats[e.id], n > 1 {
                Text("×\(n)").font(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Spectral.inset, in: Capsule())
                    .help("The same failure \(n) times in a row; the newest is shown.")
            }
        }
    }

    private func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.wide).month().day())
    }
}

/// One stretch of a model being loaded: for how long, what it answered, and what ended it.
struct RunRow: View {
    @Environment(AppModel.self) private var app
    let run: ModelRun
    let color: Color
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                HalftoneSwatch(color: run.ending == .crashed ? Spectral.danger : color).frame(width: 22)
                Text(ModelNames.title(name: run.model)).fontWeight(.semibold).foregroundStyle(Spectral.ink).lineLimit(1).truncationMode(.middle).help(run.model).layoutPriority(1)
                Text(line).foregroundStyle(Spectral.inkSecondary).lineLimit(1).help(line)
                Spacer(minLength: 8)
                if run.answers > 0 {
                    Text("\(run.answers) answer\(run.answers == 1 ? "" : "s")" + (run.tokens > 0 ? " · \(run.tokens.formatted(.number.notation(.compactName))) tokens" : "")).fixedSize().padding(.trailing, 10)
                }
                Text(times).frame(minWidth: 70, alignment: .trailing).fixedSize()
            }
            .foregroundStyle(Spectral.inkSecondary).monospacedDigit()
            if let why = run.crash?.error {
                Text(expanded ? why : String(why.split(separator: "\n").first ?? ""))
                    .font(.caption.monospaced()).foregroundStyle(Spectral.danger).textSelection(.enabled)
                    .padding(.leading, 30).onTapGesture { expanded.toggle() }
            }
        }
        .font(.callout)
    }

    private var line: String {
        let on = "on \(app.engineName(run.engineID)) ", took = Fmt.duration(max(1, run.end.timeIntervalSince(run.start)))
        switch run.ending {
        case .running: return on + "for \(took) so far"
        case .stopped: return on + "for \(took)"
        case .because(let why): return on + "for \(took) · \(why)"
        case .crashed: return on + "stopped by itself after \(took)"
        case .unknown: return on + "· when it stopped was not recorded"
        }
    }

    private var times: String {
        let time = Date.FormatStyle.dateTime.hour().minute(), a = run.start.formatted(time), b = run.end.formatted(time)
        let from = Calendar.current.isDate(run.start, inSameDayAs: run.end) ? a : run.start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        switch run.ending {
        case .running: return "since \(from)"
        case .crashed: return b
        case .unknown: return "from \(from)"
        default: return from == b ? b : "\(from) – \(b)"
        }
    }
}

/// One routed request: which tool asked which model, how many tokens came back and how fast.
/// A request the tool cancelled is normal traffic: grey, with how long it ran before the tool gave up.
struct RequestRow: View {
    @Environment(AppModel.self) private var app
    let request: RequestRecord
    /// Its model's colour, as in the chart. A request that failed or was cancelled shows that instead.
    let color: Color
    var body: some View {
        HStack(spacing: 8) {
            Group {
                if request.status == 200 { HalftoneSwatch(color: color) } else { Image(systemName: icon).foregroundStyle(tint) }
            }
            .frame(width: 22)
            Text("\(request.tool) → \(ModelNames.title(name: request.model))").lineLimit(1).help(request.model)
            if !request.engine.isEmpty { Text("on \(app.engineName(request.engine))").foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            Group {
                if request.ranOutOfContext, let p = request.promptTokens, let c = request.completionTokens {
                    Text("\(Fmt.tokens(p)) in + \(c) out")
                } else if let c = request.completionTokens { Text("\(c.formatted()) tokens") }
                if let t = request.tokensPerSecond { Text(Fmt.tps(t)).frame(minWidth: 72, alignment: .trailing) }
                if request.ranOutOfContext {
                    Text("context full").foregroundStyle(.orange)
                        .help("The model's context window filled up, so the answer was cut off. Start the model with a larger context.")
                } else if request.cancelledByClient {
                    Text("cancelled after \(Fmt.duration(request.seconds))")
                        .help("The tool closed the connection before the answer finished: it was stopped, or it gave up waiting.")
                } else if request.status != 200 {
                    Text(request.status == 0 ? "no answer" : "HTTP \(String(request.status))").foregroundStyle(.orange)
                }
                Text(request.time.formatted(date: .omitted, time: .shortened)).frame(minWidth: 70, alignment: .trailing)
            }
            .foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.callout)
    }
    private var icon: String {
        request.cancelledByClient ? "xmark.circle.fill" : "exclamationmark.triangle.fill"
    }
    private var tint: Color {
        request.cancelledByClient ? Color.secondary : .orange
    }
}

/// One finished comparison: its two sides, and which was faster.
struct CompareRow: View {
    @Environment(AppModel.self) private var app
    let comparison: SavedComparison
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.split.2x1").frame(width: 22, height: 22).foregroundStyle(Spectral.inkTertiary)
            Text(sides.map(label).joined(separator: " vs ")).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let verdict { Text(verdict).font(.callout).foregroundStyle(Spectral.inkSecondary) }
            Text(comparison.updated.formatted(date: .omitted, time: .shortened))
                .font(.callout.monospaced()).foregroundStyle(Spectral.inkTertiary)
        }
        .help(comparison.prompt)
    }

    private var sides: [CompareSide] { comparison.sides ?? comparison.models.map { CompareSide(model: $0) } }

    private func label(_ side: CompareSide) -> String {
        let name = ModelNames.title(name: side.model)
        return side.engine.isEmpty ? name : "\(name) on \(app.engineName(side.engine))"
    }

    private var verdict: String? {
        // Several at once: how much all of them got done together.
        let speeds = sides.map { comparison.measures?[$0.key]?.levels?.last?.tokensPerSecond ?? comparison.answers[$0.key]?.stats?.tokensPerSecond }
        guard speeds.count == 2, let a = speeds[0], let b = speeds[1], a > 0, b > 0 else { return nil }
        let fast = a >= b ? 0 : 1, by = (max(a, b) / min(a, b) - 1) * 100
        return by < 3 ? "about the same speed" : "\(label(sides[fast])) \(Int(by.rounded()))% faster"
    }
}
