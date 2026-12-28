import GhostCore
import SwiftUI

/// The lower half of Compare: what each side is doing now, and how the two came out. Filled in while they run.
struct ComparePanel: View {
    struct Side {
        var title: String
        var measure: CompareMeasure?
        /// The first request's own numbers.
        var stats: RouterChat.Stats?
        var stages: [LoadMeter.Stage] = []
        var state = ""
    }
    let left: Side
    let right: Side
    /// How many requests the newest round sent together.
    let requests: Int

    private static let colors = [Spectral.cobalt, Spectral.series(1)]
    private var sides: [Side] { [left, right] }
    private var steps: Bool { sides.contains { ($0.measure?.levels?.count ?? 0) > 1 } }
    private var many: Bool { requests > 1 }

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                if steps {
                    DotChart(title: "All requests together", detail: "tokens per second, by how many at once", lines: sides.enumerated().map { i, s in
                        .init(name: s.title, color: Self.colors[i], points: (s.measure?.levels ?? []).enumerated().compactMap { n, l in l.tokensPerSecond.map { CGPoint(x: Double(n), y: $0) } })
                    }, marks: levelMarks, dots: true)
                }
                DotChart(title: "Speed while answering", detail: "tokens per second, over time", lines: sides.enumerated().map { i, s in
                    .init(name: s.title, color: Self.colors[i], points: (s.measure?.trail ?? []).enumerated().map { n, v in CGPoint(x: Double(n) * CompareMeasure.trailStep, y: v) })
                }, marks: nil, dots: false)
            }
            .frame(minWidth: 170, maxWidth: .infinity, maxHeight: .infinity)
            ScrollView { table }.frame(minWidth: 300, idealWidth: 400, maxWidth: 440)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassCard(cornerRadius: Spectral.Radius.inner, padding: 0)
    }

    private var levelMarks: [(Double, String)] {
        let most = sides.compactMap { $0.measure?.levels }.max { $0.count < $1.count } ?? []
        return most.enumerated().map { (Double($0), "\($1.requests)") }
    }

    private var table: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
            GridRow {
                Text("")
                ForEach(0..<2, id: \.self) { i in
                    HStack(spacing: 6) {
                        Circle().fill(Self.colors[i]).frame(width: 8, height: 8)
                        Text(sides[i].title).fontWeight(.semibold).lineLimit(2).truncationMode(.middle)
                    }
                }
            }
            GridRow { label("Now"); ForEach(0..<2, id: \.self) { Text(sides[$0].state).foregroundStyle(Spectral.inkSecondary) } }
            if many { load } else { single }
            number("Load time", { $0.measure?.loadSeconds }, .lower, seconds)
            number("Memory", { $0.measure?.memoryBytes.map { Double($0) } }, .lower) { Fmt.memory(UInt64($0)) }
            number("Most memory", { $0.measure?.peakBytes.map { Double($0) } }, .lower) { Fmt.memory(UInt64($0)) }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var single: some View {
        let cut = sides.contains { $0.stats?.stoppedAtLimit == true }
        number("Speed", { $0.stats?.tokensPerSecond ?? $0.measure?.trail?.last }, .higher) { Fmt.tps($0) }
        number("First token", { $0.stats?.timeToFirstToken }, .lower) { String(format: "%.2f s", $0) }
        number("Prompt", { $0.stats?.promptTokens.map { Double($0) } }, nil) { "\(Int($0)) tokens" }
        number("Answer", { $0.stats?.completionTokens.map { Double($0) } }, nil) { "\(Int($0)) tokens" }
        number("Thinking", { $0.stats?.thinkingSeconds }, nil, seconds)
        // An answer that was cut off is not a faster one.
        number("Total time", { $0.stats?.seconds }, cut ? nil : .lower, seconds)
        if cut {
            GridRow {
                label("Finished")
                ForEach(0..<2, id: \.self) { i in
                    if sides[i].stats?.stoppedAtLimit == true { Label("Cut off at its limit", systemImage: "scissors").foregroundStyle(Spectral.amber) }
                    else { Text(sides[i].stats == nil ? "—" : "Yes") }
                }
            }
        }
    }

    @ViewBuilder private var load: some View {
        GridRow {
            label("Requests").help("Each square is one request: grey is waiting, half-filled is answering, filled is finished, red failed.")
            ForEach(0..<2, id: \.self) { i in squares(sides[i], Self.colors[i]) }
        }
        GridRow { label("With \(requests) at once").fontWeight(.semibold).gridCellColumns(3) }
        number("All together", { level($0)?.tokensPerSecond ?? liveSpeed($0) }, .higher) { Fmt.tps($0) }
        // One that queued them gave each the whole engine: that is not a faster answer.
        number("Each request", { level($0)?.eachTokensPerSecond }, sides.contains { level($0)?.queuedAt != nil } ? nil : .higher) { Fmt.tps($0) }
        number("Longest wait", { level($0)?.longestWait }, .lower) { String(format: "%.2f s", $0) }
        number("All finished in", { level($0).flatMap { $0.failed == 0 ? $0.seconds : nil } }, .lower, seconds)
        GridRow {
            label("Failed")
            ForEach(0..<2, id: \.self) { i in
                if let l = level(sides[i]) { Text("\(l.failed) of \(l.requests)").foregroundStyle(l.failed > 0 ? Spectral.danger : Spectral.ink) } else { Text("—").foregroundStyle(.tertiary) }
            }
        }
        ForEach(0..<2, id: \.self) { i in
            if let n = level(sides[i])?.queuedAt {
                GridRow {
                    Label("\(sides[i].title) answered \(n) at a time, so the others waited their turn.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true).gridCellColumns(3)
                }
            }
        }
        ForEach(0..<2, id: \.self) { i in
            if let p = sides[i].measure?.levels?.compactMap(\.problem).last {
                GridRow { Text("\(sides[i].title): \(p)").font(.caption).foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true).gridCellColumns(3) }
            }
        }
    }

    private func level(_ s: Side) -> LoadLevel? { s.measure?.levels?.last { $0.requests == requests } }

    /// The speed right now, only while this very round is being answered: a smaller one says nothing about it.
    private func liveSpeed(_ s: Side) -> Double? {
        running && s.stages.count == requests && s.stages.contains { $0 == .waiting || $0 == .writing } ? s.measure?.trail?.last : nil
    }

    private func squares(_ s: Side, _ color: Color) -> some View {
        FlowRow(spacing: 3) {
            ForEach(Array(s.stages.enumerated()), id: \.offset) { _, stage in
                RoundedRectangle(cornerRadius: 2).fill(stage == .failed ? Spectral.danger : stage == .waiting ? Spectral.hairline : color.opacity(stage == .done ? 1 : 0.4)).frame(width: 9, height: 9)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(s.stages.filter { $0 == .done }.count) of \(s.stages.count) finished")
    }

    private enum Better { case higher, lower }
    private func label(_ s: String) -> Text { Text(s).foregroundStyle(Spectral.inkSecondary) }
    private func seconds(_ v: Double) -> String { String(format: "%.1f s", v) }

    private func number(_ title: String, _ value: (Side) -> Double?, _ better: Better?, _ show: @escaping (Double) -> String) -> some View {
        let v = sides.map(value)
        return GridRow {
            label(title)
            ForEach(0..<2, id: \.self) { i in
                if let mine = v[i] {
                    HStack(spacing: 4) {
                        Text(show(mine)).monospacedDigit()
                        // Only once both sides are done: half a run can't win.
                        if let better, let other = v[1 - i], left.state == right.state || !running, better == .higher ? mine > other * 1.05 : mine < other * 0.95 {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Spectral.mint).accessibilityLabel("Better")
                        }
                    }
                } else { Text("—").foregroundStyle(.tertiary) }
            }
        }
    }
    var running = false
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
        let area = CGRect(x: 34, y: 6, width: max(1, size.width - 44), height: max(1, size.height - 24))
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: area.minX + p.x / last * area.width, y: area.maxY - p.y / top * area.height) }
        func say(_ s: String, _ p: CGPoint, _ a: UnitPoint) { c.draw(Text(s).font(.system(size: 10)).foregroundStyle(Spectral.inkTertiary), at: p, anchor: a) }
        for f in [0, 0.5, 1.0] {
            let y = area.maxY - f * area.height
            c.fill(Path(CGRect(x: area.minX, y: y, width: area.width, height: 1)), with: .color(Spectral.hairline))
            say(top * f < 10 && f > 0 ? String(format: "%.1f", top * f) : "\(Int(top * f))", CGPoint(x: area.minX - 5, y: y), .trailing)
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
    }
}
