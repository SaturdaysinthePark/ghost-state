import GhostCore
import SwiftUI

/// One side of a comparison as the page draws it.
struct CompareColumn {
    var name: String
    var measure: CompareMeasure?
    /// The first request's own numbers.
    var stats: RouterChat.Stats?
    var stages: [LoadMeter.Stage] = []
    var tests: [CodingSuite.Result]?
    /// "Answering…", "Finished".
    var state = ""

    static let colors = [Spectral.cobalt, Spectral.series(1)]
    /// Behind white text, by day and by night.
    static let chosen = Color(red: 0.21, green: 0.31, blue: 0.88)
    func level(_ requests: Int) -> LoadLevel? { measure?.levels?.last { $0.requests == requests } }
    /// The speed right now, only while this very round is being answered: a smaller one says nothing about it.
    func liveSpeed(_ requests: Int) -> Double? {
        stages.count == requests && stages.contains { $0 == .waiting || $0 == .writing } ? measure?.trail?.last : nil
    }
}

/// A figure both sides are judged on.
struct CompareFigure: Identifiable {
    enum Better { case higher, lower }
    var title: String
    var better: Better?
    var values: [Double?]
    var show: (Double) -> String
    var id: String { title }

    /// The side that did better, when it is clear.
    var winner: Int? {
        guard let better, values.count == 2, let a = values[0], let b = values[1] else { return nil }
        let (high, low) = (max(a, b), min(a, b))
        guard high > low * 1.05 else { return nil }
        return (a > b) == (better == .higher) ? 0 : 1
    }

    static func seconds(_ v: Double) -> String { v < 10 ? String(format: "%.2f s", v) : String(format: "%.1f s", v) }
    static func memory(_ v: Double) -> String { Fmt.memory(UInt64(max(0, v))) }

    /// The four figures a kind of comparison leads with.
    static func main(_ kind: CompareKind, _ s: [CompareColumn], requests: Int) -> [CompareFigure] {
        let memory = CompareFigure(title: "Memory", better: .lower, values: s.map { $0.measure?.memoryBytes.map { Double($0) } }, show: Self.memory)
        switch kind {
        case .one:
            // An answer that was cut off is not a faster one.
            let cut = s.contains { $0.stats?.stoppedAtLimit == true }
            return [CompareFigure(title: "Speed", better: .higher, values: s.map { $0.stats?.tokensPerSecond ?? $0.liveSpeed(1) }, show: Fmt.tps),
                    CompareFigure(title: "First token", better: .lower, values: s.map { $0.stats?.timeToFirstToken }, show: seconds),
                    CompareFigure(title: "Total time", better: cut ? nil : .lower, values: s.map { $0.stats?.seconds }, show: seconds), memory]
        case .several:
            return [CompareFigure(title: "All together", better: .higher, values: s.map { $0.level(requests)?.tokensPerSecond ?? $0.liveSpeed(requests) }, show: Fmt.tps),
                    CompareFigure(title: "Longest wait", better: .lower, values: s.map { $0.level(requests)?.longestWait }, show: seconds),
                    CompareFigure(title: "All finished in", better: .lower, values: s.map { c in c.level(requests).flatMap { $0.failed == 0 && $0.finished > 0 ? $0.seconds : nil } }, show: seconds), memory]
        case .tests:
            return [CompareFigure(title: "Tests passed", better: .higher, values: s.map { $0.tests.map { Double($0.filter(\.passed).count) } }, show: { "\(Int($0)) of \(CodingSuite.tasks.count)" }),
                    CompareFigure(title: "Time for all", better: .lower, values: s.map { c in c.tests.map { $0.reduce(0) { $0 + $1.seconds } } }, show: seconds),
                    CompareFigure(title: "Load time", better: .lower, values: s.map { $0.measure?.loadSeconds }, show: seconds), memory]
        }
    }
}

