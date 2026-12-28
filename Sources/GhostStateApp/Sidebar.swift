import GhostCore
import SwiftUI

/// The left-hand menu: every screen with its own colour and what is happening there now, then the running model.
/// Plain buttons rather than a `List`, whose selection can only look the way macOS draws it.
struct Sidebar: View {
    @Environment(AppModel.self) private var app
    @Binding var selection: SidebarItem
    @FocusState private var focused: Bool
    /// Room for the longest name with its figure ("Overview", "12.4 GB free").
    static let width: CGFloat = 232

    private var answering: Bool { app.runningEngines.contains { ($0.liveTokensPerSecond ?? 0) > 0.5 } }

    /// Down to just under the window's close, minimize and zoom buttons.
    private static let top: CGFloat = 44

    var body: some View {
        // No scroll view, and the room at the top is ours: under the clear toolbar a scroll view here draws its
        // rows a title bar's height below where it takes clicks. `--check` clicks every row.
        VStack(spacing: 0) {
            Color.clear.frame(height: Self.top)
            // Closer together in a short window with a model running; the smallest window has room for that.
            ViewThatFits(in: .vertical) {
                rows(height: 32, above: 11)
                rows(height: 27, above: 7)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            SidebarStatus().padding(10)
        }
        .ignoresSafeArea(.container, edges: .top)
        .focusable().focused($focused).focusEffectDisabled()
        .onMoveCommand { move in
            let all = SidebarItem.allCases
            guard let i = all.firstIndex(of: selection) else { return }
            if move == .up, i > 0 { selection = all[i - 1] }
            if move == .down, i < all.count - 1 { selection = all[i + 1] }
        }
        .onAppear { app.images.reload(); app.transcribe.loadList() }
        // An answer just ended: count its tokens.
        .onChange(of: answering) { if !answering { Task { await app.refreshActivity() } } }
    }

    private func rows(height: CGFloat, above: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(SidebarItem.groups, id: \.title) { group in
                if !group.title.isEmpty {
                    Text(group.title).font(.caption.weight(.semibold)).foregroundStyle(Spectral.inkTertiary)
                        .padding(.leading, 8).padding(.top, above).padding(.bottom, 3)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(group.items) { item in
                    SidebarRow(item: item, note: note(item), selected: selection == item, height: height) { selection = item }
                }
            }
        }
        .padding(.horizontal, 10)
    }

    /// What a row says at its end. Only what is true now; nothing when there is nothing to say.
    private func note(_ item: SidebarItem) -> SidebarNote? {
        switch item {
        case .overview:
            return app.memoryParts.map { SidebarNote("\(Fmt.memory($0.free)) free") }
        case .models:
            return app.models.isEmpty ? nil : SidebarNote("\(app.models.count)", spoken: "\(app.models.count) models")
        case .discover:
            let n = app.runningJobs.filter { $0.kind == "download" }.count
            return n == 0 ? nil : SidebarNote("\(n) downloading", .live)
        case .chat:
            let texts = Set(app.textModels.map(\.id))
            let run = app.runningEngines.compactMap(\.run).first { texts.contains($0.modelID) }
            return run.map { SidebarNote(ModelNames.title(name: $0.modelName)) }
        case .images:
            if app.images.drawing { return SidebarNote("Drawing", .live) }
            let n = app.images.pictures.count
            return n == 0 ? nil : SidebarNote("\(n)", spoken: n == 1 ? "1 picture" : "\(n) pictures")
        case .transcribe:
            if app.transcribe.working != nil { return SidebarNote("Working", .live) }
            let n = app.transcribe.transcripts.count
            return n == 0 ? nil : SidebarNote("\(n)", spoken: n == 1 ? "1 transcript" : "\(n) transcripts")
        case .compare:
            return nil
        case .connect:
            // Tools that used a model in the last hour, not Ghost State's own screens.
            let since = Date().addingTimeInterval(-3600)
            var tools: [String] = []
            for r in app.requests.prefix(while: { $0.time > since })
            where r.error == nil && !r.tool.hasPrefix("Ghost State") && !["Unknown", "Other"].contains(r.tool) && !tools.contains(r.tool) { tools.append(r.tool) }
            guard let first = tools.first else { return nil }
            return SidebarNote(tools.count == 1 ? first : "\(tools.count) tools", .live, spoken: "used in the last hour by " + tools.joined(separator: ", "))
        case .engines:
            let n = app.updatesAvailable
            return n == 0 ? nil : SidebarNote(n == 1 ? "1 update" : "\(n) updates", .badge)
        case .activity:
            let jobs = app.runningJobs.count
            if jobs > 0 { return SidebarNote("\(jobs) running", .live) }
            let day = Calendar.current.startOfDay(for: Date())
            let n = app.requests.prefix { $0.time >= day }.reduce(0) { $0 + ($1.completionTokens ?? 0) }
            return n == 0 ? nil : SidebarNote("\(Fmt.tokens(n)) tokens", spoken: "\(n) tokens written today")
        }
    }
}

struct SidebarNote: Equatable {
    enum Style { case quiet, live, badge }
    var text: String
    var style: Style
    /// What VoiceOver and the hover say, when the figure alone would not explain itself.
    var spoken: String
    init(_ text: String, _ style: Style = .quiet, spoken: String? = nil) { self.text = text; self.style = style; self.spoken = spoken ?? text }
}

private struct SidebarRow: View {
    let item: SidebarItem
    let note: SidebarNote?
    let selected: Bool
    let height: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: item.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 23, height: 23)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? .white.opacity(0.2) : item.tint))
                Text(item.title).fontWeight(.medium).foregroundStyle(selected ? .white : Spectral.ink).lineLimit(1).fixedSize()
                Spacer(minLength: 4)
                if let note { label(note) }
            }
            .padding(.horizontal, 8).frame(height: height)
            .background {
                if selected { SelectedDots().clipShape(shape) } else if hovering { shape.fill(Spectral.hairline) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(note.map { $0.spoken == $0.text ? "" : $0.spoken.prefix(1).uppercased() + $0.spoken.dropFirst() } ?? "")
        .accessibilityLabel(item.title)
        .accessibilityValue(note?.spoken ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 9, style: .continuous) }

    @ViewBuilder private func label(_ note: SidebarNote) -> some View {
        let text = Text(note.text).font(.caption.weight(note.style == .badge ? .semibold : .regular)).monospacedDigit().lineLimit(1).truncationMode(.middle)
        if selected {
            text.foregroundStyle(.white.opacity(0.9))
        } else if note.style == .badge {
            text.foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(SidebarItem.overview.tint))
        } else {
            text.foregroundStyle(note.style == .live ? Spectral.ok : Spectral.inkSecondary)
        }
    }
}

