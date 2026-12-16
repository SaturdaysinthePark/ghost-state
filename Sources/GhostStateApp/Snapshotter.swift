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
                render(MainView(initial: item).environment(app), size: NSSize(width: 1180, height: 760),
                       to: "\(dir)/\(item.rawValue).png")
            }
            render(MenuBarView().environment(app), size: NSSize(width: 320, height: 420), to: "\(dir)/menubar.png")
            render(SettingsView().environment(app), size: NSSize(width: 540, height: 600), to: "\(dir)/settings.png")
            render(WelcomeView().environment(app), size: NSSize(width: 560, height: 560), to: "\(dir)/welcome.png")
            NSApp.terminate(nil)
        }
    }

    private static func render<V: View>(_ view: V, size: NSSize, to path: String) {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        window.orderFrontRegardless()
        // Let SwiftUI lay out and the tables load.
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        window.orderOut(nil)
    }
}
