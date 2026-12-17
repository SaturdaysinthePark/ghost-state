import AppKit
import SwiftUI

/// Development aid: `Ghost State --snapshot DIR` renders each screen, with live data, to PNG files
/// and quits. Used to review layouts without screen-recording permission.
@MainActor enum Snapshotter {
    static func run(into dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let app = AppModel()
        app.start()
        Task { @MainActor in
            // Wait for live state and the model list.
            for _ in 0..<100 where app.state == nil || app.models.isEmpty || app.library == nil {
                try? await Task.sleep(for: .milliseconds(200))
            }
            for item in SidebarItem.allCases {
                await render(MainView(initial: item).environment(app), size: NSSize(width: 1180, height: 760),
                       to: "\(dir)/\(item.rawValue).png")
            }
            await render(MenuBarView().environment(app), size: NSSize(width: 320, height: 420), to: "\(dir)/menubar.png")
            await render(SettingsView().environment(app), size: NSSize(width: 560, height: 680), to: "\(dir)/settings.png")
            await render(WelcomeView().environment(app), size: NSSize(width: 560, height: 560), to: "\(dir)/welcome.png")
            for item in [SidebarItem.overview, .activity, .discover] {
                await render(MainView(initial: item).environment(app), size: NSSize(width: 1180, height: 760),
                             to: "\(dir)/\(item.rawValue)-light.png", light: true)
            }
            // The cards below the fold, which a window-sized render never reaches.
            for light in [false, true] {
                await render(lowerCards(app).environment(app), size: NSSize(width: 980, height: 1500),
                             to: "\(dir)/overview-cards\(light ? "-light" : "").png", light: light)
            }
            NSApp.terminate(nil)
        }
    }

    private static func lowerCards(_ app: AppModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let s = app.state {
                HStack(alignment: .top, spacing: 16) {
                    MemoryCard(memory: s.system, history: app.memoryHistory)
                    LibraryCard()
                }
                HistoryChart()
                RecentActivityCard(jobs: Array(s.jobs.prefix(6)))
                TokensChart()
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(Spectral.canvas)
    }

    private static func render<V: View>(_ view: V, size: NSSize, to path: String, light: Bool = false) async {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        window.orderFrontRegardless()
        // Let SwiftUI lay out and the tables load.
        // Sleep rather than spin the run loop, so the views' own tasks (.task loaders) get to run.
        try? await Task.sleep(for: .seconds(2.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        window.orderOut(nil)
    }
}
