import GhostCore
import SwiftUI

extension AppModel {
    /// The Mac's memory now, in the parts the Memory card, the sidebar and the menu bar all show.
    var memoryParts: MemoryParts? { (memory ?? state?.system).map { MemoryParts(memory: $0, engines: engines) } }
}

/// The parts' colours, the same wherever they are drawn.
enum MemoryTint {
    static let macOS = Spectral.lilac, apps = Spectral.inkTertiary, models = Spectral.cobalt

    static func segments(_ p: MemoryParts) -> [HalftoneBar.Segment] {
        let total = Double(max(p.total, 1))
        return [.init(fraction: Double(p.macOS) / total, color: macOS), .init(fraction: Double(p.apps) / total, color: apps), .init(fraction: Double(p.models) / total, color: models)]
    }
}

/// Memory over the last minutes or hours, moving as it changes: macOS, apps and the running models stacked under
/// what is free, with a mark where a model started or a tool began asking. Choosing a model shows where it would land.
struct MemoryTimelineCard: View {
    @Environment(AppModel.self) private var app
    @AppStorage("memoryRangeMinutes") private var minutes = 10
    /// What the helper has stored for the range, and the figures that have come in since.
    @State private var stored: [HistorySample] = []
    @State private var recent: [HistorySample] = []
    @State private var trying: String
    /// Where the pointer is, for pictures of the card.
    private let pointer: CGFloat?
    init(trying: String = "", pointer: CGFloat? = nil) { _trying = State(initialValue: trying); self.pointer = pointer }

    var body: some View {
        if let m = app.memory ?? app.state?.system {
            let parts = MemoryParts(memory: m, engines: app.engines)
            let model = app.models.first { $0.name == trying && !app.isRunning($0) }
            let landing = model.flatMap { whereItLands($0, parts) }
            VStack(alignment: .leading, spacing: 14) {
                header(m, model: model, landing: landing)
                MemoryTimelineChart(samples: stored + recent, seconds: Double(minutes) * 60, total: m.totalBytes, landing: landing?.shape, pointer: pointer)
                    .frame(height: 196)
                legend(parts, m, model: model, landing: landing)
                if let model, let landing { advice(model, landing) }
                footer(m)
            }
            .spectralCard(padding: 20)
            .task(id: minutes) {
                while !Task.isCancelled {
                    let kept = await app.memoryHistory(minutes: Double(minutes))
                    if Task.isCancelled { return }
                    if !kept.isEmpty { stored = kept; recent.removeAll { $0.time <= kept[kept.count - 1].time } }
                    try? await Task.sleep(for: .seconds(30))
                }
            }
            .onChange(of: m, initial: true) {
                recent.append(HistorySample(time: Date(), availableBytes: m.availableBytes, swapUsedBytes: m.swapUsedBytes, compressedBytes: m.compressedBytes, pressure: 1,
                                            engineBytes: parts.models > 0 ? parts.models : nil, macOSBytes: parts.macOS))
                if recent.count > 400 { recent.removeFirst(100) }   // the helper is not answering: do not grow for ever
            }
        }
    }

    // MARK: a model that is not running, on top of what would still be there

    struct Landing { var impact: StartImpact; var engine: String; var shape: MemoryTimelineChart.Landing }

    private func whereItLands(_ model: ModelRecord, _ p: MemoryParts) -> Landing? {
        let context = app.router.routerModelContext?[model.id] ?? app.router.routerContextTokens ?? 32768
        guard let engine = app.preferredEngine(model),
              let i = app.impact(model, engineID: engine, options: LaunchOptions(contextTokens: context)) else { return nil }
        let staying = max(0, Double(p.models) - Double(i.stops?.bytes ?? 0))
        return Landing(impact: i, engine: engine, shape: .init(base: .init(macOS: Double(p.macOS), apps: Double(p.apps), models: staying), adds: Double(i.fit.totalBytes)))
    }

    // MARK: pieces

