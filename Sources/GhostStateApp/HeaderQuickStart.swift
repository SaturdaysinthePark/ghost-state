import GhostCore
import SwiftUI

/// In the window's toolbar: what is running (with its engine and a Stop button), or a menu to
/// start a model, marked by whether each fits right now. Plus ⌘K.
struct HeaderQuickStart: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            if let e = app.runningEngine, let run = e.run {
                let generating = (e.liveTokensPerSecond ?? 0) > 0.5
                HStack(spacing: 8) {
                    GhostOrb(mode: e.status == .starting ? .loading(0.5) : generating ? .generating : .idle,
                             accent: generating ? Spectral.mint : Spectral.lilac, size: 20)
                    VStack(alignment: .leading, spacing: 0) {
                        let more = app.runningEngines.count - 1
                        Text(run.modelName + (more > 0 ? "  +\(more)" : "")).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                            .help(app.runningEngines.compactMap { $0.run?.modelName }.joined(separator: "\n"))
                        Text(e.status == .starting ? "Starting on \(e.name)…"
                             : generating ? "\(Int(e.liveTokensPerSecond ?? 0)) tok/s on \(e.name)" : "Ready on \(e.name)")
                            .font(.caption).foregroundStyle(Spectral.inkSecondary).lineLimit(1)
                    }
                    .frame(maxWidth: 240, alignment: .leading)
                    IconAction("Stop \(run.modelName)", systemImage: "stop.fill", tint: Spectral.danger, size: 22) { app.stop(e.id) }
                        .disabled(e.status == .stopping)
                }
                .padding(.leading, 6).padding(.trailing, 4).padding(.vertical, 3)
                .background(Capsule().fill(Spectral.inset))
                .overlay(Capsule().strokeBorder(Spectral.hairline))
            } else {
                Menu {
                    let favorites = app.favoriteModels
                    let recents = app.recentModels()
                    if !favorites.isEmpty {
                        Section("Favorites") { ForEach(favorites) { startItem($0) } }
                    }
                    if !recents.isEmpty {
                        Section("Recent") { ForEach(recents) { startItem($0) } }
                    }
                    let models = app.textModels
                    if favorites.isEmpty && recents.isEmpty {
                        // Nothing starred or started yet: show a few of the smallest, which fit most easily.
                        Section("Models") { ForEach(models.sorted { $0.sizeBytes < $1.sizeBytes }.prefix(5)) { startItem($0) } }
                    }
                    if models.isEmpty { Text("No runnable models yet") }
                    Divider()
                    if !models.isEmpty { Button("All Models…") { app.linkScreen = .models } }
                    Button("Find a Model…") { app.linkScreen = .discover }
                } label: {
                    Label("Start a Model", systemImage: "play.fill").labelStyle(.titleAndIcon)
                }
                .help("Start a model. A tick means it fits in memory now; a triangle, that it would squeeze other apps.")
                .accessibilityLabel("Start a Model")
            }
            HeaderActivity()
            Button { app.showPalette = true } label: { Image(systemName: "magnifyingglass") }
                .help("Start, stop or find anything (⌘K)")
                .accessibilityLabel("Search")
                .accessibilityHint("Start, stop or find anything")
        }
        // Each control is its own element: as one combined item VoiceOver named them all "Start a Model" (UX O6).
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func startItem(_ m: ModelRecord) -> some View {
        Button { if let engine = app.preferredEngine(m) { app.requestStart(m, on: engine) } } label: {
            Label("\(ModelNames.line(m)) · \(ModelNames.size(m))", systemImage: fitSymbol(m))
        }
    }

    private func fitSymbol(_ m: ModelRecord) -> String {
        let ctx = app.router.routerModelContext?[m.id] ?? app.router.routerContextTokens ?? 32768
        switch app.fit(m, context: ctx, options: LaunchOptions(contextTokens: ctx))?.verdict {
        case .fits?: return "checkmark.circle"
        case .tight?: return "exclamationmark.triangle"
        case .tooBig?: return "xmark.circle"
        case nil: return "circle"
        }
    }
}
