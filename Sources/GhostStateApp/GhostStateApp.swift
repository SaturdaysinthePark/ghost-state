import AppKit
import GhostCore
import SwiftUI

@main
struct GhostStateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()

    var body: some Scene {
        Window("Ghost State", id: "main") {
            MainView()
                .environment(app)
                .modifier(AppearanceModifier())
                .onOpenURL { app.open($0) }
                .frame(minWidth: 900, minHeight: 560)
                .onAppear { app.start() }
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                // The standard panel always shows the icon on disk; this one shows the icon chosen in Settings.
                Button("About Ghost State") {
                    NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: NSApp.applicationIconImage as Any])
                }
            }
            CommandGroup(after: .appSettings) {
                Button("Install Command Line Tool…") { app.installCommandLineTool() }
            }
            CommandGroup(replacing: .help) {
                Button("Welcome Guide") { app.showWelcomeGuide = true }
                Button("Copy Diagnostics") { app.copyDiagnostics() }
            }
            CommandGroup(after: .newItem) {
                Button("Rescan Models") { Task { await app.refreshModels(force: true) } }
                    .keyboardShortcut("r")
                Button("Command Palette…") { app.showPalette = true }
                    .keyboardShortcut("k")
            }
            // ⌘1 to ⌘9, then ⌘0: each screen, in the sidebar's order.
            CommandMenu("Go") {
                ForEach(Array(SidebarItem.allCases.enumerated()), id: \.element) { i, item in
                    Button(item.title) { app.linkScreen = item }
                        .keyboardShortcut(KeyEquivalent(Character(String((i + 1) % 10))), modifiers: .command)
                }
            }
        }

        MenuBarExtra {
            MenuBarView().environment(app).modifier(AppearanceModifier()).onAppear { app.start() }
        } label: {
            MenuBarIcon().environment(app)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(app).modifier(AppearanceModifier())
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `swift run` builds are plain executables: make them behave like an app with a Dock icon.
        let show = UserDefaults.standard.object(forKey: "showInDock") as? Bool ?? true
        // Explanations live in hovers rather than on the screens, so they come up quickly (macOS waits over a second).
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 350])
        MainActor.assumeIsolated {
            applyDockPolicy(show)
            AppIconChoice.saved.apply()
            if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
                Snapshotter.run(into: CommandLine.arguments[i + 1])
            }
            if CommandLine.arguments.contains("--perf") { Snapshotter.perf() }
            if let i = CommandLine.arguments.firstIndex(of: "--check"), i + 1 < CommandLine.arguments.count {
                Snapshotter.check(into: CommandLine.arguments[i + 1])
            }
        }
    }
    /// The menu bar keeps working with the window closed, and models keep running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