/// Two rows of dots, filled up to a share of their width.
struct DotBar: View {
    let share: Double
    let color: Color
    var body: some View {
        Canvas { c, size in
            let step = 6.0, count = max(1, Int(size.width / step))
            let on = share <= 0 ? 0 : max(1, Int((Double(count) * min(1, share)).rounded()))
            for i in 0..<count {
                for j in 0..<2 {
                    let dot = CGRect(x: Double(i) * step + 0.5, y: Double(j) * step + 0.5, width: 4.2, height: 4.2)
                    c.fill(Path(ellipseIn: dot), with: .color(i < on ? color : Spectral.hairline))
                }
            }
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }
}

/// One figure for both sides, large, with a bar each.
struct CompareTile: View {
    let figure: CompareFigure
    let names: [String]
    /// Only once both sides are done: half a run can't win.
    let judged: Bool

    var body: some View {
        let top = figure.values.compactMap { $0 }.max() ?? 0
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 1) {
                Text(figure.title).fontWeight(.semibold)
                Text(figure.better == .higher ? "higher is better" : figure.better == .lower ? "lower is better" : "one answer was cut off").font(.caption).foregroundStyle(Spectral.inkTertiary)
            }
            ForEach(0..<2, id: \.self) { i in side(i, top: top) }
        }
        .glassCard(cornerRadius: Spectral.Radius.inner, padding: 14)
    }

    private func side(_ i: Int, top: Double) -> some View {
        let value = figure.values[i], best = judged && figure.winner == i, color = CompareColumn.colors[i]
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(names[i]).font(.callout).foregroundStyle(Spectral.inkSecondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(value.map(figure.show) ?? "—")
                    .font(.system(size: 17, weight: best ? .bold : .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(value == nil ? Spectral.inkTertiary : best ? color : Spectral.ink).layoutPriority(1)
                if best { Image(systemName: "checkmark").font(.callout.weight(.bold)).foregroundStyle(color).accessibilityLabel("Better") }
            }
            DotBar(share: top > 0 ? (value ?? 0) / top : 0, color: color)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The figures that aren't large.
struct CompareDetails: View {
    let kind: CompareKind
    let sides: [CompareColumn]
    let requests: Int
    let judged: Bool
    /// The verdict already says that one side queued its requests.
    var queueSaid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Everything else").fontWeight(.semibold)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("")
                    ForEach(0..<2, id: \.self) { i in Text(sides[i].name).fontWeight(.semibold).foregroundStyle(CompareColumn.colors[i]).lineLimit(1).truncationMode(.middle) }
                }
                line("Now") { Text(sides[$0].state).foregroundStyle(Spectral.inkSecondary) }
                switch kind {
                case .one: one
                case .several: several
                case .tests: EmptyView()
                }
                if kind != .tests { number("Load time", better: .lower, { $0.measure?.loadSeconds }, CompareFigure.seconds) }
                number("Most memory", better: .lower, { $0.measure?.peakBytes.map { Double($0) } }, CompareFigure.memory)
            }
            .font(.callout)
            warnings
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var one: some View {
        number("Prompt", { $0.stats?.promptTokens.map { Double($0) } }) { "\(Int($0)) tokens" }
        number("Answer", { $0.stats?.completionTokens.map { Double($0) } }) { "\(Int($0)) tokens" }
        number("Thinking", { $0.stats?.thinkingSeconds }, CompareFigure.seconds)
    }

    @ViewBuilder private var several: some View {
        line("Requests") { squares(sides[$0], CompareColumn.colors[$0]) }
        // One that queued them gave each the whole engine: that is not a faster answer.
        number("Each request", better: sides.contains { $0.level(requests)?.queuedAt != nil } ? nil : .higher, { $0.level(requests)?.eachTokensPerSecond }, Fmt.tps)
        line("Failed") { i in
            if let l = sides[i].level(requests), l.finished + l.failed > 0 { Text("\(l.failed) of \(l.requests)").foregroundStyle(l.failed > 0 ? Spectral.danger : Spectral.ink) } else { dash }
        }
    }

    @ViewBuilder private var warnings: some View {
        ForEach(0..<2, id: \.self) { i in
            if !queueSaid, let n = sides[i].level(requests)?.queuedAt { warning("\(sides[i].name) answered \(n) at a time, so the others waited their turn.") }
            if let p = sides[i].measure?.levels?.compactMap(\.problem).last { warning("\(sides[i].name): \(p)") }
        }
    }

    private func warning(_ s: String) -> some View {
        Label(s, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true)
    }

    private var dash: Text { Text("—").foregroundStyle(Spectral.inkTertiary) }

    private func line<V: View>(_ title: String, @ViewBuilder _ cell: @escaping (Int) -> V) -> some View {
        GridRow {
            Text(title).foregroundStyle(Spectral.inkSecondary)
            ForEach(0..<2, id: \.self) { cell($0) }
        }
    }

    private func number(_ title: String, better: CompareFigure.Better? = nil, _ value: (CompareColumn) -> Double?, _ show: @escaping (Double) -> String) -> some View {
        let f = CompareFigure(title: title, better: better, values: sides.map(value), show: show)
        return line(title) { i in
            if let v = f.values[i] {
                HStack(spacing: 4) {
                    Text(show(v)).monospacedDigit()
                    if judged, f.winner == i { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(CompareColumn.colors[i]).accessibilityLabel("Better") }
                }
            } else { dash }
        }
    }

    private func squares(_ s: CompareColumn, _ color: Color) -> some View {
        // Saved comparisons keep the outcome, not each stage.
        let l = s.level(requests)
        let stages = !s.stages.isEmpty ? s.stages : l.map { Array(repeating: .done, count: $0.finished) + Array(repeating: .failed, count: $0.failed) } ?? []
        return FlowRow(spacing: 3) {
            ForEach(Array(stages.enumerated()), id: \.offset) { _, stage in
                RoundedRectangle(cornerRadius: 2).fill(stage == .failed ? Spectral.danger : stage == .waiting ? Spectral.hairline : color.opacity(stage == .done ? 1 : 0.4)).frame(width: 8, height: 8)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(stages.filter { $0 == .done }.count) of \(stages.count) finished")
        .help("Each square is one request: grey is waiting, pale is answering, solid is finished, red failed.")
    }
}

/// The two charts of a comparison.
enum CompareCharts {
    static func steps(_ s: [CompareColumn]) -> DotChart? {
        let most = s.compactMap { $0.measure?.levels }.max { $0.count < $1.count } ?? []
        guard most.count > 1 else { return nil }
        let lines = s.enumerated().map { i, c in
            let points = (c.measure?.levels ?? []).enumerated().compactMap { n, l in l.tokensPerSecond.map { CGPoint(x: Double(n), y: $0) } }
            return DotChart.Line(name: c.name, color: CompareColumn.colors[i], points: points)
        }
        return DotChart(title: "All requests together", detail: "tokens per second, by how many at once", lines: lines,
                        marks: most.enumerated().map { (Double($0), "\($1.requests)") }, dots: true)
    }
    static func trail(_ s: [CompareColumn]) -> DotChart {
        let lines = s.enumerated().map { i, c in
            let points = (c.measure?.trail ?? []).enumerated().map { n, v in CGPoint(x: Double(n) * CompareMeasure.trailStep, y: v) }
            return DotChart.Line(name: c.name, color: CompareColumn.colors[i], points: points)
        }
        return DotChart(title: "Speed while answering", detail: "tokens per second, over time", lines: lines, marks: nil, dots: false)
    }
}

/// The verdict's sentence, its middle part in the winner's colour.
struct VerdictText: View {
    let verdict: CompareVerdict
    var body: some View {
        let color = verdict.winner.map { CompareColumn.colors[$0] } ?? Spectral.ink
        (Text(verdict.lead) + Text(verdict.emphasis).foregroundStyle(color) + Text(verdict.tail))
            .font(.system(size: 22, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
    }
}

/// A saved comparison in the list: who ran, who won and by how much, what on, and when.
struct SavedRow: View {
    let comparison: SavedComparison
    let entry: CompareEntry
    let verdict: CompareVerdict?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                side(0)
                Text("vs").foregroundStyle(Spectral.inkTertiary)
                side(1)
            }
            Text(verdict?.short ?? "No result").font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(verdict?.winner.map { CompareColumn.colors[$0] } ?? Spectral.inkSecondary)
            if !entry.subject.isEmpty { Text(entry.subject).font(.caption).foregroundStyle(Spectral.inkSecondary).lineLimit(1).truncationMode(.middle) }
            HStack(spacing: 4) {
                Text(type)
                if comparison.queued { Label("queued", systemImage: "exclamationmark.triangle.fill").labelStyle(.titleAndIcon).foregroundStyle(Spectral.amber) }
                Spacer(minLength: 2)
                Text(when)
            }
            .font(.caption).foregroundStyle(Spectral.inkSecondary).lineLimit(1)
        }
        .padding(.vertical, 4)
        .help(comparison.kind == .tests ? "" : comparison.prompt)
        .accessibilityElement(children: .combine)
    }

    private var type: String {
        switch comparison.kind {
        case .one: "One request"
        case .several: "\(comparison.requests) at once"
        case .tests: "Coding tests"
        }
    }

    private var when: String {
        let d = comparison.updated
        return Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(.dateTime.day().month())
    }

    @ViewBuilder private func side(_ i: Int) -> some View {
        if entry.names.indices.contains(i) {
            Circle().fill(CompareColumn.colors[i]).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(entry.names[i]).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// A comparison as one picture, to post or send. Always on paper white.
struct ComparePicture: View {
    let verdict: CompareVerdict
    let subject: String
    let machine: String
    let kind: CompareKind
    let sides: [CompareColumn]
    let requests: Int

    var body: some View {
        let figures = CompareFigure.main(kind, sides, requests: requests)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                VerdictText(verdict: verdict)
                Text([subject, machine].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(Spectral.inkSecondary)
            }
            if let chart = CompareCharts.steps(sides) { chart.frame(height: 270) }
            HStack(alignment: .top, spacing: 12) {
                // The chart already shows the first.
                ForEach(CompareCharts.steps(sides) == nil ? figures : Array(figures.dropFirst())) { CompareTile(figure: $0, names: sides.map(\.name), judged: true) }
            }
            HStack {
                if !verdict.note.isEmpty { Text(verdict.note).foregroundStyle(Spectral.inkSecondary) }
                Spacer()
                Text("Measured with Ghost State").foregroundStyle(Spectral.inkTertiary).fixedSize()
            }
            .font(.callout)
        }
        .padding(28)
        .frame(width: 860)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }

    @MainActor func image() -> NSImage? {
        let r = ImageRenderer(content: self)
        r.scale = 2
        guard let cg = r.cgImage else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: Double(cg.width) / 2, height: Double(cg.height) / 2))
    }
}

/// Dotted lines over a faint grid.
struct DotChart: View, Equatable {
    struct Line: Equatable { var name: String; var color: Color; var points: [CGPoint] }
    let title: String
    let detail: String
    let lines: [Line]
    /// Names for places along the bottom; nil counts seconds.
    let marks: [(Double, String)]?
    /// A larger dot at each point.
    let dots: Bool

    nonisolated static func == (a: DotChart, b: DotChart) -> Bool {
        a.title == b.title && a.detail == b.detail && a.lines == b.lines && a.dots == b.dots && a.marks?.map(\.1) == b.marks?.map(\.1)
    }

    /// The next round number above.
    static func roof(_ v: Double) -> Double {
        guard v > 0 else { return 1 }
        let p = pow(10, floor(log10(v)))
        return [1, 1.5, 2, 3, 4, 5, 8, 10].map { $0 * p }.first { $0 >= v } ?? v
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout.weight(.semibold)).lineLimit(1)
            Text(detail).font(.caption).foregroundStyle(Spectral.inkTertiary).lineLimit(1)
            Canvas { c, size in draw(c, size) }
                .frame(minHeight: 50, maxHeight: .infinity)
                .overlay { if lines.allSatisfy(\.points.isEmpty) { Text("Fills in as each side answers.").font(.caption).foregroundStyle(Spectral.inkTertiary) } }
                .accessibilityElement()
                .accessibilityLabel(title + ". " + lines.map { "\($0.name): up to \(Int($0.points.map(\.y).max() ?? 0))" }.joined(separator: ", "))
        }
    }

    private func draw(_ c: GraphicsContext, _ size: CGSize) {
        let top = Self.roof(Double(lines.flatMap(\.points).map(\.y).max() ?? 0))
        let last = max(marks?.last?.0 ?? 0, Double(lines.flatMap(\.points).map(\.x).max() ?? 0), marks == nil ? 2 : 1)
        let right = !dots || size.width < 220 ? 10.0 : size.width > 340 ? 104.0 : 78.0   // room for names beside the last dots
        let area = CGRect(x: 40, y: 6, width: max(1, size.width - 40 - right), height: max(1, size.height - 24))
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: area.minX + p.x / last * area.width, y: area.maxY - p.y / top * area.height) }
        func say(_ s: String, _ p: CGPoint, _ a: UnitPoint) { c.draw(Text(s).font(.system(size: 10)).foregroundStyle(Spectral.inkTertiary), at: p, anchor: a) }
        for f in [0, 0.5, 1.0] {
            let y = area.maxY - f * area.height
            c.fill(Path(CGRect(x: area.minX, y: y, width: area.width, height: 1)), with: .color(Spectral.hairline))
            say(top * f < 10 && f > 0 ? String(format: "%.1f", top * f) : Int(top * f).formatted(), CGPoint(x: area.minX - 5, y: y), .trailing)
        }
        for (x, name) in marks ?? [0, 0.5, 1].map({ ($0 * last, last < 10 ? String(format: "%.1f s", $0 * last) : "\(Int($0 * last)) s") }) {
            let p = at(CGPoint(x: x, y: 0))
            say(name, CGPoint(x: p.x, y: size.height), marks == nil && x == 0 ? .bottomLeading : marks == nil && x == last ? .bottomTrailing : .bottom)
        }
        for l in lines {
            let ps = l.points.map(at)
            for (a, b) in zip(ps, ps.dropFirst()) {
                let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 5))
                for i in 0..<n {
                    let t = CGFloat(i) / CGFloat(n)
                    c.fill(Path(ellipseIn: CGRect(x: a.x + (b.x - a.x) * t - 1.25, y: a.y + (b.y - a.y) * t - 1.25, width: 2.5, height: 2.5)), with: .color(l.color))
                }
            }
            for p in dots ? ps : ps.suffix(1) { c.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(l.color)) }
        }
        guard dots, right > 50 else { return }
        // Each line's last figure and name, kept apart when the lines end close together.
        let ends = lines.compactMap { l in l.points.last.map { (l, at($0), $0.y) } }.sorted { $0.1.y < $1.1.y }
        var above = -Double.infinity
        for (l, p, value) in ends {
            let y = max(p.y, above + 30)
            above = y
            let fits = right > 100 ? 16 : 11
            let name = l.name.count > fits ? String(l.name.prefix(fits - 1)) + "…" : l.name
            c.draw(Text(Int(value.rounded()).formatted()).font(.system(size: 12, weight: .bold)).foregroundStyle(l.color), at: CGPoint(x: p.x + 10, y: y - 6), anchor: .leading)
            c.draw(Text(name).font(.system(size: 11)).foregroundStyle(l.color), at: CGPoint(x: p.x + 10, y: y + 8), anchor: .leading)
        }
    }
}

