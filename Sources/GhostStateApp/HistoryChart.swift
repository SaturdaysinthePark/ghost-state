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
                Picker("Range", selection: $app.historyHours) {
                    Text("1 hour").tag(1.0)
                    Text("24 hours").tag(24.0)
                    Text("7 days").tag(168.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if app.history.count < 2 {
                Text("Ghost State records memory every 5 seconds; the chart fills in as it runs.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart {
                    // Pressure: one band per elevated stretch, not a line per sample.
                    ForEach(Array(pressureBands.enumerated()), id: \.offset) { _, b in
                        RectangleMark(xStart: .value("From", b.start), xEnd: .value("To", b.end))
                            .foregroundStyle((b.critical ? Color.red : Color.orange).opacity(0.13))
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
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", s.time), y: .value("GB", gib(s.swapUsedBytes)), series: .value("Series", "Swap"))
                            .foregroundStyle(by: .value("Series", "Swap"))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartForegroundStyleScale(["Free": Color.green, "Swap": Color.orange, "Model": Color.blue.opacity(0.35)])
                .chartYAxisLabel("GB")
                .chartYScale(domain: 0...(app.state?.system.totalGB ?? 36))
                .frame(height: 170)
                Text("Shaded: memory pressure was elevated. Dashed: swap in use.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .glassCard()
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
    var body: some View {
        Label {
            Text(fit.message).fixedSize(horizontal: false, vertical: true)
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
