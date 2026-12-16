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
                    ForEach(app.history, id: \.time) { s in
                        if let e = s.engineBytes {
                            AreaMark(x: .value("Time", s.time), y: .value("GB", gib(e)), series: .value("Series", "Model"))
                                .foregroundStyle(by: .value("Series", "Model"))
                                .interpolationMethod(.monotone)
                        }
                        LineMark(x: .value("Time", s.time), y: .value("GB", gib(s.availableBytes)), series: .value("Series", "Free"))
                            .foregroundStyle(by: .value("Series", "Free"))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", s.time), y: .value("GB", gib(s.swapUsedBytes)), series: .value("Series", "Swap"))
                            .foregroundStyle(by: .value("Series", "Swap"))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .interpolationMethod(.monotone)
                        if s.pressure >= 2 {
                            RuleMark(x: .value("Time", s.time))
                                .foregroundStyle((s.pressure >= 4 ? Color.red : Color.orange).opacity(0.12))
                        }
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
