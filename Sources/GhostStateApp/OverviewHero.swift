import GhostCore
import SwiftUI

/// Top of the Overview: the ghost, and what it is doing. Live (with a circulating particle border)
/// when a model is loaded, staged while one starts, and a short list of models to start otherwise.
struct OverviewHero: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let starting = app.engines.first { $0.status == .starting }
        let live = app.runningEngines.filter { $0.status != .starting }
        if starting != nil || !live.isEmpty {
            // A card for each model in memory (0.2, several at once).
            VStack(spacing: 12) {
                if let starting { StartingCard(engine: starting) }
                ForEach(live) { e in if let run = e.run { LiveCard(engine: e, run: run, small: live.count > 1) } }
            }
        } else {
            HStack(alignment: .center, spacing: 20) {
                GhostOrb(mode: .stopped, size: app.everStarted && app.everConnected ? 64 : 110)
                VStack(alignment: .leading, spacing: 10) {
                    Text("No model running").font(.title2.weight(.semibold))
                    // Until both have happened once, the empty hero is the way in (UX O2).
                    if app.everStarted && app.everConnected {
                        Text("Start one below").help("Or point a tool at the router: it starts the model a request names.")
                            .foregroundStyle(Spectral.inkSecondary)
                    } else {
                        NextStep(number: 1, title: "Start a model", detail: "Pick one below that fits; it loads in a few seconds.",
                                 done: app.everStarted, action: nil)
                        NextStep(number: 2, title: "Connect a tool", detail: "Point Claude Code, OpenCode or another app at Ghost State.",
                                 done: app.everConnected, action: ("Set Up", { app.linkScreen = .connect }))
                    }
                }
                Spacer()
            }
            .spectralCard(padding: 20)
        }
    }
}

/// The loaded model: speed now in large digits, who is using it, when it stops if idle.
struct LiveCard: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState
    let run: EngineRun
    /// Less tall, when it is one of several.
    var small = false

    private var generating: Bool { (engine.liveTokensPerSecond ?? 0) > 0.5 }
    private var tools: [String] {
        let since = Date().addingTimeInterval(-3600)
        return Array(Set(app.requests.filter { $0.model == run.modelName && $0.time > since }.map(\.tool))).sorted()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 22) {
            GhostOrb(mode: generating ? .generating : .idle, accent: generating ? Spectral.mint : Spectral.lilac, size: small ? 84 : 120)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(ModelNames.title(name: run.modelName)).font(.title2.weight(.semibold)).lineLimit(1).truncationMode(.middle).help(run.modelName)
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        Text([app.engineName(engine.id), run.options.contextTokens.map { "\(Fmt.tokens($0)) context" } ?? "", engine.isTheirs ? "a server you run" : "up \(Fmt.duration(ctx.date.timeIntervalSince(run.startedAt)))"]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                    .foregroundStyle(Spectral.inkSecondary).lineLimit(1)
                }
                Group {
                    if generating {
                        Text("Answering")
                    } else if let last = engine.lastActive {
                        TimelineView(.periodic(from: .now, by: 30)) { ctx in Text("Idle for " + Fmt.duration(ctx.date.timeIntervalSince(last))) }
                    } else {
                        Text("Ready")
                    }
                }
                .font(.title3)
                HStack(spacing: 14) {
                    if let f = engine.footprintBytes { Label(Fmt.memory(f), systemImage: "memorychip") }
                    Label(tools.isEmpty ? "No tools in the last hour" : tools.joined(separator: ", "), systemImage: "point.3.filled.connected.trianglepath.dotted")
                    if engine.isTheirs { EmptyView() }
                    else if app.tuning(run.modelID).keepLoaded == true { Label("Never stops when idle", systemImage: "moon.zzz") }
                    else if let m = app.idleMinutes(for: run.modelID) { Label("Stops after \(m) min idle", systemImage: "moon.zzz") }
                }
                .font(.callout).foregroundStyle(Spectral.inkSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let trail = app.speedTrail[engine.id], let top = trail.max(), top > 0.5 {
                HStack(alignment: .bottom, spacing: 14) {
                    HalftoneSpark(values: Array(repeating: 0, count: max(0, 60 - trail.count)) + trail, maxValue: top)
                        .frame(minWidth: 80, idealWidth: 200, maxWidth: 240).frame(height: small ? 40 : 56)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(String(format: "%.0f", engine.liveTokensPerSecond ?? 0)).font(Spectral.number(small ? 30 : 40)).contentTransition(.numericText())
                        Text("tok/s").font(.callout).foregroundStyle(Spectral.inkSecondary)
                    }
                    .fixedSize()
                }
                .help("Speed over the last 2 minutes")
            }
            VStack(alignment: .trailing, spacing: 8) {
                if engine.isTheirs { StatusPill(text: "Connected", color: Spectral.ok).help("You start and stop this server") }
                else {
                    Button("Stop") { app.stop(engine.id) }.accessibilityLabel("Stop \(run.modelName)")
                        .disabled(engine.status == .stopping || app.isEngineBusy)
                    KeepLoadedButton(modelID: run.modelID)
                }
            }
            .fixedSize()
        }
        .spectralCard(padding: small ? 16 : 22)
        .particleBorder(radius: Spectral.Radius.card, moving: generating)
        .animation(Spectral.settle, value: generating)
        .accessibilityElement(children: .contain)
    }
}

