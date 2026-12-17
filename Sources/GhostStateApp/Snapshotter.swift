import AppKit
import GhostCore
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
            // The start preview: the biggest model with a benchmark, and the smallest model.
            let measured = app.textModels.filter { m in app.benchmarks.contains { $0.modelID == m.id && $0.engineID == "llamacpp" } }
            for (name, m) in [("start-preview", measured.max { $0.sizeBytes < $1.sizeBytes }), ("start-preview-small", app.textModels.min { $0.sizeBytes < $1.sizeBytes })] {
                guard let m, let e = m.engines.contains("llamacpp") ? "llamacpp" : m.engines.first else { continue }
                let p = AppModel.PendingStart(model: m, engineID: e, options: LaunchOptions(contextTokens: 32768))
                await render(StartPreview(pending: p).environment(app).background(Spectral.surface), size: NSSize(width: 560, height: 760), to: "\(dir)/\(name).png")
            }
            // The cards below the fold, which a window-sized render never reaches.
            for light in [false, true] {
                await render(lowerCards(app).environment(app), size: NSSize(width: 980, height: 1700),
                             to: "\(dir)/overview-cards\(light ? "-light" : "").png", light: light)
            }
            NSApp.terminate(nil)
        }
    }

    /// `Ghost State --perf`: shows each screen for a while, as if someone were watching it, and
    /// prints the CPU and memory the app used. Exits 1 if a screen goes over its budget.
    static func perf() {
        Motion.shared.forced = true
        let app = AppModel()
        app.start()
        Task { @MainActor in
            for _ in 0..<100 where app.state == nil || app.models.isEmpty || app.library == nil {
                try? await Task.sleep(for: .milliseconds(200))
            }
            for w in NSApp.windows { w.close() }   // measure one screen at a time
            let budget = Double(ProcessInfo.processInfo.environment["GHOSTSTATE_CPU_BUDGET"] ?? "3") ?? 3
            var over = false
            print(String(format: "%-10@ %8@ %8@", "Screen" as NSString, "CPU" as NSString, "Memory" as NSString))
            let only = ProcessInfo.processInfo.environment["GHOSTSTATE_PERF_SCREENS"]?.split(separator: ",").map(String.init)
            for item in SidebarItem.allCases where only?.contains(item.rawValue) ?? true {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                                      styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                window.contentView = NSHostingView(rootView: MainView(initial: item).environment(app).frame(width: 1180, height: 760))
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(4))   // load, and let one-off animations settle
                let a = cpuSeconds(), t0 = Date()
                try? await Task.sleep(for: .seconds(8))
                let pct = (cpuSeconds() - a) / Date().timeIntervalSince(t0) * 100
                over = over || pct > budget
                print(String(format: "%-10@ %7.1f%% %6d MB%@", item.rawValue as NSString, pct, residentMB(), pct > budget ? "  over budget" : "")); fflush(stdout)
                window.isReleasedWhenClosed = false
                window.close()
                window.contentView = nil
                try? await Task.sleep(for: .seconds(1))
            }
            exit(over ? 1 : 0)
        }
    }

    private static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    private static func residentMB() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int(info.resident_size / 1_048_576) : 0
    }

    private static func lowerCards(_ app: AppModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let s = app.state {
                HStack(alignment: .top, spacing: 16) {
                    MemoryCard(memory: app.memory ?? s.system, history: app.memoryHistory)
                    LibraryCard()
                }
                AppsMemoryCard()
                // A model that does not fit right now, to show the quit suggestion.
                if let m = app.textModels.filter({ app.shortfall(app.fit($0, context: 32768, options: LaunchOptions(contextTokens: 32768))!) != nil })
                    .max(by: { $0.sizeBytes < $1.sizeBytes }), let fit = app.fit(m, context: 32768, options: LaunchOptions(contextTokens: 32768)) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Example: starting \(m.name)").font(.headline)
                        FitAdvice(fit: fit)
                    }
                    .spectralCard(padding: 20)
                }
                HistoryChart()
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
