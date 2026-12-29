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
                .frame(minWidth: 1000, minHeight: 600)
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
                Button(app.installingUpdate ? "Downloading Update…" : "Check for Updates…") { app.checkForUpdatesFromMenu() }
                    .disabled(app.checkingForUpdates || app.installingUpdate)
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

        MenuBarExtra(isInserted: .constant(!AppDelegate.unattended)) {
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
    /// A test run (`--check`, `--snapshot`, `--perf`): someone may be working on this Mac, so it takes no focus
    /// and has no Dock icon, menu bar icon or window of its own.
    static let unattended = !Set(CommandLine.arguments).isDisjoint(with: ["--check", "--snapshot", "--perf"])

    func applicationWillFinishLaunching(_ notification: Notification) {
        if Self.unattended { MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.accessory) } }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `swift run` builds are plain executables: make them behave like an app with a Dock icon.
        let show = UserDefaults.standard.object(forKey: "showInDock") as? Bool ?? true
        // Explanations live in hovers rather than on the screens, so they come up quickly (macOS waits over a second).
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 350])
        MainActor.assumeIsolated {
            if Self.unattended { for w in NSApp.windows { w.alphaValue = 0; w.orderOut(nil) } } else { applyDockPolicy(show) }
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
    /// The screen's own colour, the same in light and dark: a white symbol sits on it.
    var tint: Color {
        switch self {
        case .overview, .engines: Color(red: 0.208, green: 0.314, blue: 0.878)
        case .models, .activity: Color(red: 0.490, green: 0.310, blue: 0.847)
        case .discover: Color(red: 0.753, green: 0.188, blue: 0.416)
        case .chat, .connect: Color(red: 0.055, green: 0.560, blue: 0.410)
        case .images: Color(red: 0.706, green: 0.443, blue: 0.039)
        case .transcribe: Color(red: 0.039, green: 0.518, blue: 0.659)
        case .compare: Color(red: 0.361, green: 0.373, blue: 0.400)
        }
    }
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
            Sidebar(selection: Binding(get: { section ?? .overview }, set: { section = $0 }))
            .navigationSplitViewColumnWidth(min: Sidebar.width, ideal: Sidebar.width, max: 300)
            .toolbar(removing: .sidebarToggle)   // always there: nothing to hide it with
            .background(FixedSidebar())
        } detail: {
            Group {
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
            // A page that asks for more height than the window has is cut off at its foot; otherwise it would
            // push everything up, the sidebar too.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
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
}

/// Keeps the sidebar from being dragged shut or too narrow to read: SwiftUI has no switch for it, the split view underneath does.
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
                    // SwiftUI's own column width is only a wish, and left the figures cut off.
                    c.splitViewItems.first?.minimumThickness = Sidebar.width
                    c.splitViewItems.first?.maximumThickness = 300
                    if let side = split.arrangedSubviews.first, side.frame.width < Sidebar.width { split.setPosition(Sidebar.width, ofDividerAt: 0) }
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
