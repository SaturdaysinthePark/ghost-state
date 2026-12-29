import AppKit
import GhostCore
import SwiftUI

/// ⌘K: type to start or stop a model, jump to a screen, or set up a tool. Arrow keys move, Return runs.
struct CommandPalette: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("connectTool") private var connectTool = ConnectGuide.Tool.claudeCode.rawValue
    let go: (SidebarItem) -> Void
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    struct Item: Identifiable {
        let id: String
        let title: String
        let detail: String
        let symbol: String
        let run: () -> Void
    }

    private var items: [Item] {
        var out: [Item] = []
        for e in app.engines where e.run != nil && e.status != .stopping && !e.isTheirs {
            let name = e.run?.modelName ?? e.name
            out.append(Item(id: "stop-\(e.id)", title: "Stop \(name)", detail: e.name, symbol: "stop.fill") { app.stop(e.id) })
        }
        for m in app.textModels where !app.isRunning(m) {
            guard let engine = app.preferredEngine(m) else { continue }
            out.append(Item(id: "start-\(m.id)", title: "\(m.isServed ? "Connect to" : "Start") \(ModelNames.line(m))", detail: "\(m.hasNoFile ? "" : Fmt.disk(m.sizeBytes) + " · ")\(app.engineName(engine))", symbol: "play.fill") {
                app.requestStart(m, on: engine)
            })
        }
        for s in SidebarItem.allCases {
            out.append(Item(id: "go-\(s.rawValue)", title: "Go to \(s.title)", detail: "Screen", symbol: s.symbol) { go(s) })
        }
        for t in ConnectGuide.Tool.allCases where t.unsupportedReason == nil {
            out.append(Item(id: "tool-\(t.rawValue)", title: "Set up \(t.title)", detail: t.summary, symbol: "point.3.filled.connected.trianglepath.dotted") {
                connectTool = t.rawValue; go(.connect)
            })
        }
        out.append(Item(id: "rescan", title: "Rescan Models", detail: "Look for new or removed models", symbol: "arrow.clockwise") {
            Task { await app.refreshModels(force: true) }
        })
        return out
    }

    /// Every word typed must appear somewhere in the title or detail.
    private var shown: [Item] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return items }
        return items.filter { i in
            let hay = (i.title + " " + i.detail).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    var body: some View {
        let list = shown
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Spectral.inkTertiary)
                TextField("Start a model, go to a screen, set up a tool…", text: $query)
                    .textFieldStyle(.plain).font(.title3)
                    .focused($focused)
                    .onSubmit { run(list) }
            }
            .padding(16)
            Rectangle().fill(Spectral.hairline).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(list.prefix(60).enumerated()), id: \.element.id) { i, item in
                            row(item, on: i == selected).id(i)
                                .onTapGesture { selected = i; run(list) }
                        }
                        if list.isEmpty {
                            Text("Nothing matches “\(query)”").foregroundStyle(Spectral.inkSecondary).padding(24)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: selected) { proxy.scrollTo(selected) }
            }
            .frame(height: 320)
        }
        .frame(width: 560)
        .background(Spectral.surface)
        .onAppear { focused = true }
        .onChange(of: query) { selected = 0 }
        .onKeyPress(.downArrow) { selected = min(max(0, list.count - 1), selected + 1); return .handled }
        .onKeyPress(.upArrow) { selected = max(0, selected - 1); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    private func row(_ item: Item, on: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol).frame(width: 20).foregroundStyle(on ? Spectral.surface : Spectral.inkSecondary)
            Text(item.title).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(item.detail).font(.caption).lineLimit(1).foregroundStyle(on ? Spectral.surface.opacity(0.8) : Spectral.inkTertiary)
        }
        .foregroundStyle(on ? Spectral.surface : Spectral.ink)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous).fill(on ? Spectral.cobalt : .clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func run(_ list: [Item]) {
        guard list.indices.contains(selected) else { return }
        let item = list[selected]
        dismiss()
        item.run()
    }
}
