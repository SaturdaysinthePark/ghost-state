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
                GhostOrb(mode: .stopped, size: 110)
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
                HStack(spacing: 8) {
                    Image(systemName: "sparkle").foregroundStyle(Spectral.mint)
                    Text("\(ModelNames.title(name: run.modelName)) is live on \(app.engineName(engine.id))").font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if generating, let t = engine.liveTokensPerSecond {
                        Text(String(format: "%.0f", t)).font(Spectral.number(small ? 32 : 44)).contentTransition(.numericText())
                        Text("tok/s now").foregroundStyle(Spectral.inkSecondary)
                    } else if let last = engine.lastActive {
                        TimelineView(.periodic(from: .now, by: 30)) { ctx in
                            Text("Idle for " + Fmt.duration(ctx.date.timeIntervalSince(last))).font(.title2.weight(.medium))
                        }
                    } else {
                        Text("Ready").font(.title2.weight(.medium))
                    }
                }
                HStack(spacing: 14) {
                    Label(app.engineName(engine.id), systemImage: "gearshape.2")
                    if let f = engine.footprintBytes { Label(Fmt.memory(f), systemImage: "memorychip") }
                    Label(tools.isEmpty ? "No tools in the last hour" : tools.joined(separator: ", "), systemImage: "point.3.filled.connected.trianglepath.dotted")
                    if app.tuning(run.modelID).keepLoaded == true { Label("Never stops when idle", systemImage: "moon.zzz") }
                    else if let m = app.idleMinutes(for: run.modelID) { Label("Stops after \(m) min idle", systemImage: "moon.zzz") }
                }
                .font(.callout).foregroundStyle(Spectral.inkSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            KeepLoadedButton(modelID: run.modelID)
            IconAction("Stop \(run.modelName)", systemImage: "stop.fill", tint: Spectral.danger) { app.stop(engine.id) }
                .disabled(engine.status == .stopping || app.isEngineBusy)
        }
        .spectralCard(padding: small ? 16 : 22)
        .particleBorder(radius: Spectral.Radius.card)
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

