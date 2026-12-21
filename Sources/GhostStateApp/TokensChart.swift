import GhostCore
import SwiftUI

/// Tokens generated over time through the router: halftone columns stacked by model under one glowing
/// outline, filtered by time range, tool and model, with a hover breakdown.
struct TokensChart: View {
    @Environment(AppModel.self) private var app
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
    private func color(_ model: String) -> Color { Spectral.series(allModels.firstIndex(of: model) ?? 0) }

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
            chart
                .frame(height: 220)
            if allModels.count > 1 {
                FilterChips(items: allModels, hidden: $hiddenModels, colorFor: color)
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
        let busiest = r?.tokensByModel.filter { $0.value > 0 }.max { $0.value < $1.value }?.key
        return HStack(spacing: 0) {
            StatColumn(label: "Tokens", value: compact(r?.totalTokens ?? 0))
            divider
            StatColumn(label: "Requests", value: "\(r?.requests ?? 0)")
            divider
            StatColumn(label: "Average speed", value: r?.averageTokensPerSecond.map { String(format: "%.0f", $0) } ?? "—", unit: "tok/s")
            divider
            VStack(alignment: .leading, spacing: 6) {
                Text("Most used").font(.callout).foregroundStyle(Spectral.inkSecondary)
                Text(busiest ?? "—").font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(busiest.map(color) ?? Spectral.ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var divider: some View {
        Rectangle().fill(Spectral.hairline).frame(width: 1, height: 44).padding(.horizontal, Spectral.Space.l)
    }

    // MARK: chart

    private var chart: some View {
        GeometryReader { geo in
            let buckets = report?.buckets ?? []
            let peak = max(1, buckets.map { $0.tokens.values.reduce(0, +) }.max() ?? 1)
            ZStack(alignment: .topLeading) {
                // The grow-in runs through an Animatable view: a Canvas does not animate by itself, so
                // a plain `grow` animated from 0 left it drawn at 0, with no bars at all (ACT-01).
                GrowingCanvas(grow: grow) { ctx, size, g in draw(ctx, size: size, buckets: buckets, peak: peak, grow: g) }
                if buckets.allSatisfy({ $0.tokens.isEmpty }) {
                    VStack(spacing: 6) {
                        Text("No tokens yet in this range").font(.callout.weight(.medium))
                        Text("Point a tool at http://127.0.0.1:\(String(app.routerPort))/v1 (see Connect) and each answer is counted here.")
                            .font(.caption).foregroundStyle(Spectral.inkSecondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let h = hover, h < buckets.count, !buckets[h].tokens.isEmpty {
                    tooltip(buckets[h], at: h, count: buckets.count, width: geo.size.width)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hover = buckets.isEmpty ? nil : min(buckets.count - 1, max(0, Int(p.x / geo.size.width * CGFloat(buckets.count))))
                case .ended: hover = nil
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Tokens generated, \(range.rawValue)")
            .accessibilityValue(accessibilitySummary(buckets))
        }
    }

    /// Halftone columns: a grid of dots in each model's colour, stacked; a coloured top edge per model;
    /// a soft haze behind each column; and one glowing stepped outline over the totals.
    private func draw(_ ctx: GraphicsContext, size: CGSize, buckets: [UsageReport.Bucket], peak: Int, grow: CGFloat) {
        let n = max(1, buckets.count), axis: CGFloat = 18
        let plotH = size.height - axis, colW = size.width / CGFloat(n), step: CGFloat = 4, dot: CGFloat = 2.4
        // Baseline dots: the empty floor, so the chart reads as a field even with no data.
        var floor = Path()
        var x: CGFloat = 1
        while x < size.width { floor.addRect(CGRect(x: x, y: plotH - 2, width: 1.6, height: 1.6)); x += step }
        ctx.fill(floor, with: .color(Spectral.inkTertiary.opacity(0.35)))

        var outline = Path()
        for (i, b) in buckets.enumerated() {
            let x0 = CGFloat(i) * colW, inner = max(step, colW - 3)
            var y = plotH
            let ordered = allModels.filter { b.tokens[$0] != nil }
            for m in ordered {
                let h = CGFloat(b.tokens[m] ?? 0) / CGFloat(peak) * (plotH - 14) * grow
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
            let total = CGFloat(b.tokens.values.reduce(0, +)) / CGFloat(peak) * (plotH - 14) * grow
            let top = plotH - total
            if i == 0 { outline.move(to: CGPoint(x: x0, y: top)) } else { outline.addLine(to: CGPoint(x: x0, y: top)) }
            outline.addLine(to: CGPoint(x: x0 + colW, y: top))
        }
        var glow = ctx
        glow.addFilter(.shadow(color: Spectral.ink.opacity(0.55), radius: 6))
        glow.stroke(outline, with: .color(Spectral.ink.opacity(0.9)), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))

        // Time labels: start, middle, now.
        if let first = buckets.first, let last = buckets.last {
            let fmt: Date.FormatStyle = range == .day ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day()
            let end = last.start.addingTimeInterval(report?.bucketSeconds ?? 0)
            let mid = first.start.addingTimeInterval(end.timeIntervalSince(first.start) / 2)
            for (t, anchor, px) in [(first.start, UnitPoint.leading, CGFloat(0)), (mid, .center, size.width / 2), (end, .trailing, size.width)] {
                ctx.draw(Text(t.formatted(fmt)).font(.caption2).foregroundStyle(Spectral.inkTertiary),
                         at: CGPoint(x: px, y: size.height - 6), anchor: anchor)
            }
        }
    }

    private func tooltip(_ b: UsageReport.Bucket, at i: Int, count: Int, width: CGFloat) -> some View {
        let x = (CGFloat(i) + 0.5) / CGFloat(count) * width
        let rows = b.tokens.sorted { $0.value > $1.value }
        return VStack(alignment: .leading, spacing: 5) {
            Text(b.start.formatted(range == .day ? .dateTime.hour().minute() : .dateTime.weekday().month().day().hour()))
                .font(.caption).foregroundStyle(Spectral.inkSecondary)
            ForEach(rows, id: \.key) { m, v in
                HStack(spacing: 6) {
                    HalftoneSwatch(color: color(m))
                    Text(m).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(compact(v)).monospacedDigit()
                }
                .font(.caption)
            }
        }
        .padding(10)
        .frame(width: 220)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Spectral.hairline))
        .offset(x: min(max(0, x - 110), width - 220), y: 4)
        .allowsHitTesting(false)
    }

    private func compact(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1e6) }
        if n >= 10_000 { return String(format: "%.0fK", Double(n) / 1e3) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1e3) }
        return "\(n)"
    }

    private func accessibilitySummary(_ buckets: [UsageReport.Bucket]) -> String {
        guard let r = report, r.totalTokens > 0 else { return "No tokens in this range" }
        let top = r.tokensByModel.sorted { $0.value > $1.value }.prefix(3).map { "\($0.key) \(compact($0.value))" }
        return "\(compact(r.totalTokens)) tokens in \(r.requests) requests. " + top.joined(separator: ", ")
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