/// Marks a model to stay in memory: not stopped to make room for another, nor for being idle.
struct KeepLoadedButton: View {
    @Environment(AppModel.self) private var app
    let modelID: String
    var body: some View {
        let on = app.tuning(modelID).keepLoaded == true
        Button { app.setTuning(modelID) { $0.keepLoaded = on ? nil : true } } label: {
            Label("Keep loaded", systemImage: on ? "pin.fill" : "pin").font(.callout.weight(on ? .semibold : .regular))
                .padding(.horizontal, 11).padding(.vertical, 5)
                .foregroundStyle(on ? Spectral.surface : Spectral.inkSecondary)
                .background(Capsule().fill(on ? Spectral.ink : Spectral.inset))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(on ? "Stays in memory until you stop it. Click to let Ghost State stop it for another model or when idle."
                 : "Keep it in memory: not stopped to make room for another model, nor for being idle")
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

/// A model starting: stages stack up as they finish, with the engine's own log line.
struct StartingCard: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState
    @State private var logLine = ""
    @State private var began = Date()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let elapsed = ctx.date.timeIntervalSince(began)
            // Expected load time: reading the weights at about 2.5 GB/s, plus a few seconds to warm up.
            let weights = Double(engine.run?.weightsBytes ?? 4_000_000_000)
            let expected = max(3, weights / 2.5e9 + 3)
            let p = min(0.95, elapsed / expected)
            HStack(alignment: .center, spacing: 22) {
                GhostOrb(mode: .loading(p), size: 110)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Starting \(engine.run.map { ModelNames.title(name: $0.modelName) } ?? "a model") on \(engine.name)").font(.title3.weight(.semibold))
                        Spacer()
                        // A big model started by mistake: stop it before it fills memory.
                        Button("Cancel") { app.stop(engine.id) }
                            .help("Stops \(engine.name) and frees what it has loaded so far")
                    }
                    StagedLoader(stages: [
                        .init(title: "Preparing the engine", done: elapsed > 1),
                        .init(title: "Loading the weights into memory", done: p > 0.7),
                        .init(title: "Warming up", done: false),
                    ], progress: p, detail: logLine, elapsed: elapsed)
                }
            }
        }
        .spectralCard(padding: 20)
        .task(id: engine.run?.startedAt) {
            began = engine.run?.startedAt ?? Date()
            while !Task.isCancelled {
                let log = await app.logs(engine.id, lines: 3)
                if let last = log.split(separator: "\n").last { logLine = String(last) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// One of the first-run steps on the empty Overview: a number, or a tick once done.
private struct NextStep: View {
    let number: Int
    let title: String
    let detail: String
    let done: Bool
    let action: (String, () -> Void)?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            ZStack {
                Circle().fill(done ? Spectral.ok : Spectral.cobalt.opacity(0.15)).frame(width: 22, height: 22)
                if done { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white) }
                else { Text("\(number)").font(.caption.weight(.bold)).foregroundStyle(Spectral.cobalt) }
            }
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold)).strikethrough(done, color: Spectral.inkTertiary)
                    .foregroundStyle(done ? Spectral.inkTertiary : Spectral.ink)
                if !done { Text(detail).font(.caption).foregroundStyle(Spectral.inkSecondary) }
            }
            if let action, !done { Button(action.0, action: action.1).controlSize(.small) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number), \(title)\(done ? ", done" : "")")
    }
}
