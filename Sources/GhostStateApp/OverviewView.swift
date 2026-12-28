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
                    MemoryTimelineCard()
                    QuickStartCard()
                    ForEach(app.engines.filter { ($0.run != nil || $0.status == .stopping) && $0.status != .starting }) { e in RunningEngineCard(engine: e) }
                    AppsMemoryCard()
                    LibraryCard()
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

/// The top line of an Overview card: its name, and its headline figure on the right.
struct StatHeader<Badge: View>: View {
    let title: String
    let systemImage: String
    let value: String
    let unit: String
    var info = ""
    @ViewBuilder let badge: Badge

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            CardTitle(title: title, systemImage: systemImage).fixedSize()
            badge
            Spacer(minLength: 8)
            // On a narrow window the words go under the figure rather than being cut off.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) { figure; words }
                VStack(alignment: .trailing, spacing: 0) { figure; words }
            }
            .help(info)
        }
    }
    private var figure: some View { Text(value).font(Spectral.number(30)).contentTransition(.numericText()).fixedSize() }
    private var words: some View { Text(unit).font(.callout).foregroundStyle(Spectral.inkSecondary).monospacedDigit().fixedSize() }
}

/// One quiet line at the foot of a card: a name, a figure and a thin bar (swap, a drive).
struct QuietMeter: View {
    let name: String
    let figure: String
    let rest: String
    var tint = Spectral.ink
    let segments: [HalftoneBar.Segment]
    var info = ""
    var warning: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Rectangle().fill(Spectral.hairline).frame(height: 1).padding(.bottom, 5)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(figure).font(.callout.weight(.semibold).monospaced()).foregroundStyle(tint).fixedSize()
                if !rest.isEmpty { Text(rest).font(.caption).foregroundStyle(Spectral.inkTertiary).monospacedDigit().fixedSize() }
            }
            .font(.callout)
            HalftoneBar(segments: segments, height: 8)
            if let warning { Text(warning).font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true) }
        }
        .contentShape(Rectangle())
        .help(info)
        .accessibilityElement(children: .combine)
    }
}

struct LibraryCard: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let lib = app.library {
                StatHeader(title: "Library", systemImage: "shippingbox", value: "\(lib.modelCount)", unit: "\(lib.modelCount == 1 ? "model" : "models"), \(Fmt.disk(lib.totalBytes))") { EmptyView() }
                KindBar(bytesByKind: lib.bytesByKind, total: lib.totalBytes)
                Spacer(minLength: 0)
                ForEach(lib.volumes, id: \.path) { v in
                    let other = max(0, v.totalBytes - v.freeBytes - v.modelBytes), total = Double(max(v.totalBytes, 1))
                    QuietMeter(name: v.name, figure: "\(Fmt.disk(v.freeBytes)) free", rest: "of \(Fmt.disk(v.totalBytes))",
                               segments: [.init(fraction: Double(v.modelBytes) / total, color: Spectral.cobalt), .init(fraction: Double(other) / total, color: Spectral.inkTertiary)],
                               info: "Models \(Fmt.disk(v.modelBytes)) (blue), everything else \(Fmt.disk(other)) (grey), free \(Fmt.disk(v.freeBytes)).")
                }
            } else {
                CardTitle(title: "Library", systemImage: "shippingbox")
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .spectralCard(padding: 20)
    }
}

/// Disk use split by model kind, largest first, as a dot bar with a legend in columns.
struct KindBar: View {
    let bytesByKind: [String: Int64]
    let total: Int64
    var body: some View {
        let parts = ModelKind.allCases.compactMap { k in bytesByKind[k.rawValue].map { (k, $0) } }.sorted { $0.1 > $1.1 }
        VStack(alignment: .leading, spacing: 14) {
            HalftoneBar(segments: parts.map { .init(fraction: Double($0.1) / Double(max(total, 1)), color: $0.0.tint) })
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 16)], spacing: 9) {
                ForEach(parts, id: \.0) { k, b in LegendItem(name: k.label, value: Fmt.disk(b), color: k.tint, info: Self.about(k), spread: true) }
            }
        }
    }
    private static func about(_ k: ModelKind) -> String? {
        switch k {
        case .draft: "Small models that speed up a bigger one. They are not run on their own."
        case .component: "Files used alongside a model, such as the part that lets it see pictures."
        case .embedding: "Models that turn text into numbers, for searching documents or code."
        case .unknown: "Files Ghost State doesn't recognise as a model it can run."
        default: nil
        }
    }
}

