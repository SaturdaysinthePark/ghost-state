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
                    if let w = app.state?.waiting, !w.isEmpty { WaitingBanner(waiting: w) }
                    if let p = app.pressureNotice { PressureBanner(notice: p) }
                    OverviewHero()
                    ForEach(app.engines.filter { ($0.run != nil || $0.status != .stopped) && $0.status != .starting }) { e in
                        RunningEngineCard(engine: e)
                    }
                    if app.runningEngine == nil { QuickStartCard() }
                    MemoryFlow()
                    AppsMemoryCard()
                    HStack(alignment: .top, spacing: 16) {
                        MemoryCard(memory: app.memory ?? s.system, history: app.memoryHistory, modelRunning: app.runningEngine != nil)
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
                Text("Ghost State's background helper is not answering. It retries automatically; if this lasts more than a minute, quit Ghost State (models keep running) and open it again.")
                    .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .glassCard()
    }
}

struct MemoryCard: View {
    let memory: MemoryInfo
    let history: [Double]
    var modelRunning = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                CardTitle(title: "Memory", systemImage: "memorychip")
                Spacer()
                StatusPill(text: memory.pressure.label, color: memory.pressure.color)
                    .help("Memory pressure, as macOS reports it")
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f", memory.availableGB)).font(Spectral.number(36)).contentTransition(.numericText())
                Text("GB free of \(Int(memory.totalGB.rounded()))").foregroundStyle(Spectral.inkSecondary)
            }
            MemoryBar(memory: memory)
            FlowRow(spacing: 14) {
                // A running model's weights are held by the GPU, which macOS counts as wired.
                LegendItem(name: modelRunning ? "Wired (incl. the model)" : "Wired", value: Fmt.gb(memory.wiredGB), color: Spectral.lilac)
                LegendItem(name: "Compressed", value: Fmt.bytes(memory.compressedBytes), color: Spectral.amber)
                LegendItem(name: "Apps", value: Fmt.gb(appsGB), color: Spectral.cobalt)
            }
            SwapGauge(memory: memory)
            if history.count >= 3 {
                VStack(alignment: .leading, spacing: 4) {
                    HalftoneSpark(values: history, maxValue: memory.totalGB, color: memory.pressure.color).frame(height: 56)
                    Text("Free memory, last few minutes").font(.caption2).foregroundStyle(Spectral.inkTertiary)
                }
            }
        }
        .spectralCard(padding: 20)
    }
    private var appsGB: Double {
        max(0, memory.totalGB - memory.availableGB - memory.wiredGB - Double(memory.compressedBytes) / 1_073_741_824)
    }
}

/// Swap: memory macOS has moved to disk. Its own bar, because it is what makes a Mac feel slow:
/// a little is normal, a lot means apps and the model wait on the disk.
struct SwapGauge: View {
    let memory: MemoryInfo
    var body: some View {
        let used = Double(memory.swapUsedBytes), total = Double(max(memory.swapTotalBytes, 1))
        let gb = used / 1_073_741_824
        let color: Color = gb >= 8 ? Spectral.danger : gb >= 2 ? Spectral.amber : Spectral.ok
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Swap").font(.callout.weight(.semibold))
                Text("memory moved to disk").font(.caption).foregroundStyle(Spectral.inkTertiary)
                Spacer()
                Text(memory.swapTotalBytes == 0 ? "None" : "\(Fmt.gb(memory.swapUsedGB)) of \(Fmt.gb(memory.swapTotalGB))")
                    .font(.callout.monospaced()).foregroundStyle(gb >= 2 ? color : Spectral.ink)
            }
            if memory.swapTotalBytes > 0 {
                HalftoneBar(segments: [.init(fraction: used / total, color: color)], height: 10)
            }
            if gb >= 2 {
                Text(gb >= 8
                     ? "A lot is on disk, so switching apps and the model's answers will be slow. Stopping the model, a shorter context, or quitting apps you are not using brings it back."
                     : "Some memory is on disk. Fine for now; if the Mac feels slow, quit apps you are not using.")
                    .font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct LibraryCard: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardTitle(title: "Library", systemImage: "shippingbox")
            if let lib = app.library {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(lib.modelCount)").font(Spectral.number(36))
                    Text(lib.modelCount == 1 ? "model" : "models").foregroundStyle(Spectral.inkSecondary)
                    Text("· \(Fmt.bytes(lib.totalBytes))").foregroundStyle(Spectral.inkSecondary).monospacedDigit()
                }
                KindBar(bytesByKind: lib.bytesByKind, total: lib.totalBytes)
                ForEach(lib.volumes, id: \.path) { v in VolumeRow(volume: v) }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .spectralCard(padding: 20)
    }
}

/// One disk: how full it is, with the models on it picked out.
struct VolumeRow: View {
    let volume: VolumeUsage
    var body: some View {
        let total = max(Double(volume.totalBytes), 1)
        let used = Double(volume.totalBytes - volume.freeBytes) / total, models = Double(volume.modelBytes) / total
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "internaldrive").foregroundStyle(Spectral.inkTertiary)
                Text(volume.name).foregroundStyle(Spectral.ink)
                Spacer()
                Text("\(Fmt.bytes(volume.freeBytes)) free").monospacedDigit().foregroundStyle(Spectral.inkSecondary)
            }
            .font(.caption)
            HalftoneBar(segments: [.init(fraction: models, color: Spectral.cobalt),
                                   .init(fraction: max(0, used - models), color: Spectral.inkSecondary)], height: 6)
        }
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(volume.name): \(Fmt.bytes(volume.freeBytes)) free, models use \(Fmt.bytes(volume.modelBytes))")
    }
}

