import GhostCore
import SwiftUI

/// The first screen: memory, what is running, and what happened recently.
struct OverviewView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let u = app.update, let url = URL(string: u.downloadURL ?? u.pageURL) {
                    HStack {
                        Label("Ghost State \(u.version) is available.", systemImage: "arrow.down.app")
                        Spacer()
                        Link("Download", destination: url).buttonStyle(.borderedProminent)
                    }
                    .glassCard(cornerRadius: 14, padding: 12)
                }
                if let s = app.state {
                    if let n = app.idleNotice { IdleBanner(notice: n) }
                    OverviewHero()
                    ForEach(app.engines.filter { ($0.run != nil || $0.status != .stopped) && $0.status != .starting }) { e in
                        RunningEngineCard(engine: e)
                    }
                    if app.runningEngine == nil { QuickStartCard() }
                    MemoryFlow()
                    HStack(alignment: .top, spacing: 16) {
                        MemoryCard(memory: s.system, history: app.memoryHistory)
                        LibraryCard()
                    }
                    HistoryChart()
                    RecentActivityCard(jobs: Array(s.jobs.prefix(6)))
                } else {
                    ConnectionCard()
                }
            }
            .padding(20)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Overview")
    }
}

/// Shown in the app when an idle model would earn a reminder (the notification's in-app twin).
struct IdleBanner: View {
    @Environment(AppModel.self) private var app
    let notice: AppModel.IdleNotice
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "moon.zzz.fill").foregroundStyle(Spectral.amber).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(notice.model) has been idle for \(notice.minutes) minutes").font(.callout.weight(.semibold))
                Text(String(format: "It holds %.1f GB%@. The router starts it again on the next request.", notice.gigabytes,
                            notice.pressure ? " while memory is short" : "")).font(.caption).foregroundStyle(Spectral.inkSecondary)
            }
            Spacer()
            Button("Stop Model") { app.stop(notice.engineID) }.buttonStyle(.borderedProminent).tint(Spectral.amber)
        }
        .spectralCard(padding: 14, radius: Spectral.Radius.inner)
    }
}

struct ConnectionCard: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch app.connection {
            case .connecting, .connected:
                HStack { ProgressView().controlSize(.small); Text("Starting the Ghost State helper…") }
            case .failed(let why):
                CardTitle(title: "Can’t reach the helper", systemImage: "exclamationmark.triangle")
                Text(why).foregroundStyle(.secondary).textSelection(.enabled)
                Text("Ghost State retries automatically.").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .glassCard()
    }
}

struct MemoryCard: View {
    let memory: MemoryInfo
    let history: [Double]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                CardTitle(title: "Memory", systemImage: "memorychip")
                Spacer()
                StatusPill(text: "Pressure: \(memory.pressure.label)", color: memory.pressure.color)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f", memory.availableGB)).font(.system(size: 34, weight: .semibold, design: .rounded))
                    .contentTransition(.numericText())
                Text("GB available of \(Int(memory.totalGB.rounded())) GB").foregroundStyle(.secondary)
            }
            MemoryBar(memory: memory)
            if history.count >= 3 {
                Sparkline(values: history, maxValue: memory.totalGB, color: memory.pressure.color)
                    .frame(height: 36)
            }
            HStack(spacing: 16) {
                legend("Wired", Fmt.gb(memory.wiredGB), memory.pressure.color)
                legend("Compressed", Fmt.bytes(memory.compressedBytes), memory.pressure.color.opacity(0.45))
                legend("Swap", memory.swapTotalBytes == 0 ? "none" : "\(Fmt.gb(memory.swapUsedGB)) of \(Fmt.gb(memory.swapTotalGB))",
                       memory.swapUsedGB > 2 ? .orange : .secondary)
            }
            .font(.caption)
        }
        .glassCard()
    }
    private func legend(_ name: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(name).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}

struct LibraryCard: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(title: "Library", systemImage: "shippingbox")
            if let lib = app.library {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(lib.modelCount)").font(.system(size: 34, weight: .semibold, design: .rounded))
                    Text("models · \(Fmt.bytes(lib.totalBytes))").foregroundStyle(.secondary)
                }
                KindBar(bytesByKind: lib.bytesByKind, total: lib.totalBytes)
                ForEach(lib.volumes, id: \.path) { v in
                    HStack {
                        Image(systemName: "internaldrive").foregroundStyle(.secondary)
                        Text(v.name)
                        Spacer()
                        Text("\(Fmt.bytes(v.freeBytes)) free").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.caption)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .glassCard()
    }
}

/// Disk use split by model kind.
struct KindBar: View {
    let bytesByKind: [String: Int64]
    let total: Int64
    var body: some View {
        let parts = ModelKind.allCases.compactMap { k in bytesByKind[k.rawValue].map { (k, $0) } }
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { k, b in
                        Capsule().fill(k.tint.gradient)
                            .frame(width: max(3, geo.size.width * CGFloat(b) / CGFloat(max(total, 1)) - 2))
                    }
                }
            }
            .frame(height: 10)
            FlowRow(parts.map { k, b in (k, b) })
        }
    }
    private struct FlowRow: View {
        let items: [(ModelKind, Int64)]
        init(_ items: [(ModelKind, Int64)]) { self.items = items }
        var body: some View {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 4) {
                content
            }
            .font(.caption)
        }
        @ViewBuilder private var content: some View {
            ForEach(items, id: \.0) { k, b in
                HStack(spacing: 5) {
                    Circle().fill(k.tint).frame(width: 6, height: 6)
                    Text(k.label).foregroundStyle(.secondary)
                    Text(Fmt.bytes(b)).monospacedDigit()
                }
            }
        }
    }
}