/// The selected row: cobalt, with the app's dots thickening towards its end, faint enough to read the figure over.
private struct SelectedDots: View {
    var body: some View {
        Canvas { g, size in
            g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(SidebarItem.overview.tint))
            var light = Path(), violet = Path()
            let step: CGFloat = 4
            for c in 0..<Int(size.width / step) {
                for r in 0..<Int(size.height / step) {
                    let h = sin(Double(c) * 12.9898 + Double(r) * 78.233) * 43758.5453, noise = h - floor(h)
                    let u = Double(c) * Double(step) / Double(max(1, size.width))
                    guard noise < u * u * 0.8 else { continue }
                    let dot = CGRect(x: CGFloat(c) * step + 1, y: CGFloat(r) * step + 1, width: 2.4, height: 2.4)
                    if (c * 7 + r * 3) % 5 < 3 { light.addRect(dot) } else { violet.addRect(dot) }
                }
            }
            g.fill(light, with: .color(.white.opacity(0.17)))
            g.fill(violet, with: .color(SidebarItem.models.tint.opacity(0.75)))
        }
        .accessibilityHidden(true)
    }
}

/// Bottom of the sidebar, on every screen: the running model with its speed and a Stop button, and how much
/// memory is left; or what is wrong with the helper.
struct SidebarStatus: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch app.connection {
            case .connected:
                if let e = app.engines.first(where: { $0.status == .starting }) {
                    model(e, detail: "Starting on \(app.engineName(e.id))", mode: .loading(0.5))
                } else if let e = app.runningEngine {
                    let speed = e.liveTokensPerSecond ?? 0, others = app.runningEngines.count - 1
                    model(e, detail: app.engineName(e.id) + (speed > 0.5 ? " · answering" : " · ready") + (others > 0 ? " · \(others) more" : ""),
                          mode: speed > 0.5 ? .generating : .idle)
                    if let trail = app.speedTrail[e.id], let top = trail.max(), top > 0.5 {
                        HStack(alignment: .lastTextBaseline, spacing: 5) {
                            HalftoneSpark(values: Array(repeating: 0, count: max(0, 60 - trail.count)) + trail, maxValue: top).frame(height: 22)
                            Text(String(format: "%.0f", speed)).font(Spectral.number(18)).contentTransition(.numericText())
                            Text("tok/s").font(.caption).foregroundStyle(Spectral.inkSecondary)
                        }
                        .help("Speed over the last 2 minutes")
                    }
                } else {
                    HStack(spacing: 9) {
                        GhostOrb(mode: .stopped, size: 34)
                        Text("No model running").font(.callout).foregroundStyle(Spectral.inkSecondary)
                    }
                }
                if let p = app.memoryParts { MemoryBar(parts: p, height: 11) }
                HStack {
                    if let p = app.memoryParts {
                        Text("\(Fmt.memory(p.free)) free of \(ByteFormat.macMemory(p.total))").font(.caption).foregroundStyle(Spectral.inkSecondary)
                            .monospacedDigit().lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let e = app.engines.first(where: { $0.status == .starting }) ?? app.runningEngine, !e.isTheirs {
                        Button("Stop") { app.stop(e.id) }.controlSize(.small).disabled(e.status == .stopping)
                            .accessibilityLabel("Stop \(e.run?.modelName ?? e.name)")
                    }
                }
            case .connecting:
                StatusPill(text: "Connecting", color: .orange, pulsing: true)
            case .failed:
                StatusPill(text: "Helper unreachable", color: .red, pulsing: true)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Spectral.surface))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Spectral.hairline))
    }

    private func model(_ e: EngineState, detail: String, mode: GhostOrb.Mode) -> some View {
        let name = e.run.map { ModelNames.title(name: $0.modelName) } ?? e.name
        return HStack(spacing: 9) {
            GhostOrb(mode: mode, accent: mode == .generating ? Spectral.mint : Spectral.lilac, size: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle).help(name)
                Text(detail).font(.caption).foregroundStyle(Spectral.inkSecondary).lineLimit(1)
            }
        }
    }
}
