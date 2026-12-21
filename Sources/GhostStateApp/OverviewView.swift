import GhostCore
import SwiftUI

/// The first screen: memory, what is running, and what happened recently.
struct OverviewView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let u = app.update { UpdateRow(release: u).glassCard(cornerRadius: 14, padding: 12) }
                if let s = app.state {
                    CrashBanner()
                    if let n = app.idleNotice { IdleBanner(notice: n) }
                    if let w = app.state?.waiting, !w.isEmpty { WaitingBanner(waiting: w) }
                    if let p = app.pressureNotice { PressureBanner(notice: p) }
                    OverviewHero()
                    // With several running, the start list comes before each one's details, not a page below them.
                    let running = app.engines.filter { ($0.run != nil || $0.status == .stopping) && $0.status != .starting }
                    if running.count > 1 { QuickStartCard() }
                    ForEach(running) { e in RunningEngineCard(engine: e) }
                    if running.count <= 1 { QuickStartCard() }
                    // Side by side at the same height: the headline numbers first.
                    HStack(alignment: .top, spacing: 16) {
                        MemoryCard(memory: app.memory ?? s.system, modelRunning: app.runningEngine != nil)
                        LibraryCard()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    MemoryFlow()
                    AppsMemoryCard()
                    HistoryChart()
                    RecentActivityCard(jobs: Array(s.jobs.prefix(6)))
                } else {
                    ConnectionCard()
                }
            }
            .padding(Spectral.pageInset)
            .frame(maxWidth: Spectral.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .solidHeader()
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
                Text("It holds \(Fmt.memory(Int64(notice.gigabytes * 1_073_741_824)))\(notice.pressure ? " while memory is short" : ""). The router starts it again on the next request.")
                    .font(.caption).foregroundStyle(Spectral.inkSecondary)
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
    var modelRunning = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                CardTitle(title: "Memory", systemImage: "memorychip")
                TermHelp(.wired, .compressed, .swap, .pressure)
                Spacer()
                StatusPill(text: memory.pressure.label, color: memory.pressure.color)
                    .help("Memory pressure, as macOS reports it")
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(String(format: "%.1f", memory.availableGB)).font(Spectral.number(36)).contentTransition(.numericText())
                    Text("GB free of \(Int(memory.totalGB.rounded())) GB").foregroundStyle(Spectral.inkSecondary)
                    if let limit = memory.gpuLimitBytes {
                        Text("GPU limit \(GPULimitText.gb(limit))").font(.caption).foregroundStyle(Spectral.inkTertiary).lineLimit(1)
                            .help("The most macOS lets models hold on the GPU at once. \(GPULimitText.detail(memory)) Details are under Where memory goes; Settings can change it.")
                    }
                }
                Text("Free is what Activity Monitor leaves: room for a model or more apps. It includes file cache, which macOS gives back as soon as something needs it.")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary)
            }
            // One bar for all of it, in the legend's order; the empty dots are the free part.
            MemoryBar(memory: memory)
            FlowRow(spacing: 14) {
                // A running model's weights are held by the GPU, which macOS counts as wired.
                LegendItem(name: modelRunning ? "macOS and the model" : "macOS (wired)", value: Fmt.memory(memory.wiredBytes), color: Spectral.lilac)
                LegendItem(name: "Apps (in memory now)", value: Fmt.memory(Int64(appsGB * 1_073_741_824)), color: Spectral.cobalt)
                LegendItem(name: "Compressed", value: Fmt.memory(memory.compressedBytes), color: Spectral.cobalt, sparse: true)
                LegendItem(name: "Free", value: Fmt.memory(memory.availableBytes), color: Spectral.hairline)
            }
            Spacer(minLength: 0)
            SwapLine(memory: memory)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .spectralCard(padding: 20)
    }
    private var appsGB: Double {
        max(0, memory.totalGB - memory.availableGB - memory.wiredGB - Double(memory.compressedBytes) / 1_073_741_824)
    }
}