enum SidebarItem: String, CaseIterable, Identifiable {
    case overview, models, discover, chat, images, transcribe, compare, connect, engines, activity
    /// The item itself, so List rows carry the same type as the selection binding
    /// (with `rawValue` as the id, rows were tagged with Strings and clicks selected nothing).
    var id: SidebarItem { self }
    var title: String { rawValue.capitalized }
    /// The sidebar, grouped by what you are doing.
    static let groups: [(title: String, items: [SidebarItem])] = [
        ("", [.overview]), ("Library", [.models, .discover]), ("Playground", [.chat, .images, .transcribe, .compare]), ("System", [.connect, .engines, .activity]),
    ]
    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .models: return "shippingbox"
        case .discover: return "sparkle.magnifyingglass"
        case .chat: return "bubble.left.and.bubble.right"
        case .images: return "photo"
        case .transcribe: return "waveform"
        case .compare: return "rectangle.split.2x1"
        case .connect: return "point.3.filled.connected.trianglepath.dotted"
        case .engines: return "gearshape.2"
        case .activity: return "clock.arrow.circlepath"
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("welcomed") private var welcomed = false
    @State private var showWelcome = false
    @State private var section: SidebarItem?
    init(initial: SidebarItem = .overview) { _section = State(initialValue: initial) }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: $section) {
                ForEach(SidebarItem.groups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.items) { s in
                            Label(s.title, systemImage: s.symbol).badge(badge(for: s)).tag(s)
                        }
                    }
                    .collapsible(false)   // a short list: no arrows to fold its groups away
                }
            }
            .navigationSplitViewColumnWidth(min: 196, ideal: 212, max: 280)
            .safeAreaInset(edge: .bottom) { SidebarStatus().padding(14) }
            .toolbar(removing: .sidebarToggle)   // always there: nothing to hide it with
            .background(FixedSidebar())
        } detail: {
            switch section ?? .overview {
            case .overview: OverviewView()
            case .models: ModelsView()
            case .discover: DiscoverView()
            case .chat: ChatView()
            case .images: ImagesView()
            case .transcribe: TranscribeView()
            case .compare: CompareView()
            case .connect: ConnectView()
            case .engines: EnginesView()
            case .activity: ActivityView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { HeaderQuickStart() }
        }
        // The header sits on the page itself: no separate toolbar strip to fall out of line with the sidebar.
        .toolbarBackground(.hidden, for: .windowToolbar)
        .onChange(of: app.linkScreen) { if let s = app.linkScreen { section = s; app.linkScreen = nil } }
        .confirmationDialog("Start \(app.startRequest?.name ?? "")?",
                            isPresented: Binding(get: { app.startRequest != nil }, set: { if !$0 { app.startRequest = nil } })) {
            if let m = app.startRequest, let e = m.engines.first {
                Button("Start on \(app.engineName(e))") { app.requestStart(m, on: e); app.startRequest = nil }
            }
            Button("Cancel", role: .cancel) { app.startRequest = nil }
        } message: {
            Text("A link asked Ghost State to start this model. Starting it may stop the model that is running now.")
        }
        .alert("Diagnostics copied", isPresented: Binding(get: { app.diagnostics != nil }, set: { if !$0 { app.diagnostics = nil } })) {
            Button("OK") { app.diagnostics = nil }
        } message: {
            Text((app.diagnostics.map { d in d.problems.isEmpty ? "No problems found." : d.problems.map { "\($0.text). \($0.fix ?? "")" }.joined(separator: "\n\n") } ?? "")
                 + "\n\nThe full report is on the clipboard, ready to paste into an issue. It has no model names, prompts or keys.")
        }
        .alert("Link not opened", isPresented: Binding(get: { app.linkProblem != nil }, set: { if !$0 { app.linkProblem = nil } })) {
            Button("OK") { app.linkProblem = nil }
        } message: { Text(app.linkProblem ?? "") }
        .sheet(isPresented: $showWelcome) { WelcomeView(onDiscover: { section = .discover }, onGo: { section = $0 }) }
        .onChange(of: app.showWelcomeGuide) { if app.showWelcomeGuide { showWelcome = true; app.showWelcomeGuide = false } }
        .sheet(item: Binding(get: { app.pendingStart }, set: { app.pendingStart = $0 })) { p in
            StartPreview(pending: p).environment(app)
        }
        .sheet(isPresented: Binding(get: { app.showPalette }, set: { app.showPalette = $0 })) {
            CommandPalette(go: { section = $0 }).environment(app)
        }
        .onAppear { if !welcomed && !CommandLine.arguments.contains("--snapshot") && !CommandLine.arguments.contains("--perf")
                            && !CommandLine.arguments.contains("--check") { showWelcome = true } }
        .alert("Something went wrong", isPresented: Binding(get: { app.alert != nil }, set: { if !$0 { app.alert = nil } })) {
            Button("OK") { app.alert = nil }
        } message: {
            Text(app.alert ?? "")
        }
    }

    private func badge(for s: SidebarItem) -> Int {
        switch s {
        case .models: return app.models.count
        case .activity: return app.runningJobs.count
        case .engines: return app.updatesAvailable
        default: return 0
        }
    }
}

/// Bottom of the sidebar, on every screen: what is running and how much memory is left, or what is wrong with the helper.
struct SidebarStatus: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch app.connection {
            case .connected:
                Rectangle().fill(Spectral.hairline).frame(height: 1).padding(.bottom, 4)
                if let e = app.engines.first(where: { $0.status == .starting }) {
                    line(e.run.map { ModelNames.title(name: $0.modelName) } ?? e.name, "Starting on \(app.engineName(e.id))")
                } else if let e = app.runningEngine, let run = e.run {
                    let others = app.runningEngines.count - 1, speed = e.liveTokensPerSecond ?? 0
                    line(ModelNames.title(name: run.modelName), app.engineName(e.id) + (speed > 0.5 ? " · " + Fmt.tps(speed) : "") + (others > 0 ? " · \(others) more" : ""))
                } else {
                    Text("No model running").font(.callout).foregroundStyle(Spectral.inkSecondary)
                }
                if let p = app.memoryParts {
                    MemoryBar(parts: p, height: 12)
                    Text("\(Fmt.memory(p.free)) free of \(ByteFormat.macMemory(p.total))").font(.caption).foregroundStyle(Spectral.inkSecondary).monospacedDigit()
                }
            case .connecting:
                StatusPill(text: "Connecting", color: .orange, pulsing: true)
            case .failed:
                StatusPill(text: "Helper unreachable", color: .red, pulsing: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func line(_ name: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle).help(name)
            Text(detail).font(.caption).foregroundStyle(Spectral.inkSecondary).lineLimit(1).monospacedDigit()
        }
    }
}

/// Keeps the sidebar from being dragged shut: SwiftUI has no switch for it, the split view underneath does.
struct FixedSidebar: NSViewRepresentable {
    /// Whether the split view was found, for `--check`: a new macOS may build it differently.
    static var applied = false
    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.fix() }
        }
        private func fix() {
            var v: NSView? = self
            while let here = v {
                if let split = here as? NSSplitView, let c = split.delegate as? NSSplitViewController {
                    c.splitViewItems.first?.canCollapse = false
                    FixedSidebar.applied = true
                    return
                }
                v = here.superview
            }
        }
    }
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) {}
}
