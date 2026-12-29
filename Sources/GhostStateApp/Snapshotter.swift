import AppKit
import GhostCore
import SwiftUI

/// A window for test pictures and clicks that nobody sees: macOS moves ordinary ones back onto the screen.
final class UnseenWindow: NSWindow {
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        alphaValue = 0
        ignoresMouseEvents = true
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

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
            // GHOSTSTATE_SNAPSHOT_SCREENS=images,chat: only those, whole pages rather than a window's worth, dark and light.
            if let repos = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_CARDS"]?.split(separator: ",").map(String.init) {
                for repo in repos {
                    guard let m = await app.hubModel(repo) else { print("no \(repo)"); continue }
                    await render(ModelCard(model: m).environment(app).background(Spectral.surface), size: NSSize(width: 380, height: 860), to: "\(dir)/card-\(repo.replacingOccurrences(of: "/", with: "_")).png", light: true, settle: 7)
                }
                NSApp.terminate(nil)
            }
            // GHOSTSTATE_SNAPSHOT_FIRST_RUN: the guide as this Mac would see it, then what its button does, for real, and the Chat it opens.
            if ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_FIRST_RUN"] != nil {
                let size = NSSize(width: 620, height: 720)
                let step = app.firstRunPlan().step
                print("step: \(String(describing: step).prefix(160))")
                for light in [true, false] { await render(WelcomeView().environment(app).background(Spectral.canvas), size: size, to: "\(dir)/first-1\(light ? "" : "-dark").png", light: light) }
                app.setUp(step)
                var stage: FirstRunSetup.Stage?
                let began = Date()
                while let s = app.setup, s.stage != .ready, s.problem == nil, Date().timeIntervalSince(began) < 90 {
                    s.watched = true   // each picture closes the guide again
                    if s.stage != stage || (s.stage == .download && Int(Date().timeIntervalSince(began)) % 4 == 0) {
                        stage = s.stage
                        print("\(Int(Date().timeIntervalSince(began))) s: \(s.stage)")
                        await render(WelcomeView().environment(app).background(Spectral.canvas), size: size, to: "\(dir)/first-2-\(s.stage).png", light: true, settle: 0.4)
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                print("ended at \(app.setup.map { "\($0.stage)" } ?? "nothing"), problem: \(app.setup?.problem ?? app.alert ?? "none")")
                if app.setup?.problem != nil { await render(WelcomeView().environment(app).background(Spectral.canvas), size: size, to: "\(dir)/first-problem.png", light: true) }
                app.setup = nil
                await render(MainView(initial: .chat).environment(app), size: NSSize(width: 1180, height: 760), to: "\(dir)/first-3.png", light: true)
                NSApp.terminate(nil)
            }
            // GHOSTSTATE_SNAPSHOT_PANEL=name: the model's panel, light and dark.
            if let name = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_PANEL"], let m = app.models.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) {
                for light in [true, false] { await render(ModelInspector(model: m, onTrash: {}).environment(app).background(Spectral.surface), size: NSSize(width: 340, height: 1300), to: "\(dir)/panel\(light ? "-light" : "").png", light: light) }
                NSApp.terminate(nil)
            }
            if ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_ICON"] != nil { await menuBarIcons(to: "\(dir)/menubar-icon.png"); NSApp.terminate(nil) }
            if ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_SETTINGS"] != nil {
                for pane in SettingsPane.allCases {
                    app.settingsPane = pane
                    for light in [true, false] { await render(SettingsView().environment(app), size: settingsSize, to: "\(dir)/settings-\(pane.rawValue)\(light ? "-light" : "").png", light: light, settle: 0.6) }
                }
                NSApp.terminate(nil)
            }
            // GHOSTSTATE_SNAPSHOT_COMPARE=engine,engine,requests,seconds,WxH: Compare as it looks that long after the smallest model both run was started on each.
            if let a = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_COMPARE"]?.split(separator: ",").map(String.init), a.count == 5 {
                let wh = a[4].split(separator: "x").compactMap { Double($0) }
                if let m = app.textModels.filter({ $0.engines.contains(a[0]) && $0.engines.contains(a[1]) }).min(by: { $0.sizeBytes < $1.sizeBytes }) {
                    let view = CompareView(auto: (CompareSide(model: m.name, engine: a[0]), CompareSide(model: m.name, engine: a[1]), Int(a[2]) ?? 1))
                    await render(view.environment(app).background(Spectral.canvas), size: NSSize(width: wh[0], height: wh[1]), to: "\(dir)/compare.png", light: ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_DARK"] == nil, settle: Double(a[3]) ?? 5)
                } else { print("no model runs on both") }
                NSApp.terminate(nil)
            }
            // GHOSTSTATE_SNAPSHOT_LINK=link: the form as a project's likeliest file leaves it, and tried for real when GHOSTSTATE_SNAPSHOT_TEST is set.
            if let link = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_LINK"] {
                do {
                    let found = try await app.findEngine(link)
                    print("found", found.tag, found.files.map(\.name))
                    let e = try await app.fetchEngine(link, file: found.files[0].name)
                    print("filled", e.name, "|", e.arguments, "|", e.formats, e.kinds, "|", e.program)
                    app.engineDraft = e
                    if ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_TEST"] != nil,
                       let m = app.models.filter({ CustomAdapter(e).compatibility(with: $0).isCompatible }).min(by: { $0.sizeBytes < $1.sizeBytes }) {
                        app.testEngine(e, modelID: m.id)
                        for _ in 0..<160 where app.engineTest?.finished != true { try? await Task.sleep(for: .milliseconds(250)) }
                        print("test", app.engineTest?.steps.map { "\($0.mark.rawValue): \($0.title) \($0.detail)" } ?? [])
                    }
                    await render(AddEngineView(draft: .constant(e), show: found, done: { _ in }).environment(app).background(Spectral.canvas), size: NSSize(width: 760, height: 1000), to: "\(dir)/link.png", light: true)
                    if let id = await app.saveEngine(e) { print("added", id, app.engines.first { $0.id == id }?.custom?.program ?? "") }
                } catch { print("failed:", error.localizedDescription) }
                NSApp.terminate(nil)
            }
            // GHOSTSTATE_SNAPSHOT_SERVER=address|model: Add Engine's other choice, empty, then tried for real and added, and the pages that show it.
            if let words = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_SERVER"]?.split(separator: "|", maxSplits: 1).map(String.init), words.count == 2 {
                let page = NSSize(width: 1180, height: 820)
                @MainActor func shot(_ item: SidebarItem, _ name: String, light: Bool = true) async { await render(MainView(initial: item).environment(app), size: page, to: "\(dir)/\(name).png", light: light) }
                app.engineDraft = .server(); await shot(.engines, "server-empty")
                let e = CustomEngine.server(name: "My server", address: words[0], serves: words[1])
                app.engineDraft = e
                app.testEngine(e, modelID: "")
                for _ in 0..<120 where app.engineTest?.finished != true { try? await Task.sleep(for: .milliseconds(250)) }
                print("test", app.engineTest?.steps.map { "\($0.mark.rawValue): \($0.title) \($0.detail)" } ?? [])
                await shot(.engines, "server-tested"); await shot(.engines, "server-tested-dark", light: false)
                let id = await app.saveEngine(e)
                app.engineDraft = nil; app.linkEngine = id
                try? await Task.sleep(for: .seconds(3))
                await shot(.engines, "server-added"); await shot(.overview, "server-overview"); await shot(.models, "server-models"); await shot(.compare, "server-compare")
                if let m = app.models.first(where: \.isServed) {
                    await render(ModelInspector(model: m, onTrash: {}).environment(app).background(Spectral.surface), size: NSSize(width: 340, height: 620), to: "\(dir)/server-panel.png", light: true)
                }
                print("added", id ?? "nothing", app.engines.first { $0.id == id }?.statusLabel ?? "")
                NSApp.terminate(nil)
            }
            // GHOSTSTATE_SNAPSHOT_ADD_ENGINE=program|options: the Add Engine form filled in, tried for real and added.
            if let words = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_ADD_ENGINE"]?.split(separator: "|", maxSplits: 1).map(String.init), words.count == 2 {
                app.engineDraft = CustomEngine(); await render(MainView(initial: .engines).environment(app), size: NSSize(width: 1180, height: 1000), to: "\(dir)/add-empty.png", light: true)
                let e = CustomEngine(name: "My engine", program: words[0], arguments: words[1], copied: EngineFolder.isPassing(words[0]) ? true : nil)
                app.engineDraft = e
                if e.problem == nil, let m = app.models.filter({ CustomAdapter(e).compatibility(with: $0).isCompatible }).min(by: { $0.sizeBytes < $1.sizeBytes }) {
                    app.testEngine(e, modelID: m.id)
                    for _ in 0..<240 where app.engineTest?.finished != true { try? await Task.sleep(for: .milliseconds(250)) }
                }
                await render(MainView(initial: .engines).environment(app), size: NSSize(width: 1180, height: 1000), to: "\(dir)/add-tested.png", light: true); await render(MainView(initial: .engines).environment(app), size: NSSize(width: 1180, height: 1000), to: "\(dir)/add-tested-dark.png", light: false)
                let id = await app.saveEngine(e)
                app.engineDraft = nil; app.linkEngine = id
                await render(MainView(initial: .engines).environment(app), size: NSSize(width: 1180, height: 1000), to: "\(dir)/add-added.png", light: true)
                print("added", id ?? "nothing", app.engineTest?.passed == true ? "and it passed" : "but it did not pass")
                NSApp.terminate(nil)
            }
            if let only = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_SCREENS"]?.split(separator: ",").compactMap({ SidebarItem(rawValue: String($0)) }) {
                for item in only {
                    for light in [false, true] {
                        // The narrowest the window gets, too: where things run out of room.
                        if light { await render(MainView(initial: item).environment(app), size: NSSize(width: 1000, height: 1400), to: "\(dir)/\(item.rawValue)-narrow.png", light: true) }
                        await render(MainView(initial: item).environment(app), size: NSSize(width: 1180, height: 1400), to: "\(dir)/\(item.rawValue)-page\(light ? "-light" : "").png", light: light, settle: item == .discover ? 8 : 2.5)
                    }
                }
                // GHOSTSTATE_SNAPSHOT_TRY=names: the Memory card with each of those models tried, and with the pointer on it.
                if let names = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_TRY"]?.split(separator: ",").map(String.init) {
                    await render(VStack(spacing: 16) {
                        MemoryTimelineCard(pointer: 420)
                        ForEach(names, id: \.self) { MemoryTimelineCard(trying: $0) }
                    }.padding(20).environment(app).background(Spectral.canvas), size: NSSize(width: 940, height: CGFloat(names.count + 1) * 460), to: "\(dir)/memory-try.png", light: true)
                }
                // GHOSTSTATE_SNAPSHOT_LIKED=username: Discover's Liked filter before a name is known, then with that account's likes.
                if let name = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_LIKED"] {
                    let page = MainView(initial: .discover).environment(app), window = NSSize(width: 1180, height: 760)
                    app.liked.on = true
                    if app.liked.user == nil { await render(page, size: window, to: "\(dir)/liked-who.png", light: true, settle: 2) }
                    let began = Date()
                    await app.liked.use(name, keep: false, client: app.client)
                    print("likes: \(app.liked.dates.count) models, \(app.liked.models.count) read, \(app.liked.gone) gone, \(app.liked.problem ?? "no problem"), \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
                    for light in [true, false] { await render(page, size: window, to: "\(dir)/liked\(light ? "-light" : "").png", light: light, settle: 5) }
                    await render(page, size: NSSize(width: 1000, height: 600), to: "\(dir)/liked-narrow.png", light: true, settle: 4)
                    app.liked.on = false
                    await render(page, size: NSSize(width: 1180, height: 3000), to: "\(dir)/liked-off.png", light: true, settle: 5)
                }
                // GHOSTSTATE_SNAPSHOT_AUDIO=file: has it transcribed for real, shown on the way, done and played into; then a recording (made-up levels).
                if let file = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_AUDIO"] {
                    let studio = app.transcribe, page = MainView(initial: .transcribe).environment(app), window = NSSize(width: 1180, height: 760)
                    await render(page, size: window, to: "\(dir)/transcribe-before.png", light: true)
                    if let m = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_MODEL"] { studio.model = m }
                    studio.add([URL(fileURLWithPath: file)], port: app.routerPort)
                    for _ in 0..<100 where studio.working == nil && studio.problems.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
                    await render(page, size: window, to: "\(dir)/transcribe-working.png", light: true, settle: 0.8)
                    while studio.working != nil { try? await Task.sleep(for: .milliseconds(100)) }
                    print("problems: \(studio.problems)")
                    if let t = studio.shown { print("\(t.length) s, \(t.lines.count) lines, \(t.language), took \(t.took)"); studio.player.seek(t.length * 0.4) }
                    for light in [false, true] { await render(page, size: window, to: "\(dir)/transcribe-done\(light ? "-light" : "").png", light: light) }
                    await render(page, size: NSSize(width: 1000, height: 700), to: "\(dir)/transcribe-done-narrow.png", light: true)
                    for i in 0..<230 { studio.recorder.heard(abs(sin(Double(i) * 0.5) * sin(Double(i) * 0.11)), at: Double(i) / 10) }
                    await render(page, size: window, to: "\(dir)/transcribe-recording.png", light: true)
                }
                // GHOSTSTATE_SNAPSHOT_PROMPT: also makes a real picture through the Images screen, and shows it on the way and done.
                if let words = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_PROMPT"], let m = app.models.first(where: { !ImageModelSet.engines.isDisjoint(with: $0.engines) && $0.name.localizedCaseInsensitiveContains(ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_MODEL"] ?? "") }), let set = ImageModelSet.of(m) {
                    app.images.model = m.name; app.images.prompt = words; app.images.count = 2
                    app.images.draw(set: set, port: app.routerPort)
                    for i in 1...40 where app.images.drawing {
                        await render(MainView(initial: .images).environment(app), size: NSSize(width: 1180, height: 760), to: "\(dir)/images-drawing-\(i).png", settle: 1.5)
                    }
                    await render(MainView(initial: .images).environment(app), size: NSSize(width: 1180, height: 1400), to: "\(dir)/images-done.png")
                    if let p = app.images.problem { print("problem: \(p)") }
                }
                NSApp.terminate(nil)
            }
            for item in SidebarItem.allCases {
                await render(MainView(initial: item).environment(app), size: NSSize(width: 1180, height: 760),
                       to: "\(dir)/\(item.rawValue).png")
            }
            await menuBarIcons(to: "\(dir)/menubar-icon.png")
            await render(MenuBarView().environment(app), size: NSSize(width: 320, height: 420), to: "\(dir)/menubar.png")
            for pane in SettingsPane.allCases {
                app.settingsPane = pane
                await render(SettingsView().environment(app), size: settingsSize, to: "\(dir)/settings-\(pane.rawValue).png")
            }
            await render(WelcomeView().environment(app), size: NSSize(width: 620, height: 700), to: "\(dir)/welcome.png")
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
            // The model panel, for the biggest text model with an engine, and for Apple's model.
            for (name, m) in [("models-panel", app.textModels.filter { !$0.engines.isEmpty }.max { $0.sizeBytes < $1.sizeBytes }),
                              ("models-panel-audio", app.models.first { $0.kind == .voice })] {
                guard let m else { continue }
                await render(ModelInspector(model: m, onTrash: {}).environment(app).background(Spectral.surface),
                             size: NSSize(width: 340, height: 1300), to: "\(dir)/\(name).png")
            }
            // GHOSTSTATE_SNAPSHOT_REPO=owner/name: Discover's card for that repository.
            if let repo = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_REPO"], let m = await app.hubModel(repo) {
                await render(ModelCard(model: m).environment(app).background(Spectral.surface), size: NSSize(width: 760, height: 900),
                             to: "\(dir)/discover-card.png", settle: 6)
            }
            // The cards below the fold, which a window-sized render never reaches.
            for light in [false, true] {
                await render(lowerCards(app).environment(app), size: NSSize(width: 980, height: 1700),
                             to: "\(dir)/overview-cards\(light ? "-light" : "").png", light: light)
            }
            NSApp.terminate(nil)
        }
    }

    /// The menu bar ghost at real size among ordinary symbols, on a dark bar, a light one and a mid-tone one, and enlarged.
    static func menuBarIcons(to path: String) async {
        let looks = [(false, false), (false, true), (true, false), (true, true)]
        // Drawn twice: the ghost picks its colours by the appearance it is drawn in.
        for light in [false, true] { await render(VStack(spacing: 0) {
            ForEach([(Color(white: 0.16), Color.white), (Color(white: 0.95), .black), (Color(red: 0.45, green: 0.5, blue: 0.62), .white)], id: \.0) { bar, ink in
                HStack(spacing: 14) {
                    ForEach(["wifi", "battery.75percent"], id: \.self) { Image(systemName: $0).foregroundStyle(ink) }
                    ForEach(looks.indices, id: \.self) { Image(nsImage: MenuBarGhost.image(running: looks[$0].0, moved: looks[$0].1)) }
                    ForEach(looks.indices, id: \.self) { Image(nsImage: MenuBarGhost.image(running: looks[$0].0, moved: looks[$0].1)).resizable().interpolation(.none).frame(width: 60, height: 72) }
                }
                .frame(maxWidth: .infinity).frame(height: 90).background(bar)
            }
        }, size: NSSize(width: 520, height: 270), to: light ? path.replacingOccurrences(of: ".png", with: "-light.png") : path, light: light, settle: 0.5) }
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

    /// `Ghost State --check DIR`: renders every screen in dark and light, and fails (exit 1) if one
    /// comes out blank, or has a button or image VoiceOver can't name. Runs in CI with no models.
    static func check(into dir: String) {
        setvbuf(stdout, nil, _IOLBF, 0)   // so a run that hangs has said how far it got
        let began = Date()
        func now(_ what: String) { print("\(Int(Date().timeIntervalSince(began))) s: \(what)") }
        now("opening")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // What VoiceOver sets on an app: SwiftUI builds its labels only once something asks for them.
        let ask = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        if NSApp.responds(to: ask) { NSApp.perform(ask, with: true as NSNumber, with: "AXEnhancedUserInterface" as NSString) }
        let app = AppModel()
        app.start()
        Task { @MainActor in
            for _ in 0..<50 where app.state == nil { try? await Task.sleep(for: .milliseconds(200)) }
            now(app.state == nil ? "no helper; clicking the menu" : "clicking the menu")
            var failures = await sidebarClicks(app)
            now("clicking versions")
            failures += await versionClicks()
            now("clicking the Activity windows")
            failures += await chartClicks()
            now("clicking inside a comparison")
            failures += await inspectClicks()
            now("clicking the Settings pages")
            failures += await settingsClicks(app)
            now("opening every screen")
            if ProcessInfo.processInfo.environment["GHOSTSTATE_CHECK_CLICKS_ONLY"] != nil {
                failures.forEach { print("  ✗ " + $0) }
                exit(failures.isEmpty ? 0 : 1)
            }
            var controlsSeen = 0
            var screens: [(String, AnyView, NSSize)] = SidebarItem.allCases.map {
                ($0.rawValue, AnyView(MainView(initial: $0).environment(app)), NSSize(width: 1180, height: 760))
            }
            screens += [("menubar", AnyView(MenuBarView().environment(app)), NSSize(width: 320, height: 420)),
                        ("welcome", AnyView(WelcomeView().environment(app)), NSSize(width: 620, height: 700))]
            screens += SettingsPane.allCases.map { ("settings-\($0.rawValue)", AnyView(SettingsView().environment(app)), settingsSize) }
            for (name, view, size) in screens {
                let pane = SettingsPane.allCases.first { name == "settings-\($0.rawValue)" }
                if let pane { app.settingsPane = pane }
                for light in [false, true] {
                    let path = "\(dir)/\(name)\(light ? "-light" : "").png"
                    let result = await render(view, size: size, to: path, light: light, settle: pane == nil ? 1.5 : 0.6)
                    guard let r = result else { failures.append("\(name): did not render"); continue }
                    if r.distinctColours < 8 { failures.append("\(name)\(light ? " (light)" : ""): blank (\(r.distinctColours) colours)") }
                    controlsSeen += r.controls
                    for u in r.unlabelled where !failures.contains("\(name): \(u) has no label for VoiceOver") {
                        failures.append("\(name): \(u) has no label for VoiceOver")
                    }
                    print(String(format: "%-10@ %@ colours %5d  controls %4d  unlabelled %d", name as NSString, light ? "light" : "dark ",
                                 r.distinctColours, r.controls, r.unlabelled.count))
                }
            }
            if !FixedSidebar.applied { failures.append("the sidebar can be dragged shut: its split view was not found") }
            if controlsSeen == 0 {
                print("Note: macOS built no accessibility tree here (nothing on this machine asked for one), so labels were not checked; only rendering was.")
            }
            if failures.isEmpty { print(controlsSeen == 0 ? "All screens render." : "All screens render, and every control has a label.") }
            else { print("\nProblems:"); for f in failures { print("  ✗ " + f) } }
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    /// Clicks each row of the sidebar where it is drawn, and sees that row become the selected one: macOS once
    /// drew the menu a title bar's height below where it took clicks, which no picture shows.
    private static func sidebarClicks(_ app: AppModel) async -> [String] {
        var failures: [String] = []
        for size in [NSSize(width: 1180, height: 760), NSSize(width: 1000, height: 480)]   // roomy, and so short the rows close up
        {
            func open(_ item: SidebarItem) async -> NSWindow {
                let w = UnseenWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
                                 styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.contentView = NSHostingView(rootView: MainView(initial: item).environment(app).frame(width: size.width, height: size.height))
                w.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(500))
                return w
            }
            // Where each row is drawn, from a window that opened on it.
            var drawn: [(SidebarItem, CGFloat)] = []
            for item in SidebarItem.allCases {
                let w = await open(item)
                if let y = selectedRow(w) { drawn.append((item, y)) }
                else { failures.append("sidebar at \(Int(size.height)): \(item.title) is not drawn as selected") }
                w.close()
            }
            for (a, b) in zip(drawn, drawn.dropFirst()) where b.1 <= a.1 { failures.append("sidebar at \(Int(size.height)): opening \(b.0.title) moves the menu out of place") }
            let w = await open(.overview)
            for (item, y) in drawn.reversed() {
                // From the view, as the toolbar makes the window taller than it was asked to be.
                guard let v = w.contentView else { break }
                let at = v.convert(NSPoint(x: 80, y: v.isFlipped ? y : v.bounds.height - y), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
                }
                try? await Task.sleep(for: .milliseconds(350))
                let now = selectedRow(w)
                if now.map({ abs($0 - y) > 3 }) ?? true {
                    let got = now.flatMap { n in drawn.first { abs($0.1 - n) <= 3 }?.0.title } ?? "nothing"
                    failures.append("sidebar at \(Int(size.height)): clicking \(item.title) opened \(got)")
                }
            }
            print("sidebar at \(Int(size.height)): clicked \(drawn.count) rows, the first drawn at \(Int(drawn.first?.1 ?? -1)); window \(Int(w.frame.height)), view \(Int(w.contentView?.bounds.height ?? 0))")
            w.close()
        }
        return failures
    }

    private static let settingsSize = NSSize(width: 780, height: 600)

    /// Clicks each page of Settings where its row is drawn, in a window like the real one, whose title bar lies over the rows.
    private static func settingsClicks(_ app: AppModel) async -> [String] {
        var failures: [String] = [], drawn: [CGFloat] = []
        let w = UnseenWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: settingsSize), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: SettingsView().environment(app))
        w.orderFrontRegardless()
        defer { w.close(); app.settingsPane = .general }
        for pane in SettingsPane.allCases {
            app.settingsPane = pane
            try? await Task.sleep(for: .milliseconds(300))
            guard let y = selectedRow(w) else { return ["settings: \(pane.title) is not drawn as selected"] }
            if let last = drawn.last, y <= last { failures.append("settings: \(pane.title) is drawn above the page before it") }
            drawn.append(y)
            if !clearUnderTitleBar(w) { failures.append("settings: the title bar covers the top of \(pane.title)") }
        }
        for (pane, y) in zip(SettingsPane.allCases, drawn).reversed() {
            guard let v = w.contentView else { break }
            app.settingsPane = pane == .general ? .memory : .general
            let at = v.convert(NSPoint(x: 100, y: v.isFlipped ? y : v.bounds.height - y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
            }
            try? await Task.sleep(for: .milliseconds(100))
            if app.settingsPane != pane { failures.append("settings: clicking \(pane.title) opened \(app.settingsPane.title)") }
        }
        print("settings: clicked \(drawn.count) rows, the first drawn at \(Int(drawn.first ?? -1)); view \(Int(w.contentView?.bounds.height ?? 0))")
        return failures
    }

    /// Clicks versions in Discover's list, short and long, where they are drawn, and checks each click chooses that one.
    private static func versionClicks() async -> [String] {
        final class Chosen { var index = 0 }
        var failures: [String] = []
        for count in [4, 12] {
            let choices = (0..<count).map { i -> HubChoice in
                let v = HubVariant(name: "M-Q\(i)", quant: "Q\(i)_K", files: [HubFile(path: "M-Q\(i).gguf", size: Int64(i + 1) << 28)])
                return HubChoice(variant: v, fit: HubChoice.judge(v, memory: SystemStats.memory(), freedByStopping: 0), downloaded: false)
            }
            let chosen = Chosen(), best = 2
            let size = NSSize(width: 316, height: 420)
            let w = UnseenWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: VStack(spacing: 0) {
                VersionList(choices: choices, repo: "o/M-GGUF", recommended: best, engines: { _ in "" }, selection: Binding { chosen.index } set: { chosen.index = $0 })
                Spacer(minLength: 0)
            }.frame(width: size.width, height: size.height))
            w.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(400))
            // From the top: the headings, the best one (three lines), then the rest in order (two lines each).
            var hit: [Int] = []
            for y in stride(from: 30.0, to: 250.0, by: 6) {
                guard let v = w.contentView else { break }
                chosen.index = -1
                let at = v.convert(NSPoint(x: 150, y: v.isFlipped ? y : v.bounds.height - y), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
                }
                try? await Task.sleep(for: .milliseconds(30))
                if chosen.index >= 0, hit.last != chosen.index { hit.append(chosen.index) }
            }
            w.close()
            if Array(hit.prefix(4)) != [2, 0, 1, 3] { failures.append("versions (\(count)): clicks from the top chose \(hit)") }
            print("versions (\(count)): clicks from the top chose \(hit)")
        }
        return failures
    }

    /// Clicks along the Activity chart's windows: each must choose its own. (SwiftUI takes no made-up drags, so zooming is tried by hand.)
    private static func chartClicks() async -> [String] {
        // Settings of its own: the app being checked may share the real ones with a copy someone is using.
        let key = "activityWindow", suite = "ghoststate-check-\(ProcessInfo.processInfo.processIdentifier)"
        guard let d = UserDefaults(suiteName: suite) else { return ["activity windows: no settings to test with"] }
        defer { d.removePersistentDomain(forName: suite) }
        let size = NSSize(width: 800, height: 420)
        let w = UnseenWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: VStack(spacing: 0) { TokensChart(runs: [], colors: [:], busiest: []); Spacer(minLength: 0) }
            .frame(width: size.width, height: size.height).environment(AppModel()).defaultAppStorage(d))
        w.orderFrontRegardless()
        defer { w.close() }
        try? await Task.sleep(for: .milliseconds(400))
        func send(_ type: NSEvent.EventType, _ x: Double, _ y: Double) {
            guard let v = w.contentView else { return }
            let at = v.convert(NSPoint(x: x, y: v.isFlipped ? y : v.bounds.height - y), to: nil)
            if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
        }
        var hit: [String] = []
        for x in stride(from: 340.0, to: 790, by: 14) {
            send(.leftMouseDown, x, 30); send(.leftMouseUp, x, 30)
            try? await Task.sleep(for: .milliseconds(30))
            if let now = d.string(forKey: key), hit.last != now { hit.append(now) }
        }
        print("activity windows: clicks chose \(hit)")
        var failures: [String] = []
        if Array(hit.suffix(7)) != ["15 min", "1 hour", "6 hours", "24 hours", "7 days", "30 days", "Custom"] { failures.append("activity windows: clicks chose \(hit)") }
        return failures
    }

    @Observable final class Picked { var request = 0; var test: String? }

    /// Compare's request chart and coding tests: a click opens the row it lands on.
    private static func inspectClicks() async -> [String] {
        let picked = Picked()
        func column(_ name: String) -> CompareColumn {
            let answers = (0..<8).map { i in var a = LoadAnswer(); a.wait = Double(i); a.seconds = Double(i) + 1; return a }
            return CompareColumn(name: name, measure: CompareMeasure(answers: answers))
        }
        let size = NSSize(width: 800, height: 700)
        let w = UnseenWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: VStack(spacing: 0) {
            RequestChart(sides: [column("a"), column("b")], chosen: Binding { picked.request } set: { picked.request = $0 }).frame(height: 230)
            SuiteGrid(models: ["a", "b"], names: ["a", "b"], results: [:], running: nil, chosen: Binding { picked.test } set: { picked.test = $0 }).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.frame(width: size.width, height: size.height))
        w.orderFrontRegardless()
        defer { w.close() }
        try? await Task.sleep(for: .milliseconds(300))
        var requests: [Int] = [], tests: [String] = []
        for y in stride(from: 60.0, to: 560, by: 7) {
            if let v = w.contentView {
                let at = v.convert(NSPoint(x: 200, y: v.isFlipped ? y : v.bounds.height - y), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
            if requests.last != picked.request { requests.append(picked.request) }
            if let t = picked.test, tests.last != t { tests.append(t) }
        }
        print("compare: clicks opened requests \(requests), tests \(tests)")
        return requests == Array(0..<8) && tests == CodingSuite.tasks.map(\.id) ? [] : ["compare: clicks opened requests \(requests), tests \(tests)"]
    }

    /// The middle of the selected row as drawn, from the top: its blue in the strip left of the icons.
    /// Whether nothing is drawn where a solid title bar would cover it: one colour across the page's part of it.
    private static func clearUnderTitleBar(_ window: NSWindow) -> Bool {
        guard let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
        v.cacheDisplay(in: v.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / v.bounds.height, bar = v.bounds.height - window.contentLayoutRect.height
        guard bar > 10 else { return false }   // no title bar over the page: this window tests nothing
        var seen = Set<Int>()
        for y in stride(from: 0, to: Int(bar * scale), by: 1) {
            for x in stride(from: Int((SettingsSidebar.width + 6) * scale), to: rep.pixelsWide - 4, by: 2) {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) { seen.insert(Int((c.redComponent + c.greenComponent + c.blueComponent) / 3 * 20)) }
            }
        }
        return seen.count <= 2
    }

    private static func selectedRow(_ window: NSWindow) -> CGFloat? {
        guard let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / v.bounds.height
        let blue = (0..<rep.pixelsHigh).filter { y in
            guard let c = rep.colorAt(x: Int(14 * scale), y: y)?.usingColorSpace(.sRGB) else { return false }
            return c.blueComponent > 0.6 && c.redComponent < 0.45 && c.greenComponent < 0.5
        }
        guard let a = blue.first, let b = blue.last else { return nil }
        return CGFloat(a + b) / 2 / scale
    }

    struct RenderCheck {
        var distinctColours: Int
        var controls: Int
        var unlabelled: [String]
    }

    /// Buttons, links, sliders and the like with nothing for VoiceOver to read out.
    static func audit(_ element: Any, depth: Int = 0, context: String = "", controls: inout Int, unlabelled: inout [String]) {
        guard depth < 60, let e = element as? NSObject else { return }
        func get(_ key: String) -> Any? { e.responds(to: NSSelectorFromString(key)) ? e.value(forKey: key) : nil }
        let role = get("accessibilityRole") as? String ?? ""
        let controlsRoles: Set<String> = [NSAccessibility.Role.button.rawValue, NSAccessibility.Role.link.rawValue,
                                          NSAccessibility.Role.popUpButton.rawValue, NSAccessibility.Role.checkBox.rawValue,
                                          NSAccessibility.Role.menuButton.rawValue, NSAccessibility.Role.slider.rawValue]
        // The system's scroll bars and the arrows in its date fields name themselves to VoiceOver; their parts don't need labels.
        let kind = "\(type(of: e))"
        if controlsRoles.contains(role), !kind.contains("Scroller"), !kind.contains("StepperArrow") {
            controls += 1
            let label = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityHelp"]
                .compactMap { get($0) as? String }.joined()
            if label.trimmingCharacters(in: .whitespaces).isEmpty {
                let frame = (get("accessibilityFrame") as? NSValue)?.rectValue ?? .zero
                let id = get("accessibilityIdentifier") as? String ?? ""
                let inner = (get("accessibilityChildren") as? [Any] ?? []).compactMap { ($0 as? NSObject).flatMap { c in
                    c.responds(to: NSSelectorFromString("accessibilityRole")) ? (c.value(forKey: "accessibilityRole") as? String) : nil } }
                unlabelled.append("\(role.replacingOccurrences(of: "AX", with: "")) at \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height))"
                                  + (id.isEmpty ? "" : " id=\(id)") + " near “\(context)” [\(type(of: e))] children=\(inner)")
            }
        }
        let here = [get("accessibilityLabel") as? String, get("accessibilityTitle") as? String, get("accessibilityValue") as? String]
            .compactMap { $0 }.first { !$0.isEmpty }
        var last = context
        for child in get("accessibilityChildren") as? [Any] ?? [] {
            audit(child, depth: depth + 1, context: here ?? last, controls: &controls, unlabelled: &unlabelled)
            if let c = child as? NSObject, c.responds(to: NSSelectorFromString("accessibilityValue")),
               let t = (c.value(forKey: "accessibilityLabel") as? String) ?? (c.value(forKey: "accessibilityValue") as? String), !t.isEmpty { last = String(t.prefix(40)) }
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
            if app.state != nil {
                MemoryTimelineCard()
                LibraryCard()
                AppsMemoryCard()
                // A model that does not fit right now, to show the quit suggestion.
                if let m = app.textModels.filter({ app.fit($0, context: 32768, options: LaunchOptions(contextTokens: 32768)).flatMap { app.shortfall($0) } != nil })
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

    @discardableResult
    private static func render<V: View>(_ view: V, size: NSSize, to path: String, light: Bool = false, settle: Double = 2.5) async -> RenderCheck? {
        let window = UnseenWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        window.orderFrontRegardless()
        // Let SwiftUI lay out and the tables load.
        // Sleep rather than spin the run loop, so the views' own tasks (.task loaders) get to run.
        try? await Task.sleep(for: .seconds(settle))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        // How many colours (sampled), to tell a drawn screen from a blank one.
        var colours = Set<UInt32>()
        let w = rep.pixelsWide, h = rep.pixelsHigh
        for y in stride(from: 0, to: h, by: max(1, h / 60)) {
            for x in stride(from: 0, to: w, by: max(1, w / 60)) {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    colours.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
                }
            }
        }
        var controls = 0, unlabelled: [String] = []
        audit(host, controls: &controls, unlabelled: &unlabelled)
        window.orderOut(nil)
        return RenderCheck(distinctColours: colours.count, controls: controls, unlabelled: unlabelled)
    }
}