struct SuiteGrid: View {
    let models: [String]
    let names: [String]
    let results: [String: [CodingSuite.Result]]
    let running: String?
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
            GridRow {
                Text("Coding tests").font(.callout.weight(.semibold))
                ForEach(Array(zip(models, names)), id: \.0) { m, name in
                    let r = results[m] ?? []
                    HStack(spacing: 6) {
                        Text(name).lineLimit(1).truncationMode(.middle)
                        Text("\(r.filter(\.passed).count)/\(CodingSuite.tasks.count)").font(Spectral.number(15))
                            .foregroundStyle(Spectral.mint)
                        if running == m { ProgressView().controlSize(.mini) }
                    }
                    .font(.callout.weight(.semibold))
                }
            }
            ForEach(CodingSuite.tasks, id: \.id) { t in
                GridRow {
                    Text(t.title).foregroundStyle(.secondary)
                    ForEach(models, id: \.self) { m in
                        if let r = results[m]?.first(where: { $0.taskID == t.id }) {
                            HStack(spacing: 6) {
                                Image(systemName: r.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(r.passed ? Spectral.ok : Spectral.danger)
                                Text(String(format: "%.1f s", r.seconds)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .help(r.detail)
                        } else {
                            Text("—").foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .spectralCard(padding: 14, radius: Spectral.Radius.inner)
    }
}