/// Where memory goes: a glowing flow that narrows from installed memory through macOS and apps,
/// the model's weights and its working memory to what is left. Choose a model to preview it:
/// the flow pinches red when it would not fit.
struct MemoryFlow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var whatIf: String = ""
    /// The flow moves for a moment after a figure changes, then holds still.
    @State private var moving = true
    @State private var settleTask: Task<Void, Never>?

    struct Stage { var title: String; var bytes: Double; var color: Color; var detail: String? = nil; var help: String? = nil }
    /// Memory is counted in binary gigabytes, as macOS shows it (a 36 GB Mac has 36 here).
    private let gib = 1_073_741_824.0

    private var stages: (stages: [Stage], left: Double, note: String?) {
        guard let s = app.state else { return ([], 0, nil) }
        let mem = app.memory ?? s.system
        let total = Double(mem.totalBytes), free = Double(mem.availableBytes)
        let engines = app.runningEngines
        let footprint = Double(engines.compactMap(\.footprintBytes).reduce(0, +))
        // What of the model is in memory now (a mixture-of-experts model holds only the experts it has used).
        let weights = min(footprint, Double(engines.compactMap { $0.weightsInMemoryBytes ?? $0.weightsBytes }.reduce(0, +))), working = max(0, footprint - weights)
        let system = max(0, total - free - footprint)
        // "macOS and apps" in two: wired memory no app owns, and the apps (models' pinned weights come off the wired part).
        let split = mem.systemSplit(systemBytes: UInt64(system), modelWeightsBytes: UInt64(weights))
        let systemStage = Stage(title: "macOS and apps", bytes: system, color: Spectral.inkSecondary,
                                detail: "macOS \(Fmt.memory(Int64(split.macOS))) · apps \(Fmt.memory(Int64(split.apps)))",
                                help: "macOS: wired memory for the kernel, graphics and system extensions, which no app owns. Apps: everything else in use, including background processes and memory macOS has compressed.")
        if let m = app.model(id: whatIf), let fit = app.fit(m, context: app.router.routerContextTokens ?? 32768,
                                                              options: LaunchOptions(contextTokens: app.router.routerContextTokens ?? 32768)) {
            let w = Double(fit.weightsBytes), k = Double(fit.contextBytes + fit.overheadBytes)
            let left = total - system - w - k
            let note = left < 0 ? "Needs \(Fmt.memory(Int64(-left))) more: macOS would swap" : "\(Fmt.memory(Int64(left))) would be left"
            return ([Stage(title: "Installed", bytes: total, color: Spectral.cobalt),
                     systemStage,
                     Stage(title: "\(ModelNames.title(m)) weights", bytes: w, color: Spectral.cobalt),
                     Stage(title: "Context and working", bytes: k, color: Spectral.lilac),
                     Stage(title: "Left", bytes: left, color: left < 0 ? Spectral.danger : Spectral.mint)], left, note)
        }
        return ([Stage(title: "Installed", bytes: total, color: Spectral.cobalt),
                 systemStage,
                 Stage(title: engines.count == 1 ? "\(engines[0].run?.modelName ?? "Model") weights" : engines.isEmpty ? "Model weights" : "\(engines.count) models' weights", bytes: weights, color: Spectral.cobalt),
                 Stage(title: "Context and working", bytes: working, color: Spectral.lilac),
                 Stage(title: "Free", bytes: free, color: Spectral.mint)], free, nil)
    }

    var body: some View {
        let st = stages
        VStack(alignment: .leading, spacing: Spectral.Space.l) {
            HStack {
                Text("Where memory goes").font(.title3.weight(.semibold))
                TermHelp(.context, .wired, .pressure)
                Spacer()
                Dropdown([.init(value: "", title: "Now", dividerAfter: true)] + app.textModels.map { .init(value: $0.id, title: "If I start \(ModelNames.line($0))") },
                         selection: $whatIf)
                    .frame(maxWidth: 280)
                if let p = app.memory?.pressure { StatusPill(text: "Pressure: \(p.label)", color: p.color) }
            }
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(st.stages.enumerated()), id: \.offset) { i, s in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.title).font(.caption).foregroundStyle(Spectral.inkSecondary).lineLimit(1).truncationMode(.middle)
                        Text(Fmt.memory(Int64(s.bytes))).font(Spectral.number(17))
                            .foregroundStyle(i == st.stages.count - 1 ? s.color : Spectral.ink)
                        if let d = s.detail {
                            Text(d).font(.caption).foregroundStyle(Spectral.inkTertiary).lineLimit(1)
                        }
                    }
                    .help(s.help ?? "")
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            FlowCanvas(remaining: FlowCanvas.remaining(st.stages, gib: gib), over: st.stages.count == 5 && st.stages[4].bytes < 0,
                       moving: moving && !reduceMotion)
                .equatable()
            .frame(height: 150)
            .onHover { inside in if inside { stir() } }
            .onChange(of: signature(st.stages), initial: true) { stir() }
            .accessibilityElement()
            .accessibilityLabel("Memory flow")
            .accessibilityValue(st.stages.map { "\($0.title) \(String(format: "%.1f", $0.bytes / gib)) gigabytes" }.joined(separator: ", "))
            if let note = st.note {
                Label(note, systemImage: st.left < 0 ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .foregroundStyle(st.left < 0 ? Spectral.danger : Spectral.ok).font(.callout.weight(.medium))
            }
            if let m = app.model(id: whatIf), let fit = app.fit(m, context: app.router.routerContextTokens ?? 32768,
                                                                  options: LaunchOptions(contextTokens: app.router.routerContextTokens ?? 32768)),
               let need = app.shortfall(fit) {
                QuitSuggestion(need: need, fit: fit)
            }
            if let m = app.memory ?? app.state?.system { GPULimitLine(memory: m) }
        }
        .spectralCard(padding: 20)
    }

    /// The figures, rounded to a quarter gigabyte, so ordinary jitter in free memory does not wake it.
    private func signature(_ st: [Stage]) -> [Int] { st.map { Int(($0.bytes / gib * 4).rounded()) } }

    private func stir() {
        moving = true
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { moving = false }
        }
    }

}

/// The flow itself. Its own view, compared by value, so the 2-second state updates redraw it only
/// when a figure moves by a quarter gigabyte or more; and it animates only while `moving`.
struct FlowCanvas: View, Equatable {
    /// What is still available after each stage, in quarter gigabytes.
    let remaining: [Double]
    let over: Bool
    let moving: Bool

