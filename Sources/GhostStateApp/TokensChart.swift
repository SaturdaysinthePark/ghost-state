import GhostCore
import SwiftUI

/// Tokens generated over time through the router: halftone columns stacked by model under one glowing
/// outline, filtered by time range, tool and model, with a hover breakdown.
struct TokensChart: View {
    @Environment(AppModel.self) private var app
    /// When each model was loaded, for the strip under the chart.
    let runs: [ModelRun]
    /// Each model's place in the colours, the same as in the list below.
    let colors: [String: Int]
    /// Models by tokens written, the most first.
    let busiest: [String]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var range: Range = .day
    @State private var tool: String = ""          // "" = all tools
    @State private var hiddenModels: Set<String> = []
    @State private var report: UsageReport?
    @State private var hover: Int?
    @State private var grow: CGFloat = 0

    enum Range: String, CaseIterable, Identifiable {
        case day = "24 hours", week = "7 days", month = "30 days"
        var id: String { rawValue }
        var hours: Double { switch self { case .day: 24; case .week: 168; case .month: 720 } }
        var buckets: Int { switch self { case .day: 48; case .week: 56; case .month: 60 } }
    }

    /// Every model in range, in a stable order, so colours do not jump when filtering.
    private var allModels: [String] { report?.models ?? [] }
    private func color(_ model: String) -> Color { Spectral.series(colors[model] ?? 0) }
    private var since: Date { report?.buckets.first?.start ?? Date().addingTimeInterval(-range.hours * 3600) }
    private var until: Date { since.addingTimeInterval(range.hours * 3600) }
    /// The runs that reach into the range, of the models shown.
    private var shownRuns: [ModelRun] { runs.filter { $0.end > since && $0.start < until && !hiddenModels.contains($0.model) } }
    /// Every model that answered or was loaded in the range, busiest first.
    private var legend: [String] {
        let names = Set(allModels).union(runs.filter { $0.end > since && $0.start < until }.map(\.model))
        let place = Dictionary(uniqueKeysWithValues: busiest.enumerated().map { ($1, $0) })
        return names.sorted { (place[$0] ?? .max, $0) < (place[$1] ?? .max, $1) }
    }
    private func title(_ model: String) -> String {
        let t = ModelNames.title(name: model)
        return legend.contains { $0 != model && ModelNames.title(name: $0) == t } ? model : t
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spectral.Space.l) {
            HStack(alignment: .center) {
                CardTitle(title: "Tokens generated", systemImage: "chart.bar.xaxis")
                Spacer()
                SegmentChips(options: Range.allCases.map { ($0, $0.rawValue) }, selection: $range)
            }
            if let tools = report?.tools, tools.count > 1 {
                ChoiceChips(options: [("", "All tools")] + tools.map { ($0, $0) }, selection: $tool)
            }
            stats
            let lanes = ModelRun.lanes(shownRuns, most: 4)
            chart(lanes)
                .frame(height: 214 + strip(lanes))
            let names = legend
            if !names.isEmpty {
                FilterChips(items: names, hidden: $hiddenModels, colorFor: color, name: title) { m in
                    (report?.tokensByModel[m]).flatMap { $0 > 0 ? compact($0) : nil } ?? ""
                }
            }
        }
        .spectralCard(padding: 20)
        .task(id: "\(range.rawValue)|\(tool)|\(hiddenModels.sorted())|\(app.requests.count)") { await load() }
    }

    private func load() async {
        let shown = allModels.isEmpty || hiddenModels.isEmpty ? nil : Set(allModels).subtracting(hiddenModels)
        let r = await app.usage(hours: range.hours, buckets: range.buckets, models: shown, tools: tool.isEmpty ? nil : [tool])
        let firstLoad = report == nil
        report = r
        if firstLoad || grow == 0 {
            if reduceMotion { grow = 1 } else { withAnimation(.smooth(duration: 0.8)) { grow = 1 } }
        }
    }

    // MARK: stats

    private var stats: some View {
        let r = report
        let loaded = ModelRun.loaded(shownRuns, from: since, to: until)
        return HStack(spacing: 0) {
            StatColumn(label: "Tokens", value: compact(r?.totalTokens ?? 0))
            divider
            StatColumn(label: "Requests", value: "\(r?.requests ?? 0)")
            divider
            StatColumn(label: "Average speed", value: r?.averageTokensPerSecond.map { String(format: "%.0f", $0) } ?? "—", unit: "tok/s")
            divider
            StatColumn(label: "Models loaded for", value: loaded < 5400 ? "\(Int((loaded / 60).rounded()))" : String(format: "%.1f", loaded / 3600), unit: loaded < 5400 ? "min" : "hours")
                .help("How long at least one model was in memory in this range")
        }
    }

    private var divider: some View {
        Rectangle().fill(Spectral.hairline).frame(width: 1, height: 44).padding(.horizontal, Spectral.Space.l)
    }

    // MARK: chart

    private static let left: CGFloat = 50, axis: CGFloat = 18, laneHeight: CGFloat = 10
    /// How much of the chart's height the strip of loaded models takes.
    private func strip(_ lanes: [[ModelRun]]) -> CGFloat { lanes.isEmpty ? 0 : 12 + CGFloat(lanes.count) * Self.laneHeight }

    /// The top of the scale and the gap between its lines: round numbers, four gaps at most.
    static func scale(_ highest: Int) -> (top: Int, gap: Int) {
        var gap = 10
        while highest > gap * 4 { gap = String(gap).hasPrefix("2") ? gap / 2 * 5 : gap * 2 }   // 10, 20, 50, 100, …
        return (max(gap, (highest + gap - 1) / gap * gap), gap)
    }

    private func chart(_ lanes: [[ModelRun]]) -> some View {
        GeometryReader { geo in
            let buckets = report?.buckets ?? [], plot = max(1, geo.size.width - Self.left)
            let (peak, gap) = Self.scale(buckets.map { $0.tokens.values.reduce(0, +) }.max() ?? 0)
            ZStack(alignment: .topLeading) {
                // The grow-in runs through an Animatable view: a Canvas does not animate by itself, so
                // a plain `grow` animated from 0 left it drawn at 0, with no bars at all (ACT-01).
                GrowingCanvas(grow: grow) { ctx, size, g in draw(ctx, size: size, buckets: buckets, lanes: lanes, peak: peak, gap: gap, grow: g) }
                if buckets.allSatisfy({ $0.tokens.isEmpty }), lanes.isEmpty {
                    VStack(spacing: 6) {
                        Text("No tokens yet in this range").font(.callout.weight(.medium))
                        Text("Point a tool at http://127.0.0.1:\(String(app.routerPort))/v1 (see Connect) and each answer is counted here.")
                            .font(.caption).foregroundStyle(Spectral.inkSecondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let h = hover, h < buckets.count {
                    let end = buckets[h].start.addingTimeInterval(report?.bucketSeconds ?? 0)
                    let loaded = Set(lanes.joined().filter { $0.start < end && $0.end > buckets[h].start }.map(\.model))
                    if !buckets[h].tokens.isEmpty || !loaded.isEmpty { tooltip(buckets[h], loaded: loaded, at: h, count: buckets.count, width: geo.size.width) }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hover = buckets.isEmpty ? nil : min(buckets.count - 1, max(0, Int((p.x - Self.left) / plot * CGFloat(buckets.count))))
                case .ended: hover = nil
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Tokens generated and models loaded, \(range.rawValue)")
            .accessibilityValue(accessibilitySummary(buckets))
        }
    }

    /// Halftone columns: a grid of dots in each model's colour, stacked; a coloured top edge per model;
    /// a soft haze behind each column; and one glowing stepped outline over the totals.
    private func draw(_ ctx: GraphicsContext, size: CGSize, buckets: [UsageReport.Bucket], lanes: [[ModelRun]], peak: Int, gap: Int, grow: CGFloat) {
        let n = max(1, buckets.count), left = Self.left, width = size.width - left
        let plotH = size.height - Self.axis - strip(lanes), room = plotH - 8, colW = width / CGFloat(n), step: CGFloat = 4, dot: CGFloat = 2.4
        // The scale: dotted lines at round numbers, down to the floor.
        var lines = Path()
        for v in stride(from: 0, through: peak, by: gap) {
            let y = plotH - CGFloat(v) / CGFloat(peak) * room
            for x in stride(from: left, to: size.width, by: step) { lines.addRect(CGRect(x: x, y: y - 1.6, width: 1.6, height: 1.6)) }
            ctx.draw(Text(compact(v)).font(.caption2).foregroundStyle(Spectral.inkTertiary), at: CGPoint(x: left - 8, y: max(6, y - 1)), anchor: .trailing)
        }
        ctx.fill(lines, with: .color(Spectral.inkTertiary.opacity(0.35)))
        drawLoaded(ctx, lanes, x: left, top: plotH + 10, width: width)

        var outline = Path()
        for (i, b) in buckets.enumerated() {
            let x0 = left + CGFloat(i) * colW, inner = max(step, colW - 3)
            var y = plotH
            let ordered = allModels.filter { b.tokens[$0] != nil }
            for m in ordered {
                let h = CGFloat(b.tokens[m] ?? 0) / CGFloat(peak) * room * grow
                guard h > 0.5 else { continue }
                let top = y - h
                var dots = Path()
                var yy = y - step
                while yy >= top - 0.5 {
                    var xx = x0 + 1.5
                    while xx + dot <= x0 + inner { dots.addRect(CGRect(x: xx, y: yy, width: dot, height: dot)); xx += step }
                    yy -= step
                }
                let c = color(m)
                ctx.fill(Path(CGRect(x: x0 + 1, y: top, width: inner - 1, height: h)), with: .color(c.opacity(0.07)))
                ctx.fill(dots, with: .color(c.opacity(hover == nil || hover == i ? 0.95 : 0.45)))
                ctx.fill(Path(CGRect(x: x0 + 1.5, y: top - 1, width: inner - 2, height: 1.5)), with: .color(c))
                y = top
            }
            let total = CGFloat(b.tokens.values.reduce(0, +)) / CGFloat(peak) * room * grow
            let top = plotH - total
            if i == 0 { outline.move(to: CGPoint(x: x0, y: top)) } else { outline.addLine(to: CGPoint(x: x0, y: top)) }
            outline.addLine(to: CGPoint(x: x0 + colW, y: top))
        }
        var glow = ctx
        glow.addFilter(.shadow(color: Spectral.ink.opacity(0.55), radius: 6))
        glow.stroke(outline, with: .color(Spectral.ink.opacity(0.9)), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))

        for t in ticks {
            let x = left + CGFloat(t.timeIntervalSince(since) / until.timeIntervalSince(since)) * width
            guard x > left + 12, x < size.width - 50 else { continue }
            ctx.draw(Text(t.formatted(range == .day ? .dateTime.hour() : range == .week ? .dateTime.weekday(.abbreviated) : .dateTime.month(.abbreviated).day()))
                        .font(.caption2).foregroundStyle(Spectral.inkTertiary), at: CGPoint(x: x, y: size.height - 6))
        }
        ctx.draw(Text("Now").font(.caption2).foregroundStyle(Spectral.inkTertiary), at: CGPoint(x: size.width, y: size.height - 6), anchor: .trailing)
    }

    /// Where the time axis is marked: every four hours, every midnight, or every fifth one.
    private var ticks: [Date] {
        let cal = Calendar.current, day = cal.startOfDay(for: since)
        switch range {
        case .day: return (0...12).compactMap { cal.date(byAdding: .hour, value: $0 * 4, to: day) }
        case .week: return (1...7).compactMap { cal.date(byAdding: .day, value: $0, to: day) }
        case .month: return stride(from: 1, through: 30, by: 5).compactMap { cal.date(byAdding: .day, value: $0, to: day) }
        }
    }

    /// The strip under the chart: when each model was in memory, in its colour. Two loaded at once take a row each.
    private func drawLoaded(_ ctx: GraphicsContext, _ lanes: [[ModelRun]], x left: CGFloat, top: CGFloat, width: CGFloat) {
        guard !lanes.isEmpty else { return }
        ctx.draw(Text("Loaded").font(.caption2).foregroundStyle(Spectral.inkTertiary), at: CGPoint(x: left - 6, y: top + 3), anchor: .trailing)
        let seconds = until.timeIntervalSince(since), step: CGFloat = 4
        for (i, lane) in lanes.enumerated() {
            for r in lane {
                // Whole dots, one at least, so a short run still shows.
                let a = (CGFloat(max(0, r.start.timeIntervalSince(since)) / seconds) * width / step).rounded(.down)
                let b = max(a + 1, (CGFloat(min(seconds, r.end.timeIntervalSince(since)) / seconds) * width / step).rounded())
                var dots = Path()
                for c in stride(from: a, to: b, by: 1) { for k in 0..<2 {
                    dots.addRect(CGRect(x: left + c * step, y: top + CGFloat(i) * Self.laneHeight + CGFloat(k) * step, width: 2.6, height: 2.6))
                } }
                ctx.fill(dots, with: .color(color(r.model)))
            }
        }
    }

    private func tooltip(_ b: UsageReport.Bucket, loaded: Set<String>, at i: Int, count: Int, width: CGFloat) -> some View {
        let x = Self.left + (CGFloat(i) + 0.5) / CGFloat(count) * (width - Self.left)
        let idle = loaded.subtracting(b.tokens.keys)
        let rows = b.tokens.sorted { $0.value > $1.value } + idle.sorted().map { ($0, -1) }
        return VStack(alignment: .leading, spacing: 5) {
            Text(b.start.formatted(range == .day ? .dateTime.hour().minute() : .dateTime.weekday().month().day().hour()))
                .font(.caption).foregroundStyle(Spectral.inkSecondary)
            ForEach(rows, id: \.key) { m, v in
                HStack(spacing: 6) {
                    HalftoneSwatch(color: color(m))
                    Text(title(m)).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(v < 0 ? "loaded, no tokens" : compact(v)).monospacedDigit().foregroundStyle(v < 0 ? Spectral.inkTertiary : Spectral.ink).fixedSize()
                }
                .font(.caption)
            }
        }
        .padding(10)
        .frame(width: 250)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Spectral.hairline))
        .offset(x: min(max(0, x - 125), width - 250), y: 4)
        .allowsHitTesting(false)
    }

    private func compact(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1e6) }
        if n >= 10_000 { return String(format: "%.0fK", Double(n) / 1e3) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1e3) }
        return "\(n)"
    }

    private func accessibilitySummary(_ buckets: [UsageReport.Bucket]) -> String {
        let loaded = ModelRun.loaded(shownRuns, from: since, to: until)
        let held = loaded < 60 ? "" : " Models were loaded for \(Fmt.duration(loaded))."
        guard let r = report, r.totalTokens > 0 else { return "No tokens in this range." + held }
        let top = r.tokensByModel.sorted { $0.value > $1.value }.prefix(3).map { "\($0.key) \(compact($0.value))" }
        return "\(compact(r.totalTokens)) tokens in \(r.requests) requests. " + top.joined(separator: ", ") + "." + held
    }
}

/// A Canvas whose `grow` (0…1) SwiftUI interpolates, so drawing that depends on it animates and
/// always ends at the final value.
private struct GrowingCanvas: View, Animatable {
    var grow: CGFloat
    let render: (GraphicsContext, CGSize, CGFloat) -> Void
    nonisolated var animatableData: CGFloat {
        get { grow }
        set { grow = newValue }
    }
    var body: some View {
        let g = grow
        return Canvas { ctx, size in render(ctx, size, g) }
    }
}