/// Swap: memory macOS has moved to disk, with its own bar. It is what makes a Mac feel slow, so it
/// turns amber, then red, and says what to do once there is a lot.
struct SwapLine: View {
    let memory: MemoryInfo
    var body: some View {
        let gb = memory.swapUsedGB
        let color: Color = gb >= 8 ? Spectral.danger : gb >= 2 ? Spectral.amber : Spectral.ok
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "externaldrive").foregroundStyle(Spectral.inkTertiary)
                Text("Swap").font(.callout.weight(.semibold))
                // The explanation gives way first; the figure never truncates (UX O4).
                ViewThatFits(in: .horizontal) {
                    Text("memory moved to disk").font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
                .help("Memory macOS has moved to disk")
                Spacer(minLength: 4)
                Text(memory.swapTotalBytes == 0 ? "None" : "\(Fmt.memory(memory.swapUsedBytes)) of \(Fmt.memory(memory.swapTotalBytes))")
                    .font(.callout.monospaced()).foregroundStyle(gb >= 2 ? color : Spectral.ink)
                    .fixedSize().layoutPriority(1)
            }
            if memory.swapTotalBytes > 0 {
                HalftoneBar(segments: [.init(fraction: Double(memory.swapUsedBytes) / Double(max(memory.swapTotalBytes, 1)), color: color)], height: 10)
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
                    Text("· \(Fmt.disk(lib.totalBytes))").foregroundStyle(Spectral.inkSecondary).monospacedDigit()
                }
                KindBar(bytesByKind: lib.bytesByKind, total: lib.totalBytes)
                Spacer(minLength: 0)
                // Each drive in its own inset box, like Swap beside it.
                ForEach(lib.volumes, id: \.path) { v in
                    DriveCapacity(volume: v)
                        .padding(12)
                        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .spectralCard(padding: 20)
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
                ForEach(parts, id: \.0) { k, b in LegendItem(name: k.label, value: Fmt.disk(b), color: k.tint) }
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
                    Text(engine.run.map { ModelNames.title(name: $0.modelName) } ?? engine.name).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Label("On \(engine.name)", systemImage: "gearshape.2").foregroundStyle(Spectral.inkSecondary)
                }
                Spacer()
                StatusPill(text: engine.status == .running ? "Running on \(engine.name)" : engine.statusLabel, color: engine.status.color,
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
                            if let m = engine.weightsInMemoryBytes, let k = engine.workingBytes, let w = engine.weightsBytes, m > 0, Double(m) < 0.9 * Double(w) {
                                // A mixture-of-experts model holds only the experts it has used so far.
                                Text("\(Fmt.memory(f)) (model \(Fmt.memory(m)) of \(Fmt.memory(w)) in memory, working \(Fmt.memory(k)))").monospacedDigit()
                                    .help("Only the parts of the model it has used so far are in memory. The rest is read from disk when needed.")
                            } else if let w = engine.weightsBytes, let k = engine.workingBytes, f > k {
                                Text("\(Fmt.memory(f)) (model \(Fmt.memory(w)), working \(Fmt.memory(k)))").monospacedDigit()
                            } else {
                                Text(Fmt.memory(f)).monospacedDigit()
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
            HStack(spacing: 8) {
                CardTitle(title: "Start a model", systemImage: "play.circle")
                if !app.runningEngines.isEmpty {
                    Text("When another model is running:").font(.callout).foregroundStyle(Spectral.inkSecondary)
                    SegmentChips(options: [(true, "Keep both if they fit"), (false, "Stop the other one")], selection: Binding(
                        get: { app.keepSeveral }, set: { var s = GhostSettings(); s.keepSeveral = $0; app.updateRouter(s) }))
                        .help("Also for tools that ask for a model. A model marked Keep loaded is never stopped.")
                }
            }
            if app.textModels.isEmpty {
                Text(app.loadingModels ? "Looking for models…" : "No runnable language models found. Add a folder in Settings.")
                    .foregroundStyle(.secondary)
            }
            let ordered = app.quickStartModels.filter { !app.isRunning($0) }
            ForEach(ordered.prefix(6)) { m in
                HStack {
                    FavoriteStar(model: m)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ModelNames.title(m)).lineLimit(1).truncationMode(.middle).help(m.name)
                        Text([m.parameters, ModelNames.chip(m), m.sizeBytes > 0 ? ModelNames.size(m) : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let effect = app.startEffect(m) {
                        Text(effect.text).font(.callout).foregroundStyle(effect.stops ? Spectral.amber : Spectral.ok).lineLimit(1)
                    }
                    StartButton(model: m)
                }
                .padding(.vertical, 2)
            }
            if ordered.count > 6 {
                Button("Show all \(ordered.count) models") { app.linkScreen = .models }
                    .buttonStyle(.link).font(.callout)
            }
        }
        .glassCard()
    }
}

/// A star that marks a model as a favorite: favorites lead the quick-start lists.
struct FavoriteStar: View {
    @Environment(AppModel.self) private var app
    let model: ModelRecord
    var body: some View {
        let on = app.isFavorite(model)
        Button { app.toggleFavorite(model) } label: {
            Image(systemName: on ? "star.fill" : "star")
                .foregroundStyle(on ? Color.yellow : Spectral.inkTertiary)
                .frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(on ? "Remove from favorites" : "Add to favorites: favorites come first when you start a model")
        .accessibilityLabel(on ? "Remove \(model.name) from favorites" : "Add \(model.name) to favorites")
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
            .disabled(app.isEngineBusy)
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
    @Environment(AppModel.self) private var app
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
                if job.kind == "start", let failure = job.failure, failure.reason.offersEngineUpdate,
                   let engine = app.engines.first(where: { $0.id == failure.engineID }) {
                    EngineFixRow(engine: engine, failure: failure).padding(.leading, 32)
                }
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

/// Under a failed start the engine's age explains: start without vision, or check for a newer engine and update it from here.
struct EngineFixRow: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState
    let failure: JobFailure
    @State private var confirm = false
    @State private var checked = false
    @State private var updated = false
    @State private var startedWithoutVision = false

    /// The model that failed to start.
    private var model: ModelRecord? { failure.modelID.flatMap(app.model(id:)) }

    var body: some View {
        let v = app.version(engine.id)
        let updating = app.runningJobs.contains { $0.kind == "update" && $0.label.hasSuffix(engine.name) }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if failure.reason.offersVisionOff, let model {
                    if startedWithoutVision {
                        Text("Starting \(model.name) without vision…").foregroundStyle(Spectral.inkSecondary)
                    } else {
                        Button("Start without vision") {
                            startedWithoutVision = true
                            app.start(model, on: engine.id, options: LaunchOptions(vision: false))
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small).disabled(app.isEngineBusy || engine.run != nil)
                    }
                }
                if updating {
                    ProgressView().controlSize(.small)
                    Text("Updating \(engine.name)…").foregroundStyle(Spectral.inkSecondary)
                } else if v?.updateAvailable == true {
                    Button("Update \(engine.name) to \(v?.latest ?? "the latest")…") { confirm = true }
                        .buttonStyle(.bordered).controlSize(.small).disabled(engine.run != nil || app.isEngineWorkBusy)
                } else if !updated && !(checked && v?.installed != nil) {
                    Button(app.checkingVersions ? "Checking…" : "Check for a \(engine.name) update") {
                        Task { await app.refreshVersions(force: true); checked = true }
                    }
                    .buttonStyle(.bordered).controlSize(.small).disabled(app.checkingVersions)
                }
                Button("Open Engines") { app.linkScreen = .engines }.buttonStyle(.borderless).foregroundStyle(Spectral.cobalt)
            }
            if updated && !updating && v?.updateAvailable != true {
                Text("\(engine.name) is updated. Start the model again.").foregroundStyle(Spectral.ok)
            } else if checked, !updating, v?.updateAvailable != true, let installed = v?.installed {
                Text("\(engine.name) \(installed) is already the latest, so it cannot run this part of the model yet.")
                    .foregroundStyle(Spectral.inkSecondary)
            }
        }
        .font(.callout)
        .alert("Update \(engine.name) to \(v?.latest ?? "the latest version")?", isPresented: $confirm) {
            Button("Update") { updated = true; app.updateEngine(engine.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Ghost State will run:\n\(app.engineUpdateCommand(engine.id))\n\nIt downloads the new version from the same place it came from. Your models are not touched.")
        }
    }
}
