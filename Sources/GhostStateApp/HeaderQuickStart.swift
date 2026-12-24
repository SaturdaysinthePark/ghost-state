import GhostCore
import SwiftUI

/// In the window's toolbar: a menu to start a model, marked by whether each fits right now, then activity and ⌘K.
/// What is running is in the sidebar's card, on every screen, with its Stop button; said here too, a long name
/// ran over the details panel's edge.
struct HeaderQuickStart: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 10) {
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
