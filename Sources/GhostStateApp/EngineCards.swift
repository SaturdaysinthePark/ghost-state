import GhostCore
import SwiftUI

extension AppModel {
    /// How fast each of your models ran on an engine, by model id.
    func engineSpeeds(_ engineID: String) -> [String: EngineScreen.Speed] {
        EngineScreen.speeds(models.filter { !$0.isPart && $0.engines.contains(engineID) }, engineID: engineID, benchmarks: benchmarks, requests: requests)
    }
}

/// Every answer an engine gave in the last week: a dot at its speed, in its model's colour, so a slowdown shows.
struct AnswerSpeedCard: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState
    @State private var answers: [EngineScreen.Answer] = []
    @State private var until = Date()
    @State private var pointed: EngineScreen.Answer?

    private static let days = 7
    private static let left: CGFloat = 34, bottom: CGFloat = 18, step: CGFloat = 5
    private struct Key: Hashable { var engine: String; var newest: Date?; var count: Int }

    /// Models by how many answers they gave; the colours run out at six.
    private var models: [String] {
        Dictionary(grouping: answers, by: \.model).sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.map(\.key)
    }
    private var since: Date { until.addingTimeInterval(-Double(Self.days) * 86_400) }

    var body: some View {
        let models = models, live = engine.liveTokensPerSecond ?? 0
        Group {
            // Engines that make pictures or sound have no speed in tokens.
            if !answers.isEmpty || app.models.contains(where: { $0.engines.contains(engine.id) && $0.kind == .text }) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Speed of each answer").font(.headline)
                            .help("Every answer of \(EngineScreen.shortestAnswer) tokens or more that went through Ghost State. Shorter ones are over too quickly to time.")
                        Text("Last 7 days").font(.caption).foregroundStyle(Spectral.inkSecondary)
                        Spacer()
                        if live > 0.5 {
                            Text(String(format: "%.0f", live)).font(Spectral.number(22)).contentTransition(.numericText())
                            Text("tok/s now").font(.callout).foregroundStyle(Spectral.inkSecondary)
                        }
                    }
                    if answers.isEmpty {
                        Text("No answers in the last 7 days").font(.callout).foregroundStyle(Spectral.inkTertiary)
                    } else {
                        chart(models)
                        HStack(alignment: .top) {
                            FlowRow(spacing: 14) {
                                ForEach(Array(models.prefix(Spectral.series.count).enumerated()), id: \.element) { i, m in
                                    LegendItem(name: ModelNames.title(name: m), value: "", color: Spectral.series[i])
                                }
                                if models.count > Spectral.series.count { LegendItem(name: "Other models", value: "", color: Spectral.inkTertiary) }
                            }
                            Spacer(minLength: 8)
                            Text(pointed.map(describe) ?? "One dot is one answer").font(.caption).foregroundStyle(pointed == nil ? Spectral.inkTertiary : Spectral.ink)
                                .monospacedDigit().lineLimit(1).truncationMode(.middle).frame(maxWidth: 330, alignment: .trailing)
                        }
                    }
                }
                .spectralCard(padding: 16)
            }
        }
        .task(id: Key(engine: engine.id, newest: app.requests.first?.time, count: app.requests.count)) {
            until = Date(); pointed = nil
            answers = EngineScreen.answers(app.requests, engineID: engine.id, since: since)
        }
    }

    private func describe(_ a: EngineScreen.Answer) -> String {
        String(format: "%.0f tok/s", a.speed) + " · \(ModelNames.title(name: a.model)) · \(a.tokens) tokens · " + a.time.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// The top of the scale and the gap between its lines: round numbers, four gaps at most.
    static func scale(_ highest: Double) -> (top: Double, gap: Double) {
        let gap = [5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2500, 5000].first { highest / $0 <= 4 } ?? 10_000
        return (max(gap, (highest / gap).rounded(.up) * gap), gap)
    }

    private func place(_ a: EngineScreen.Answer, _ size: CGSize, top: Double) -> CGPoint {
        let w = size.width - Self.left - Self.step, h = size.height - Self.bottom - Self.step
        let x = CGFloat(a.time.timeIntervalSince(since) / until.timeIntervalSince(since)) * w, y = h - CGFloat(a.speed / top) * h
        return CGPoint(x: Self.left + (x / Self.step).rounded() * Self.step, y: (y / Self.step).rounded() * Self.step)
    }

    private func chart(_ models: [String]) -> some View {
        let (top, gap) = Self.scale(answers.map(\.speed).max() ?? 1)
        return GeometryReader { geo in
            Canvas { g, size in
                let h = size.height - Self.bottom - Self.step
                var lines = Path()
                for v in stride(from: 0, through: top, by: gap) {
                    let y = h - CGFloat(v / top) * h + 1
                    for x in stride(from: Self.left, to: size.width, by: Self.step) { lines.addRect(CGRect(x: x, y: y, width: 1.5, height: 1.5)) }
                    g.draw(Text("\(Int(v))").font(.caption2).foregroundStyle(Spectral.inkTertiary), at: CGPoint(x: Self.left - 8, y: max(6, y)), anchor: .trailing)
                }
                g.fill(lines, with: .color(Spectral.inkTertiary.opacity(0.35)))
                // Each day's name under its middle, where enough of the day shows.
                let cal = Calendar.current, w = size.width - Self.left
                for d in 0...Self.days {
                    guard let day = cal.date(byAdding: .day, value: d, to: cal.startOfDay(for: since)), let next = cal.date(byAdding: .day, value: 1, to: day) else { continue }
                    let a = max(day, since), b = min(next, until)
                    guard b.timeIntervalSince(a) > 8 * 3600 else { continue }
                    let mid = a.addingTimeInterval(b.timeIntervalSince(a) / 2)
                    g.draw(Text(cal.isDate(day, inSameDayAs: until) ? "Today" : day.formatted(.dateTime.weekday(.abbreviated))).font(.caption2).foregroundStyle(Spectral.inkTertiary),
                           at: CGPoint(x: Self.left + CGFloat(mid.timeIntervalSince(since) / until.timeIntervalSince(since)) * w, y: size.height - 6))
                }
                for a in answers {
                    let p = place(a, size, top: top), i = models.firstIndex(of: a.model) ?? .max
                    g.fill(Path(CGRect(origin: p, size: CGSize(width: 4, height: 4))), with: .color((i < Spectral.series.count ? Spectral.series[i] : Spectral.inkTertiary).opacity(0.8)))
                }
                if let pointed {
                    g.stroke(Path(CGRect(origin: place(pointed, size, top: top), size: CGSize(width: 4, height: 4)).insetBy(dx: -3, dy: -3)), with: .color(Spectral.ink), lineWidth: 1.5)
                }
            }
            .onContinuousHover { phase in
                guard case .active(let at) = phase else { pointed = nil; return }
                @MainActor func away(_ a: EngineScreen.Answer) -> CGFloat { let p = place(a, geo.size, top: top); return hypot(p.x + 2 - at.x, p.y + 2 - at.y) }
                let near = answers.min { away($0) < away($1) }.flatMap { away($0) < 24 ? $0 : nil }
                if near != pointed { pointed = near }
            }
        }
        .frame(height: 150)
        .accessibilityElement()
        .accessibilityLabel("Speed of each answer, last 7 days")
        .accessibilityValue(models.prefix(6).map { m in
            let s = answers.filter { $0.model == m }.map(\.speed).sorted()
            return "\(ModelNames.title(name: m)), \(s.count) answers, usually \(Int(s[s.count / 2])) tokens a second"
        }.joined(separator: "; "))
    }
}