/// How to reach a running model directly, and its measurements. What it is doing now is on its card at the top.
struct RunningEngineCard: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Text(engine.run.map { ModelNames.title(name: $0.modelName) } ?? engine.name).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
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
                        Text("API").foregroundStyle(.secondary)
                        HStack(spacing: 6) { Text(endpoint).monospaced().textSelection(.enabled); CopyButton(text: endpoint) }
                    }
                    GridRow {
                        Text("Model name").foregroundStyle(.secondary)
                        HStack(spacing: 6) { Text(run.servedModelName).monospaced().textSelection(.enabled); CopyButton(text: run.servedModelName) }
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
                if !engine.isTheirs {
                    IconAction("Stop \(engine.run?.modelName ?? engine.name)", systemImage: "stop.fill", tint: Spectral.danger, size: 32) { app.stop(engine.id) }
                        .disabled(engine.status == .stopping)
                }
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
                CardTitle(title: "Start a model", systemImage: "play.circle").fixedSize()
                if !app.runningEngines.isEmpty {
                    Text("When another model is running:").font(.callout).foregroundStyle(Spectral.inkSecondary)
                    SegmentChips(options: [(true, "Keep both if they fit"), (false, "Stop the other one")], selection: Binding(
                        get: { app.keepSeveral }, set: { var s = GhostSettings(); s.keepSeveral = $0; app.updateRouter(s) }))
                        .help("Also for tools that ask for a model. A model marked Keep loaded is never stopped.")
                }
                Spacer(minLength: 0)
                Button("All models") { app.linkScreen = .models }.fixedSize()
            }
            if app.textModels.isEmpty {
                Text(app.loadingModels ? "Looking for models…" : "No runnable language models found. Add a folder in Settings.")
                    .foregroundStyle(.secondary)
            }
            let ordered = app.quickStartModels.filter { !app.isRunning($0) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                ForEach(ordered.prefix(8)) { StartTile(model: $0) }
            }
        }
        .glassCard()
    }
}

/// One model to start: its name, what it runs on, whether there is room for it now, and Start.
private struct StartTile: View {
    @Environment(AppModel.self) private var app
    let model: ModelRecord

    var body: some View {
        let apple = model.path.hasPrefix("apple://"), fit = fit
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(ModelNames.title(model)).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                FavoriteStar(model: model)
            }
            .help(model.name)
            Text(apple ? "Built into macOS" : model.isServed ? ModelNames.chip(model) : [app.preferredEngine(model).map(app.engineName) ?? "", ModelNames.size(model), ModelNames.chip(model)].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Spectral.inkSecondary).lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Text(fit.text).font(.callout).foregroundStyle(fit.tint).lineLimit(1).truncationMode(.middle).help(fit.info)
                Spacer(minLength: 0)
                StartButton(model: model, titled: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous).strokeBorder(Spectral.hairline))
    }

    private var fit: (text: String, tint: Color, info: String) {
        if model.isServed { return ("Your server", Spectral.inkSecondary, "It runs where you started it, so it takes no more memory here") }
        if let e = app.startEffect(model) { return (e.short, e.stops ? Spectral.amber : Spectral.ok, e.stops ? "\(e.text) to make room" : "Fits in memory now. \(e.text).") }
        return switch app.fitVerdict(model) {
        case .fits?: ("Fits", Spectral.ok, "Fits in memory now")
        case .tight?: ("Tight", Spectral.amber, "Fits if you close apps")
        case .tooBig?: ("Too big now", Spectral.danger, "More than this Mac can hold right now")
        case nil: ("", Spectral.inkTertiary, "")
        }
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
                .rowInk(on ? Color.yellow : Spectral.inkTertiary)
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
    /// A button that says Start, where there is room for the word.
    var titled = false
    var body: some View {
        if let first = app.preferredEngine(model) {
            let others = model.engines.count > 1 ? " (right-click for other engines)" : ""
            let verb = model.isServed ? "Connect" : "Start"
            let words = model.isServed ? "Connect to \(app.engineName(first))" : "Start \(model.name) on \(app.engineName(first))\(others)"
            Group {
                if titled {
                    Button(verb) { if app.requestStart(model, on: first) { openWindow(id: "main") } }
                        .fixedSize().help(words).accessibilityLabel(words)
                } else {
                    IconAction(words, systemImage: "play.fill", tint: Spectral.mint, size: size) {
                        if app.requestStart(model, on: first) { openWindow(id: "main") }
                    }
                }
            }
            .disabled(app.isEngineBusy)
            .contextMenu {
                ForEach(model.engines, id: \.self) { e in
                    Button("\(verb) \(model.isServed ? "to" : "on") \(app.engineName(e))") { if app.requestStart(model, on: e) { openWindow(id: "main") } }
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
