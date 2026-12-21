import Charts
import GhostCore
import SwiftUI

/// Free memory and swap over time, with the running model's memory beneath.
struct HistoryChart: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardTitle(title: "History", systemImage: "chart.xyaxis.line")
                Spacer()
                SegmentChips(options: [(1.0, "1 hour"), (24.0, "24 hours"), (168.0, "7 days")], selection: $app.historyHours)
            }
            if app.history.count < 2 {
                Text("Ghost State records memory every 5 seconds; the chart fills in as it runs.")
                    .font(.callout).foregroundStyle(Spectral.inkSecondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart {
                    // Pressure: one band per elevated stretch, not a line per sample.
                    ForEach(Array(pressureBands.enumerated()), id: \.offset) { _, b in
                        RectangleMark(xStart: .value("From", b.start), xEnd: .value("To", b.end))
                            .foregroundStyle((b.critical ? Spectral.danger : Spectral.amber).opacity(0.12))
                    }
                    // The model's memory only where a model was loaded, stepped, so it drops when the model stops.
                    ForEach(Array(modelSegments.enumerated()), id: \.offset) { i, seg in
                        ForEach(seg, id: \.time) { s in
                            AreaMark(x: .value("Time", s.time), y: .value("GB", gib(s.engineBytes ?? 0)), series: .value("Segment", "Model \(i)"))
                                .foregroundStyle(by: .value("Series", "Model"))
                                .interpolationMethod(.stepEnd)
                        }
                    }
                    ForEach(app.history, id: \.time) { s in
                        LineMark(x: .value("Time", s.time), y: .value("GB", gib(s.availableBytes)), series: .value("Series", "Free"))
                            .foregroundStyle(by: .value("Series", "Free"))
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .interpolationMethod(.monotone)
                            .shadow(color: Spectral.mint.opacity(0.6), radius: 4)
                        LineMark(x: .value("Time", s.time), y: .value("GB", gib(s.swapUsedBytes)), series: .value("Series", "Swap"))
                            .foregroundStyle(by: .value("Series", "Swap"))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [1, 4]))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartForegroundStyleScale(["Free": Spectral.mint, "Swap": Spectral.amber, "Model": Spectral.cobalt.opacity(0.28)])
                .chartLegend(.hidden)
                .chartYScale(domain: 0...app.totalMemoryGB)   // not app.state, which changes every 2 s and would redraw the chart
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { v in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [1, 3])).foregroundStyle(Spectral.hairline)
                        AxisValueLabel { if let g = v.as(Double.self) { Text("\(Int(g)) GB").font(.caption2.monospaced()).foregroundStyle(Spectral.inkTertiary) } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisValueLabel().font(.caption2.monospaced()).foregroundStyle(Spectral.inkTertiary)
                    }
                }
                .frame(height: 170)
                FlowRow(spacing: 14) {
                    LegendItem(name: "Free", value: "", color: Spectral.mint, info: "Room for a model or more apps, as Activity Monitor counts it.")
                    LegendItem(name: "Swap", value: "", color: Spectral.amber, info: Glossary.Term.swap.explanation)
                    LegendItem(name: "Model", value: "", color: Spectral.cobalt, info: "What the running models held, only while one was loaded.")
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Spectral.amber.opacity(0.25)).frame(width: 11, height: 11)
                        Text("Memory pressure raised").foregroundStyle(Spectral.inkSecondary)
                    }
                    .font(.caption)
                }
            }
        }
        .spectralCard(padding: 20)
    }

    private func gib(_ b: UInt64) -> Double { Double(b) / 1_073_741_824 }

    /// Runs of samples with a model loaded; a gap in the samples (more than a few intervals) also splits a run.
    private var modelSegments: [[HistorySample]] { HistoryShapes.segments(app.history) }
    private var pressureBands: [HistoryShapes.Band] { HistoryShapes.bands(app.history) }
}

/// Turns samples into drawable runs, shared by the charts.
enum HistoryShapes {
    struct Band: Equatable { var start: Date; var end: Date; var critical: Bool }

    static func gap(_ h: [HistorySample]) -> TimeInterval {
        guard h.count > 2 else { return 60 }
        let steps = zip(h.dropFirst(), h).map { $0.time.timeIntervalSince($1.time) }.sorted()
        return max(15, steps[steps.count / 2] * 4)
    }

    static func segments(_ h: [HistorySample]) -> [[HistorySample]] {
        let maxGap = gap(h)
        var out: [[HistorySample]] = [], cur: [HistorySample] = []
        for (i, s) in h.enumerated() {
            let broken = i > 0 && s.time.timeIntervalSince(h[i - 1].time) > maxGap
            if s.engineBytes == nil || broken { if !cur.isEmpty { out.append(cur); cur = [] } }
            if s.engineBytes != nil { cur.append(s) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func bands(_ h: [HistorySample]) -> [Band] {
        let maxGap = gap(h)
        var out: [Band] = []
        for (i, s) in h.enumerated() where s.pressure >= 2 {
            let next = i + 1 < h.count ? h[i + 1].time : s.time.addingTimeInterval(5)
            let end = min(next, s.time.addingTimeInterval(maxGap))
            if var last = out.last, last.end >= s.time.addingTimeInterval(-1), last.critical == (s.pressure >= 4) {
                last.end = end; out[out.count - 1] = last
            } else {
                out.append(Band(start: s.time, end: end, critical: s.pressure >= 4))
            }
        }
        return out
    }
}

/// Live speed from the engine's own counters, and how long it has been idle.
struct LiveActivity: View {
    let engine: EngineState
    var body: some View {
        if engine.reportsActivity == true {
            TimelineView(.periodic(from: .now, by: 5)) { ctx in
                HStack(spacing: 6) {
                    if let t = engine.liveTokensPerSecond, t > 0 {
                        Image(systemName: "bolt.fill").foregroundStyle(.yellow)
                        Text("Generating at \(Fmt.tps(t))").monospacedDigit()
                    } else if let last = engine.lastActive {
                        Image(systemName: "moon.zzz").foregroundStyle(.secondary)
                        Text("Idle for \(Fmt.duration(ctx.date.timeIntervalSince(last)))").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// The fit estimate as one coloured line.
struct FitLine: View {
    let fit: FitEstimate
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 6) {
                Text(fit.message).fixedSize(horizontal: false, vertical: true)
                if fit.overGPULimit == true { Button("GPU Memory Limit…") { openSettings() }.controlSize(.small) }
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
        .font(.caption)
        .foregroundStyle(fit.verdict == .fits ? .secondary : color)
    }
    private var icon: String {
        switch fit.verdict { case .fits: "checkmark.circle"; case .tight: "exclamationmark.triangle"; case .tooBig: "xmark.octagon" }
    }
    private var color: Color {
        switch fit.verdict { case .fits: .green; case .tight: .orange; case .tooBig: .red }
    }
}