    static func remaining(_ st: [MemoryFlow.Stage], gib: Double) -> [Double] {
        guard st.count == 5 else { return [] }
        let total = st[0].bytes
        let raw = [total, total - st[1].bytes, total - st[1].bytes - st[2].bytes, st[4].bytes, st[4].bytes]
        return raw.map { ($0 / gib * 4).rounded() / 4 }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !moving || !Motion.shared.lively)) { ctx in
            Canvas { g, size in draw(g, size: size, t: moving ? ctx.date.timeIntervalSinceReferenceDate : 0) }
        }
    }

    /// Heights: what is still available after each stage (installed, after macOS, after weights,
    /// after working memory), joined by smooth curves and filled with halftone dots.
    private func draw(_ g: GraphicsContext, size: CGSize, t: Double) {
        guard remaining.count == 5, remaining[0] > 0 else { return }
        let total = remaining[0]
        let cols = 5, colW = size.width / CGFloat(cols), mid = size.height / 2, maxH = size.height - 8
        func h(_ v: Double) -> CGFloat { CGFloat(max(0.012, v / total)) * maxH }
        let xs = (0..<cols).map { CGFloat($0) * colW + colW * 0.5 }
        // One closed outline: along the top left to right, then back along the bottom.
        var top = Path(), bottom = Path(), shape = Path()
        func curve(_ path: inout Path, from a: CGPoint, to b: CGPoint) {
            path.addCurve(to: b, control1: CGPoint(x: (a.x + b.x) / 2, y: a.y), control2: CGPoint(x: (a.x + b.x) / 2, y: b.y))
        }
        let tops = [CGPoint(x: 0, y: mid - h(remaining[0]) / 2)] + xs.indices.map { CGPoint(x: xs[$0], y: mid - h(remaining[$0]) / 2) }
            + [CGPoint(x: size.width, y: mid - h(remaining[cols - 1]) / 2)]
        let bottoms = tops.reversed().map { CGPoint(x: $0.x, y: 2 * mid - $0.y) }
        top.move(to: tops[0]); shape.move(to: tops[0])
        for i in 1..<tops.count { curve(&top, from: tops[i - 1], to: tops[i]); curve(&shape, from: tops[i - 1], to: tops[i]) }
        shape.addLine(to: bottoms[0]); bottom.move(to: bottoms[0])
        for i in 1..<bottoms.count { curve(&bottom, from: bottoms[i - 1], to: bottoms[i]); curve(&shape, from: bottoms[i - 1], to: bottoms[i]) }
        shape.closeSubpath()
        // Column guides.
        for i in 1..<cols {
            var line = Path()
            var y: CGFloat = 0
            while y < size.height { line.addRect(CGRect(x: CGFloat(i) * colW, y: y, width: 1, height: 2)); y += 5 }
            g.fill(line, with: .color(Spectral.hairline))
        }
        // Halftone fill, brighter toward the right, with a slow drift and per-dot twinkle.
        var fill = g
        fill.clip(to: shape)
        fill.fill(shape, with: .linearGradient(Gradient(colors: [Spectral.cobalt.opacity(0.10), (over ? Spectral.danger : Spectral.mint).opacity(0.14)]),
                                               startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
        var bright = Path(), soft = Path()
        let drift = CGFloat((t * 6).truncatingRemainder(dividingBy: 4))
        var x: CGFloat = 1
        while x < size.width {
            var y: CGFloat = 1
            while y < size.height {
                let hsh = sin(Double(x) * 12.9898 + Double(y) * 78.233) * 43758.5453
                let r = hsh - floor(hsh)
                let tw = 0.5 + 0.5 * sin(t * 1.6 + r * 40)
                let rect = CGRect(x: x + drift, y: y, width: 2.2, height: 2.2)
                if tw > 0.75 { bright.addRect(rect) } else { soft.addRect(rect) }
                y += 4
            }
            x += 4
        }
        let tint = over ? Spectral.danger : Spectral.mint
        fill.fill(soft, with: .linearGradient(Gradient(colors: [Spectral.cobalt.opacity(0.55), tint.opacity(0.6)]),
                                              startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
        fill.fill(bright, with: .linearGradient(Gradient(colors: [Spectral.lilac, tint, tint]),
                                                startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
        // Glowing edges.
        var glow = g
        glow.addFilter(.shadow(color: tint.opacity(0.7), radius: 6))
        glow.stroke(top, with: .linearGradient(Gradient(colors: [Spectral.cobalt, tint]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)), lineWidth: 1.4)
        glow.stroke(bottom, with: .linearGradient(Gradient(colors: [tint, Spectral.cobalt]), startPoint: CGPoint(x: size.width, y: 0), endPoint: .zero), lineWidth: 1.4)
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