struct RunningEngineCard: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(engine.run?.modelName ?? engine.name).font(.title3.weight(.semibold)).lineLimit(1)
                    Text(engine.name).foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(text: engine.status.label, color: engine.status.color,
                           pulsing: engine.status == .starting || engine.status == .stopping)
            }
            if let web = engine.webURL, let url = URL(string: web) {
                Link(destination: url) { Label("Open \(engine.name) at \(web)", systemImage: "safari") }
            } else if let run = engine.run {
                let endpoint = "http://127.0.0.1:\(run.port)/v1"
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("API").foregroundStyle(.secondary)
                        HStack(spacing: 6) { Text(endpoint).monospaced().textSelection(.enabled); CopyButton(text: endpoint) }
                    }
                    GridRow {
                        Text("Model name").foregroundStyle(.secondary)
                        HStack(spacing: 6) { Text(run.servedModelName).monospaced().textSelection(.enabled); CopyButton(text: run.servedModelName) }
                    }
                    GridRow {
                        Text("Up for").foregroundStyle(.secondary)
                        TimelineView(.periodic(from: .now, by: 30)) { ctx in
                            Text(Fmt.duration(ctx.date.timeIntervalSince(run.startedAt)))
                        }
                    }
                    if let f = engine.footprintBytes {
                        GridRow {
                            Text("Memory").foregroundStyle(.secondary)
                            if let w = engine.weightsBytes, let k = engine.workingBytes, f > k {
                                Text("\(Fmt.bytes(f)) (model \(Fmt.bytes(w)), working \(Fmt.bytes(k)))").monospacedDigit()
                            } else {
                                Text(Fmt.bytes(f)).monospacedDigit()
                            }
                        }
                    }
                    if engine.reportsActivity == true {
                        GridRow {
                            Text("Now").foregroundStyle(.secondary)
                            LiveActivity(engine: engine)
                        }
                    }
                    if let b = app.latestBenchmark(engineID: engine.id, modelID: run.modelID) {
                        GridRow {
                            Text("Benchmark").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(Fmt.tps(b.tokensPerSecond)) · measured \(b.date.formatted(.relative(presentation: .named)))")
                                if let ttft = b.timeToFirstToken {
                                    Text("First token in \(String(format: "%.2f", ttft)) s\(b.promptTokensPerSecond.map { " · prompt read at \(Fmt.tps($0))" } ?? "")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .font(.callout)
            }
            if let why = engine.lastExit {
                Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            }
            HStack {
                if engine.api == .openAI {
                    Button("Benchmark", systemImage: "speedometer") { app.benchmark(engine.id) }
                        .disabled(engine.status != .running || app.runningJobs.contains { $0.kind == "benchmark" })
                }
                Spacer()
                Button("Stop", systemImage: "stop.fill", role: .destructive) { app.stop(engine.id) }
                    .disabled(engine.status == .stopping)
            }
            .controlSize(.large)
        }
        .glassCard()
    }
}

struct QuickStartCard: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(title: "Start a model", systemImage: "play.circle")
            if app.textModels.isEmpty {
                Text(app.loadingModels ? "Looking for models…" : "No runnable language models found. Add a folder in Settings.")
                    .foregroundStyle(.secondary)
            }
            ForEach(app.textModels.prefix(6)) { m in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.name).lineLimit(1)
                        Text([m.parameters, m.quant, Fmt.bytes(m.sizeBytes)].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    StartButton(model: m)
                }
                .padding(.vertical, 2)
            }
        }
        .glassCard()
    }
}

/// Start on the first compatible engine, with the others in a menu.
struct StartButton: View {
    @Environment(AppModel.self) private var app
    let model: ModelRecord
    var body: some View {
        if let first = model.engines.first {
            if model.engines.count > 1 {
                Menu {
                    ForEach(model.engines, id: \.self) { e in
                        Button("Start on \(app.engineName(e))") { app.start(model, on: e) }
                    }
                } label: {
                    Text("Start")
                } primaryAction: {
                    app.start(model, on: first)
                }
                .fixedSize()
                .disabled(app.isBusy)
            } else {
                Button("Start") { app.start(model, on: first) }.disabled(app.isBusy)
            }
        }
    }
}

struct RecentActivityCard: View {
    let jobs: [JobRecord]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(title: "Recent activity", systemImage: "clock.arrow.circlepath")
            if jobs.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
            ForEach(jobs) { JobRow(job: $0) }
        }
        .glassCard()
    }
}

struct JobRow: View {
    let job: JobRecord
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                icon
                Text(job.label).lineLimit(1)
                Spacer()
                if job.status == .running {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(String(format: "%.0f s", job.elapsed())).monospacedDigit().foregroundStyle(.secondary)
                    }
                } else {
                    Text(job.started.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
                }
            }
            if job.status == .running, let p = job.progress {
                ProgressView(value: p).controlSize(.small)
            }
            if let e = job.error {
                Text(expanded ? e : String(e.split(separator: "\n").first ?? ""))
                    .font(.caption.monospaced()).foregroundStyle(.red)
                    .textSelection(.enabled)
                    .onTapGesture { expanded.toggle() }
            }
        }
        .font(.callout)
    }
    @ViewBuilder private var icon: some View {
        switch job.status {
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }
}