    private func header(_ m: MemoryInfo, model: ModelRecord?, landing: Landing?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            CardTitle(title: model.map { "If I start \(ModelNames.title($0))" } ?? "Memory", systemImage: "memorychip").lineLimit(1)
            if model == nil {
                StatusPill(text: m.pressure.label, color: m.pressure.color).fixedSize()
                    .help("Memory pressure. " + Glossary.Term.pressure.explanation)
                Dropdown([(10, "Last 10 minutes"), (60, "Last hour"), (1440, "Last 24 hours")], selection: $minutes, compact: true)
            }
            TryModelPicker(trying: $trying)
            Spacer(minLength: 8)
            if let landing {
                let left = Double(landing.impact.leftBytes) / 1_073_741_824
                figure(abs(left), left < 0 ? "GB short" : "GB would be free", tint: left < 0 ? Spectral.danger : Spectral.ink)
            } else {
                figure(m.availableGB, "GB free of \(Int(m.totalGB.rounded()))", tint: Spectral.ink)
                    .help("Room for a model or more apps, as Activity Monitor counts it. It includes file cache, which macOS gives back as soon as something needs it.")
            }
        }
    }

    private func figure(_ value: Double, _ words: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(String(format: "%.1f", value)).font(Spectral.number(32)).foregroundStyle(tint).contentTransition(.numericText())
            Text(words).font(.callout).foregroundStyle(Spectral.inkSecondary)
        }
        .fixedSize()
    }

    private func legend(_ p: MemoryParts, _ m: MemoryInfo, model: ModelRecord?, landing: Landing?) -> some View {
        FlowRow(spacing: 18) {
            LegendItem(name: "macOS", value: Fmt.memory(p.macOS), color: MemoryTint.macOS,
                       info: "Wired memory: the kernel, graphics and system extensions. No app owns it and nothing can quit it.")
            LegendItem(name: "Apps", value: Fmt.memory(p.apps), color: MemoryTint.apps,
                       info: "Open apps and background processes, including what macOS has compressed.")
            ForEach(app.runningEngines.filter { ($0.footprintBytes ?? 0) > 0 }) { e in
                LegendItem(name: ModelNames.title(name: e.run?.modelName ?? e.name), value: Fmt.memory(e.footprintBytes ?? 0), color: MemoryTint.models, info: Self.inside(e))
            }
            if let model, let i = landing?.impact {
                LegendItem(name: ModelNames.title(model), value: Fmt.memory(i.fit.totalBytes), color: MemoryTint.models, sparse: true,
                           info: "Model \(Fmt.memory(i.fit.weightsBytes)), context \(Fmt.memory(i.fit.contextBytes)), working \(Fmt.memory(i.fit.overheadBytes)).")
            }
        }
    }

    private static func inside(_ e: EngineState) -> String {
        guard let f = e.footprintBytes, let w = e.weightsInMemoryBytes ?? e.weightsBytes, w > 0, f > w else { return "All the memory its engine holds." }
        return "Model \(Fmt.memory(w)), context and working memory \(Fmt.memory(f - w))."
    }

    @ViewBuilder private func advice(_ model: ModelRecord, _ l: Landing) -> some View {
        HStack(spacing: 12) {
            let short = l.impact.leftBytes < 0
            Label(short ? "macOS would have to compress or swap other apps' memory" : "It fits", systemImage: short ? "exclamationmark.triangle.fill" : "checkmark.circle")
                .foregroundStyle(short ? Spectral.danger : Spectral.ok).font(.callout.weight(.medium))
            if let s = l.impact.stops { Text("\(s.name) would stop first").font(.callout).foregroundStyle(Spectral.amber).lineLimit(1) }
            Spacer(minLength: 0)
            StartButton(model: model, titled: true)
        }
        if let need = app.shortfall(l.impact.fit) { QuitSuggestion(need: need, fit: l.impact.fit) }
    }

    /// Compressed memory and swap, then the GPU's limit: quiet, except swap when there is a lot of it.
    private func footer(_ m: MemoryInfo) -> some View {
        let gb = m.swapUsedGB, tint: Color = gb >= 8 ? Spectral.danger : gb >= 2 ? Spectral.amber : Spectral.inkSecondary
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                quiet("Compressed", Fmt.memory(m.compressedBytes), Spectral.inkSecondary, Glossary.Term.compressed.explanation + " Counted in Apps.")
                quiet("Swap", m.swapTotalBytes == 0 ? "None" : Fmt.memory(m.swapUsedBytes), tint, Glossary.Term.swap.explanation)
                Spacer(minLength: 0)
                GPULimitLine(memory: m)
            }
            if gb >= 8 {
                Text("A lot is on disk, so apps and answers will be slow. Stop a model or quit apps to bring it back.").font(.caption).foregroundStyle(Spectral.inkSecondary)
            }
        }
    }

    private func quiet(_ name: String, _ value: String, _ tint: Color, _ info: String) -> some View {
        HStack(spacing: 5) {
            Text(name).foregroundStyle(Spectral.inkTertiary)
            Text(value).foregroundStyle(tint).monospacedDigit()
        }
        .font(.caption).fixedSize().help(info)
        .accessibilityElement(children: .combine)
    }
}

