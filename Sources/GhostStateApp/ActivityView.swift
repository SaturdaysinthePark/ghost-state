import GhostCore
import SwiftUI

/// Everything Ghost State did and every request it routed, kept for 30 days, grouped by day.
struct ActivityView: View {
    @Environment(AppModel.self) private var app
    @State private var filter: Filter = .all
    @State private var search = ""

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", models = "Models", downloads = "Downloads", requests = "Requests", problems = "Problems"
        var id: String { rawValue }
    }

    /// One row: a job or a routed request.
    enum Entry: Identifiable {
        case job(JobRecord)
        case request(RequestRecord)
        var id: String {
            switch self {
            case .job(let j): j.id
            case .request(let r): "r\(r.time.timeIntervalSince1970)\(r.model)\(r.tool)"
            }
        }
        var time: Date { switch self { case .job(let j): j.started; case .request(let r): r.time } }
        var text: String {
            switch self {
            case .job(let j): j.label + " " + (j.error ?? "")
            case .request(let r): r.model + " " + r.tool
            }
        }
    }

    private var entries: [Entry] {
        let live = app.state?.jobs ?? []
        let liveIDs = Set(live.map(\.id))
        let jobs = live + app.activity.filter { !liveIDs.contains($0.id) }
        var out: [Entry] = []
        switch filter {
        case .all: out = jobs.map(Entry.job) + app.requests.map(Entry.request)
        case .models: out = jobs.filter { ["start", "stop", "idle-stop", "benchmark", "join", "trash"].contains($0.kind) }.map(Entry.job)
        case .downloads: out = jobs.filter { $0.kind == "download" || $0.kind == "install" }.map(Entry.job)
        case .requests: out = app.requests.map(Entry.request)
        case .problems: out = jobs.filter { $0.status == .failed }.map(Entry.job) + app.requests.filter(\.failed).map(Entry.request)
        }
        if !search.isEmpty { out = out.filter { $0.text.localizedCaseInsensitiveContains(search) } }
        return out.sorted { $0.time > $1.time }
    }

    private var days: [(day: Date, entries: [Entry])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: entries.prefix(1500)) { cal.startOfDay(for: $0.time) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.time > $1.time }) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TokensChart()
                HStack {
                    SegmentChips(options: Filter.allCases.map { ($0, $0.rawValue) }, selection: $filter)
                    Spacer()
                    SearchField(text: $search, prompt: "Search activity").frame(width: 220)
                    Text("Kept for 30 days").font(.caption).foregroundStyle(.secondary)
                }
                if days.isEmpty {
                    EmptyState(title: filter == .problems ? "No problems" : "Nothing here yet", systemImage: "clock",
                               message: "Starts, stops, downloads and every request sent through the router show up here.")
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
                ForEach(days, id: \.day) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(dayTitle(group.day)).font(.headline)
                        VStack(spacing: 0) {
                            ForEach(group.entries) { e in
                                row(e).padding(.vertical, 7).padding(.horizontal, 12)
                                if e.id != group.entries.last?.id { Divider().opacity(0.5) }
                            }
                        }
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("Activity")
        .task { await app.refreshActivity() }
    }

    @ViewBuilder private func row(_ e: Entry) -> some View {
        switch e {
        case .job(let j): JobRow(job: j)
        case .request(let r): RequestRow(request: r)
        }
    }

    private func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.wide).month().day())
    }
}

/// One routed request: which tool asked which model, how many tokens came back and how fast.
/// A request the tool cancelled is normal traffic: grey, with how long it ran before the tool gave up.
struct RequestRow: View {
    let request: RequestRecord
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text("\(request.tool) → \(request.model)").lineLimit(1)
            Spacer()
            Group {
                if request.ranOutOfContext, let p = request.promptTokens, let c = request.completionTokens {
                    Text("\(Fmt.tokens(p)) in + \(c) out")
                } else if let c = request.completionTokens { Text("\(c) tokens") }
                if let t = request.tokensPerSecond { Text(Fmt.tps(t)) }
                if request.ranOutOfContext {
                    Text("context full").foregroundStyle(.orange)
                        .help("The model's context window filled up, so the answer was cut off. Start the model with a larger context.")
                } else if request.cancelledByClient {
                    Text("cancelled after \(Fmt.duration(request.seconds))")
                        .help("The tool closed the connection before the answer finished: it was stopped, or it gave up waiting.")
                } else if request.status != 200 {
                    Text(request.status == 0 ? "no answer" : "HTTP \(String(request.status))").foregroundStyle(.orange)
                }
                Text(request.time.formatted(date: .omitted, time: .shortened))
            }
            .foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.callout)
    }
    private var icon: String {
        request.cancelledByClient ? "xmark.circle.fill" : request.status == 200 ? "arrow.left.arrow.right.circle.fill" : "exclamationmark.triangle.fill"
    }
    private var tint: Color {
        request.cancelledByClient ? Color.secondary : request.status == 200 ? Color.accentColor : .orange
    }
}