/// Your models this engine can run: how fast each has been on it, and Start.
struct EngineModelsCard: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState
    /// In a small window the names need the room more than the bars do.
    @State private var narrow = false

    var body: some View {
        let speeds = app.engineSpeeds(engine.id), top = speeds.values.map(\.tokensPerSecond).max() ?? 1
        let models = app.models.filter { !$0.isPart && $0.engines.contains(engine.id) }.sorted { a, b in
            let ra = engine.run?.modelID == a.id, rb = engine.run?.modelID == b.id
            if ra != rb { return ra }
            let sa = speeds[a.id]?.tokensPerSecond ?? -1, sb = speeds[b.id]?.tokensPerSecond ?? -1
            return sa != sb ? sa > sb : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        if !models.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Your models on \(engine.name)").font(.headline).padding(.bottom, 8)
                ForEach(models) { m in
                    Divider().opacity(0.6)
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ModelNames.title(m)).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                            Text(m.isServed ? "On your server" : ModelNames.size(m)).font(.caption).foregroundStyle(Spectral.inkTertiary).monospacedDigit()
                        }
                        .help(m.name)
                        Spacer(minLength: 4)
                        if m.kind == .text {
                            HalftoneBar(segments: speeds[m.id].map { [.init(fraction: $0.tokensPerSecond / top, color: Spectral.mint)] } ?? [], height: 10)
                                .frame(width: narrow ? 56 : 140).accessibilityHidden(true)
                            Text(speeds[m.id].map { String(format: "%.0f tok/s", $0.tokensPerSecond) } ?? "Not measured")
                                .font(.callout).foregroundStyle(speeds[m.id] == nil ? Spectral.inkTertiary : Spectral.inkSecondary).monospacedDigit()
                                .frame(width: 88, alignment: .leading)
                                .help(speeds[m.id].map { $0.benchmarked ? "Its last benchmark on \(engine.name)" : "The middle of the answers it gave on \(engine.name)" } ?? "Start it and press Benchmark, or use it a few times")
                        }
                        Group {
                            if engine.run?.modelID == m.id {
                                Text(engine.statusLabel).font(.callout.weight(.semibold)).foregroundStyle(engine.status.color)
                            } else {
                                Button("Start") { app.requestStart(m, on: engine.id) }.controlSize(.small).disabled(app.isEngineWorkBusy)
                                    .accessibilityLabel("Start \(ModelNames.title(m)) on \(engine.name)")
                            }
                        }
                        .frame(width: 66, alignment: .trailing)
                    }
                    .padding(.vertical, 6)
                }
            }
            .spectralCard(padding: 16)
            .onGeometryChange(for: Bool.self) { $0.size.width < 560 } action: { narrow = $0 }
        }
    }
}