/// "Try a model…". Its own view, so the fit of every model is not worked out again each time memory moves.
private struct TryModelPicker: View {
    @Environment(AppModel.self) private var app
    @Binding var trying: String
    var body: some View {
        let running = Set(app.runningEngines.compactMap { $0.run?.modelName })
        Dropdown([.init(value: "", title: trying.isEmpty ? "Try a model…" : "Back to now", dividerAfter: true)] + app.modelPickerOptions().filter { !running.contains($0.value) }, selection: $trying, compact: true)
            .frame(maxWidth: 260, alignment: .leading)
            .help("See what a model would do to memory before you start it")
    }
}

/// The chart itself, in dots: one column for a few seconds, one row for a slice of memory.
struct MemoryTimelineChart: View {
    @Environment(AppModel.self) private var app
    /// A model being tried: what would still be in memory, and what it adds.
    struct Landing: Equatable { var base: MemoryTimeline.Column; var adds: Double }
    let samples: [HistorySample]
    let seconds: Double
    let total: UInt64
    let landing: Landing?
    @State private var hover: CGFloat?
    init(samples: [HistorySample], seconds: Double, total: UInt64, landing: Landing?, pointer: CGFloat? = nil) {
        self.samples = samples; self.seconds = seconds; self.total = total; self.landing = landing; _hover = State(initialValue: pointer)
    }