/// Disk use split by model kind, as a dot bar with a legend.
struct KindBar: View {
    let bytesByKind: [String: Int64]
    let total: Int64
    var body: some View {
        let parts = ModelKind.allCases.compactMap { k in bytesByKind[k.rawValue].map { (k, $0) } }
        VStack(alignment: .leading, spacing: 10) {
            HalftoneBar(segments: parts.map { .init(fraction: Double($0.1) / Double(max(total, 1)), color: $0.0.tint) })
            FlowRow(spacing: 14) {
                ForEach(parts, id: \.0) { k, b in LegendItem(name: k.label, value: Fmt.bytes(b), color: k.tint) }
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
                    Text(engine.run?.modelName ?? engine.name).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Label("On \(engine.name)", systemImage: "gearshape.2").foregroundStyle(Spectral.inkSecondary)
                }
                Spacer()
                StatusPill(text: engine.status == .running ? "Running on \(engine.name)" : engine.status.label, color: engine.status.color,
                           pulsing: engine.status == .starting || engine.status == .stopping)
            }
            if let web = engine.webURL, let url = URL(string: web) {
                Link(destination: url) { Label("Open \(engine.name) at \(web)", systemImage: "safari") }
            } else if let run = engine.run {
                let endpoint = "http://127.0.0.1:\(run.port)/v1"
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("Engine").foregroundStyle(.secondary)
                        Text(engine.name).fontWeight(.semibold)
                    }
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
                Spacer()
                if engine.api == .openAI {
                    IconAction("Benchmark \(engine.run?.modelName ?? engine.name)", systemImage: "speedometer", tint: Spectral.cyan, size: 32) { app.benchmark(engine.id) }
                        .disabled(engine.status != .running || app.runningJobs.contains { $0.kind == "benchmark" })
                }
                IconAction("Stop \(engine.run?.modelName ?? engine.name)", systemImage: "stop.fill", tint: Spectral.danger, size: 32) { app.stop(engine.id) }
                    .disabled(engine.status == .stopping)
            }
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

/// Start on the first compatible engine. Every start button looks the same; when a model runs on
/// more than one engine, the others are in its right-click menu.
struct StartButton: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow   // the preview shows in the main window, also when started from the menu bar
    let model: ModelRecord
    var size: CGFloat = 28
    var body: some View {
        if let first = app.preferredEngine(model) {
            let others = model.engines.count > 1 ? " (right-click for other engines)" : ""
            IconAction("Start \(model.name) on \(app.engineName(first))\(others)", systemImage: "play.fill", tint: Spectral.mint, size: size) {
                if app.requestStart(model, on: first) { openWindow(id: "main") }
            }
            .disabled(app.isBusy)
            .contextMenu {
                ForEach(model.engines, id: \.self) { e in
                    Button("Start on \(app.engineName(e))") { if app.requestStart(model, on: e) { openWindow(id: "main") } }
                }
            }
        }
    }
}

struct RecentActivityCard: View {
    @Environment(AppModel.self) private var app
    let jobs: [JobRecord]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardTitle(title: "Recent activity", systemImage: "clock.arrow.circlepath")
                Spacer()
                Button { app.linkScreen = .activity } label: {
                    HStack(spacing: 4) { Text("See all"); Image(systemName: "arrow.right") }.font(.callout)
                }
                .buttonStyle(.plain).foregroundStyle(Spectral.cobalt)
            }
            if jobs.isEmpty { Text("Nothing yet.").foregroundStyle(Spectral.inkSecondary) }
            VStack(spacing: 0) {
                ForEach(Array(jobs.enumerated()), id: \.element.id) { i, job in
                    if i > 0 { Rectangle().fill(Spectral.hairline).frame(height: 1) }
                    JobRow(job: job).padding(.vertical, 8)
                }
            }
        }
        .spectralCard(padding: 20)
    }
}

struct JobRow: View {
    let job: JobRecord
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                icon.frame(width: 22, height: 22)
                Text(job.label).lineLimit(1).truncationMode(.middle).foregroundStyle(Spectral.ink)
                Spacer()
                if job.status == .running {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(Fmt.duration(job.elapsed())).font(.callout.monospaced()).foregroundStyle(Spectral.inkSecondary)
                    }
                } else {
                    Text(job.started.formatted(date: .omitted, time: .shortened))
                        .font(.callout.monospaced()).foregroundStyle(Spectral.inkTertiary)
                }
            }
            if job.status == .running, let p = job.progress {
                PixelProgress(value: p).frame(height: 8).padding(.leading, 32)
            }
            if let e = job.error {
                Text(expanded ? e : String(e.split(separator: "\n").first ?? ""))
                    .font(.caption.monospaced()).foregroundStyle(Spectral.danger)
                    .textSelection(.enabled)
                    .padding(.leading, 32)
                    .onTapGesture { expanded.toggle() }
            }
        }
        .font(.callout)
    }
    @ViewBuilder private var icon: some View {
        switch job.status {
        case .running: ProgressView().controlSize(.small)
        case .done: glyph("checkmark", Spectral.ok)
        case .failed: glyph(job.error == "Cancelled" ? "minus" : "exclamationmark", job.error == "Cancelled" ? Spectral.inkTertiary : Spectral.danger)
        }
    }
    private func glyph(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).font(.system(size: 10, weight: .heavy)).foregroundStyle(color)
            .frame(width: 22, height: 22).background(Circle().fill(color.opacity(0.14)))
    }
}
