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
    /// The window chosen last is the one it opens on.
    @AppStorage("activityWindow") private var range: Range = .day
    /// The start and end picked by hand, for Custom.
    @State private var custom = TimeWindow.between(Date().addingTimeInterval(-3600), nil)
    /// The stretch being dragged across the chart.
    @State private var drag: ClosedRange<CGFloat>?
    @State private var tool: String = ""          // "" = all tools
    @State private var hiddenModels: Set<String> = []
    @State private var report: UsageReport?
    @State private var hover: Int?
    @State private var grow: CGFloat = 0

    enum Range: String, CaseIterable, Identifiable {
        case quarter = "15 min", hour = "1 hour", sixHours = "6 hours", day = "24 hours", week = "7 days", month = "30 days", custom = "Custom"
        var id: String { rawValue }
        var hours: Double? { switch self { case .quarter: 0.25; case .hour: 1; case .sixHours: 6; case .day: 24; case .week: 168; case .month: 720; case .custom: nil } }
        /// Columns of 15 s, 1 min, 5 min, 30 min, 3 h and 12 h; a sixtieth of a window picked by hand.
        var buckets: Int { switch self { case .sixHours: 72; case .day: 48; case .week: 56; default: 60 } }
    }

    /// Every model in range, in a stable order, so colours do not jump when filtering.
    private var allModels: [String] { report?.models ?? [] }
    private func color(_ model: String) -> Color { Spectral.series(colors[model] ?? 0) }
    private var window: TimeWindow { range.hours.map(TimeWindow.last) ?? custom }
    private var since: Date { report?.buckets.first?.start ?? window.bounds(now: Date()).since }
    private var until: Date { report.map { since.addingTimeInterval($0.bucketSeconds * Double($0.buckets.count)) } ?? window.bounds(now: Date()).until }
    private var span: Double { until.timeIntervalSince(since) }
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
                SegmentChips(options: Range.allCases.map { ($0, $0.rawValue) }, selection: Binding { range } set: { choose($0) })
            }
            if range == .custom { customRow }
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
        .task(id: LoadKey(window: window, tool: tool, hidden: hiddenModels, requests: app.requests.count)) {
            await load()
            // A window that ends now moves along a column at a time.
            while window.live, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(max(15, report?.bucketSeconds ?? 60)))
                if !Task.isCancelled { await load() }
            }
        }
    }

    private struct LoadKey: Hashable { var window: TimeWindow, tool: String, hidden: Set<String>, requests: Int }

    /// Custom starts from what is on screen, so there is something to adjust.
    private func choose(_ r: Range) {
        if r == .custom, range != .custom { custom = .between(since, window.live ? nil : until) }
        range = r
    }

    private var customRow: some View {
        let now = Date(), oldest = now.addingTimeInterval(-30 * 86_400), b = custom.bounds(now: now)
        return HStack(spacing: 8) {
            Text("From").foregroundStyle(Spectral.inkSecondary)
            DatePicker("From", selection: Binding { b.since } set: { custom = .between($0, custom.to) }, in: min(oldest, b.since)...now).labelsHidden().fixedSize()
            Text("to").foregroundStyle(Spectral.inkSecondary)
            DatePicker("To", selection: Binding { b.until } set: { custom = .between(b.since, $0) }, in: min(oldest, b.until)...max(now, b.until)).labelsHidden().fixedSize()
            Button("Up to now") { custom = .between(b.since, nil) }.controlSize(.small).disabled(custom.live)
                .help(custom.live ? "It ends now, and moves along with the clock" : "End now, and move along with the clock")
            Spacer(minLength: 8)
            Text("or drag across the chart").font(.caption).foregroundStyle(Spectral.inkTertiary).lineLimit(1)
        }
        .font(.callout)
    }

    private func load() async {
        let shown = allModels.isEmpty || hiddenModels.isEmpty ? nil : Set(allModels).subtracting(hiddenModels)
        let b = window.bounds(now: Date())
        let r = await app.usage(since: b.since, until: b.until, buckets: range.buckets, models: shown, tools: tool.isEmpty ? nil : [tool])
        guard !Task.isCancelled else { return }   // another window was chosen meanwhile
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
                        Text(app.requests.isEmpty ? "No tokens yet" : "No tokens in this stretch of time").font(.callout.weight(.medium))
                        if app.requests.isEmpty { Text("Point a tool at http://127.0.0.1:\(String(app.routerPort))/v1 (see Connect) and each answer is counted here.")
                            .font(.caption).foregroundStyle(Spectral.inkSecondary).multilineTextAlignment(.center) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let h = hover, h < buckets.count {
                    let end = buckets[h].start.addingTimeInterval(report?.bucketSeconds ?? 0)
                    let loaded = Set(lanes.joined().filter { $0.start < end && $0.end > buckets[h].start }.map(\.model))
                    if !buckets[h].tokens.isEmpty || !loaded.isEmpty { tooltip(buckets[h], loaded: loaded, at: h, count: buckets.count, width: geo.size.width) }
                }
            }
            .overlay(alignment: .topLeading) {
                if let d = drag {
                    Rectangle().fill(Spectral.cobalt.opacity(0.12)).overlay { Rectangle().strokeBorder(Spectral.cobalt.opacity(0.8)) }
                        .frame(width: max(1, d.upperBound - d.lowerBound), height: geo.size.height - Self.axis).offset(x: d.lowerBound).allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6).onChanged { g in
                let a = min(max(g.startLocation.x, Self.left), geo.size.width), z = min(max(g.location.x, Self.left), geo.size.width)
                drag = min(a, z)...max(a, z); hover = nil
            }.onEnded { _ in
                if let d = drag { zoom(d, plot: plot) }
                drag = nil
            })
            .help("Drag across it to zoom in")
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

    /// Shows the stretch dragged over, as a start and end of its own.
    private func zoom(_ d: ClosedRange<CGFloat>, plot: CGFloat) {
        let from = since, seconds = span
        func at(_ x: CGFloat) -> Date { from.addingTimeInterval(Double((x - Self.left) / plot) * seconds) }
        guard d.upperBound - d.lowerBound >= 6 else { return }
        custom = .between(at(d.lowerBound), at(d.upperBound))
        range = .custom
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

        let ticks = TimeWindow.ticks(since: since, until: until)
        for t in ticks.at {
            let x = left + CGFloat(t.timeIntervalSince(since) / until.timeIntervalSince(since)) * width
            guard x > left + 12, x < size.width - 50 else { continue }
            ctx.draw(Text(t.formatted(tickFormat(ticks.step)))
                        .font(.caption2).foregroundStyle(Spectral.inkTertiary), at: CGPoint(x: x, y: size.height - 6))
        }
        if window.live { ctx.draw(Text("Now").font(.caption2).foregroundStyle(Spectral.inkTertiary), at: CGPoint(x: size.width, y: size.height - 6), anchor: .trailing) }
    }

    private func tickFormat(_ step: Double) -> Date.FormatStyle {
        if step < 60 { return .dateTime.hour().minute().second() }
        if step < 3600 { return .dateTime.hour().minute() }
        if step < 86_400 { return span > 90_000 ? .dateTime.weekday(.abbreviated).hour() : .dateTime.hour() }
        return step == 86_400 ? .dateTime.weekday(.abbreviated) : .dateTime.month(.abbreviated).day()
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
            Text(b.start.formatted((report?.bucketSeconds ?? 60) < 60 ? .dateTime.hour().minute().second() : span <= 90_000 ? .dateTime.hour().minute() : .dateTime.weekday().month().day().hour()))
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