    static let step: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            let count = max(1, Int(geo.size.width / Self.step)), axis: CGFloat = 18
            // While a model is tried, what has been takes the left half and what would be the right.
            let past = landing == nil ? count : count / 2
            let height = geo.size.height - axis, width = CGFloat(past) * Self.step
            let now = Date()
            let (first, columns) = MemoryTimeline.columns(samples, end: now, seconds: seconds * Double(past) / Double(count), count: past, totalBytes: total)
            let ceiling = max(Double(total), landing.map { ($0.base.used + $0.adds) * 1.04 } ?? 0)
            ZStack(alignment: .topLeading) {
                MemoryDots(first: first, columns: columns, extra: count - past, landing: landing, total: Double(total), ceiling: ceiling)
                    .equatable()
                    .frame(height: height)
                gapLabels(MemoryTimeline.gaps(columns), height: height)
                marks(now: now, span: seconds * Double(past) / Double(count), width: width, height: height)
                if ceiling > Double(total) {
                    Text("All \(Int((Double(total) / 1_073_741_824).rounded())) GB").font(.caption2).foregroundStyle(Spectral.amber).fixedSize()
                        .offset(x: 2, y: max(0, height * (1 - Double(total) / ceiling) - 15))
                }
                HStack {
                    Text(ago(seconds * Double(past) / Double(count)))
                    Spacer()
                    Text("Now")
                }
                .font(.caption2).foregroundStyle(Spectral.inkTertiary)
                .frame(width: width).offset(y: height + 4)
                if landing != nil { Text("With it running").font(.caption2).foregroundStyle(Spectral.inkTertiary).offset(x: width + 6, y: height + 4) }
                if let x = hover, landing == nil { readout(x, first: first, columns: columns, width: width, height: height) }
            }
            .contentShape(Rectangle())
            .onContinuousHover { p in if case .active(let at) = p { hover = at.x } else { hover = nil } }
        }
        .accessibilityElement()
        .accessibilityLabel("Memory over time")
        .accessibilityValue(app.memoryParts.map { "Now: macOS \(Fmt.memory($0.macOS)), apps \(Fmt.memory($0.apps)), models \(Fmt.memory($0.models)), free \(Fmt.memory($0.free))" } ?? "")
    }

    private func ago(_ s: Double) -> String { s < 5400 ? "\(Int((s / 60).rounded())) min ago" : "\(Int((s / 3600).rounded())) hours ago" }

    /// Says why a stretch is pale, as fully as there is room for.
    private func gapLabels(_ gaps: [Range<Int>], height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(gaps, id: \.lowerBound) { g in
                let width = CGFloat(g.count) * Self.step
                if width >= 84 {
                    VStack(spacing: 2) {
                        Text("Not recorded").font(.caption.weight(.medium)).foregroundStyle(Spectral.inkSecondary)
                        if width >= 190 { Text("Ghost State was closed,\nor your Mac was asleep").font(.caption2).foregroundStyle(Spectral.inkTertiary).multilineTextAlignment(.center) }
                    }
                    .fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Spectral.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .frame(width: width, height: height)
                    .offset(x: CGFloat(g.lowerBound) * Self.step)
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: marks

    private struct Mark: Identifiable { var id: Int; var x: CGFloat; var text: String; var place: (x: CGFloat, row: Int)?; var tint: Color }

    private func marks(now: Date, span: Double, width: CGFloat, height: CGFloat) -> some View {
        let start = now.addingTimeInterval(-span)
        let live = app.state?.jobs ?? [], known = Set(live.map(\.id))
        let events = MemoryTimeline.events(jobs: live + app.activity.filter { !known.contains($0.id) }, requests: app.requests, since: start)
        // Newest first, so when there is no room it is an old mark that goes without words.
        var next: [CGFloat] = [width, width]
        let marks = events.enumerated().reversed().map { i, e -> Mark in
            let x = CGFloat(e.time.timeIntervalSince(start) / span) * width
            let words = Self.words(e), wide = CGFloat(words.count) * 6.0 + 14
            // To the right of its line when there is room, else to the left.
            for row in 0...1 {
                if x + wide <= next[row] { next[row] = x; return Mark(id: i, x: x, text: words, place: (x + 4, row), tint: Self.tint(e)) }
                if next[row] == width, x - wide > 0 { next[row] = x - wide; return Mark(id: i, x: x, text: words, place: (x - wide + 4, row), tint: Self.tint(e)) }
            }
            return Mark(id: i, x: x, text: words, place: nil, tint: Self.tint(e))
        }
        return ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(marks) { m in
                Rectangle().fill(m.tint.opacity(0.45)).frame(width: 1, height: height).offset(x: m.x)
                if let p = m.place {
                    Text(m.text).font(.caption2.weight(.medium)).foregroundStyle(m.tint).lineLimit(1).fixedSize()
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Spectral.surface.opacity(0.92), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .offset(x: p.x, y: CGFloat(p.row) * 19 + 2)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private static func words(_ e: MemoryTimeline.Event) -> String {
        func short(_ s: String) -> String { s.count > 24 ? s.prefix(23) + "…" : s }
        let model = short(ModelNames.title(name: e.name))
        return switch e.kind {
        case .started: "\(model) started"
        case .stopped: "\(model) stopped"
        case .crashed: "\(model) crashed"
        case .asked: "\(short(e.name)) began asking"
        }
    }
    private static func tint(_ e: MemoryTimeline.Event) -> Color { e.kind == .crashed ? Spectral.danger : e.kind == .asked ? Spectral.inkSecondary : Spectral.ink }

    // MARK: under the pointer

    @ViewBuilder private func readout(_ x: CGFloat, first: Int, columns: [MemoryTimeline.Column?], width: CGFloat, height: CGFloat) -> some View {
        let i = Int(x / Self.step)
        if columns.indices.contains(i), let c = columns[i] {
            let time = Date(timeIntervalSince1970: (Double(first + i) + 0.5) * seconds / Double(columns.count)), box: CGFloat = 196
            Rectangle().fill(Spectral.ink.opacity(0.5)).frame(width: 1, height: height).offset(x: CGFloat(i) * Self.step + 1).allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 3) {
                Text(time.formatted(date: .omitted, time: seconds > 4000 ? .shortened : .standard)).foregroundStyle(Spectral.inkSecondary)
                row(c.macOS == nil ? "macOS and apps" : "Apps", c.apps, MemoryTint.apps)
                if let m = c.macOS { row("macOS", m, MemoryTint.macOS) }
                if c.models > 0 { row("Models", c.models, MemoryTint.models) }
                row("Free", max(0, Double(total) - c.used), Spectral.mint)
            }
            .font(.caption.monospacedDigit())
            .padding(9).frame(width: box, alignment: .leading)
            .background(Spectral.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Spectral.hairline))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .offset(x: x + box + 12 < width ? x + 10 : x - box - 10, y: 24)
            .allowsHitTesting(false)
        } else if let g = MemoryTimeline.gaps(columns).first(where: { $0.contains(i) }) {
            let each = seconds / Double(columns.count)
            let from = Date(timeIntervalSince1970: Double(first + g.lowerBound) * each), to = Date(timeIntervalSince1970: Double(first + g.upperBound) * each)
            Text("Not recorded, \(from.formatted(date: .omitted, time: .shortened)) to \(to.formatted(date: .omitted, time: .shortened))")
                .font(.caption.monospacedDigit()).fixedSize().padding(9)
                .background(Spectral.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Spectral.hairline))
                .offset(x: x + 250 < width ? x + 10 : x - 240, y: 24)
                .allowsHitTesting(false)
        }
    }
    private func row(_ name: String, _ bytes: Double, _ tint: Color) -> some View {
        HStack(spacing: 6) {
            HalftoneSwatch(color: tint, sparse: false)
            Text(name).foregroundStyle(Spectral.inkSecondary).lineLimit(1).fixedSize()
            Spacer(minLength: 4)
            Text(Fmt.memory(Int64(bytes)))
        }
    }
}

/// The dots. Compared by value, so it is drawn only when a column changes.
struct MemoryDots: View, Equatable {
    let first: Int
    let columns: [MemoryTimeline.Column?]
    /// Columns to the right for the model being tried.
    let extra: Int
    let landing: MemoryTimelineChart.Landing?
    let total: Double
    let ceiling: Double

    var body: some View { Canvas { g, size in draw(g, size) } }

    private func draw(_ g: GraphicsContext, _ size: CGSize) {
        let step = MemoryTimelineChart.step, dot: CGFloat = 2.6
        let rows = max(1, Int(size.height / step)), slice = ceiling / Double(rows)
        // Plain and brighter dots for macOS, apps and models; then the tried model (and what of it goes past the Mac), and free.
        var plain = [Path(), Path(), Path()], bright = [Path(), Path(), Path()], tried = Path(), over = Path(), free = Path(), blank = Path()
        var edge = Path(), drawing = false
        func column(_ c: MemoryTimeline.Column, at i: Int, id: Int, adds: Double) {
            let x = CGFloat(i) * step, a = c.macOS ?? 0, b = a + c.apps, used = c.used
            for r in 0..<rows {
                let v = (Double(r) + 0.5) * slice
                let rect = CGRect(x: x, y: size.height - CGFloat(r + 1) * step, width: dot, height: dot)
                if v < used {
                    let k = v < a ? 0 : v < b ? 1 : 2
                    // The grain belongs to the column, so it travels with the data.
                    let h = sin(Double(id % 4096) * 12.9898 + Double(r) * 78.233) * 43758.5453
                    if h - h.rounded(.down) > 0.8 { bright[k].addRect(rect) } else { plain[k].addRect(rect) }
                } else if v < used + adds {
                    if (id + r) % 2 == 0 { if v > total { over.addRect(rect) } else { tried.addRect(rect) } }
                } else if v < total { free.addRect(rect) }
            }
            guard adds == 0 else { return }
            let y = size.height - CGFloat(min(1, used / ceiling)) * size.height
            if drawing { edge.addLine(to: CGPoint(x: x, y: y)) } else { edge.move(to: CGPoint(x: x, y: y)); drawing = true }
            edge.addLine(to: CGPoint(x: x + step, y: y))
        }
        for (i, c) in columns.enumerated() {
            if let c { column(c, at: i, id: first + i, adds: 0); continue }
            drawing = false
            for r in 0..<rows where (first + i + r) % 2 == 0 {
                blank.addRect(CGRect(x: CGFloat(i) * step, y: size.height - CGFloat(r + 1) * step, width: dot, height: dot))
            }
        }
        if let landing { for i in 0..<extra { column(landing.base, at: columns.count + i, id: first + columns.count + i, adds: landing.adds) } }

        let tints = [MemoryTint.macOS, MemoryTint.apps, MemoryTint.models]
        g.fill(blank, with: .color(Spectral.inkTertiary.opacity(0.22)))
        g.fill(free, with: .color(Spectral.mint.opacity(0.13)))
        for k in 0..<3 {
            g.fill(plain[k], with: .color(tints[k].opacity(k == 1 ? 0.55 : 0.62)))
            g.fill(bright[k], with: .color(tints[k]))
        }
        g.fill(tried, with: .color(MemoryTint.models.opacity(0.85)))
        g.fill(over, with: .color(Spectral.danger))
        let line = columns.contains { ($0?.models ?? 0) > 0 } ? MemoryTint.models : MemoryTint.macOS
        var glow = g
        glow.addFilter(.shadow(color: line.opacity(0.6), radius: 4))
        glow.stroke(edge, with: .color(line), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
        if ceiling > total {
            var limit = Path()
            let y = size.height * (1 - total / ceiling)
            limit.move(to: CGPoint(x: 0, y: y)); limit.addLine(to: CGPoint(x: size.width, y: y))
            g.stroke(limit, with: .color(Spectral.amber), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
    }
}
