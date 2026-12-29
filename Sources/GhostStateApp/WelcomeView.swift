import AppKit
import GhostCore
import SwiftUI

/// The first run: it checks this Mac, offers the one step that makes the most sense (start a model that is here,
/// install the engine it lacks, or download one that fits), shows it happen, and opens Chat.
/// It can be skipped, and Help › Welcome Guide opens it again.
struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("welcomed") private var welcomed = false
    @AppStorage("connectTool") private var connectTool = ConnectGuide.Tool.claudeCode.rawValue
    @AppStorage("connectToolChosen") private var connectToolChosen = false
    var onDiscover: () -> Void = {}
    var onGo: (SidebarItem) -> Void = { _ in }
    /// Worked out when the Mac's models and engines are known, and kept: free memory moves, the suggestion should not.
    @State var plan: FirstRun?
    @State private var other = false
    @State private var tools: [ConnectGuide.Tool] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let s = app.setup { progress(s) } else { welcome }
        }
        .padding(26)
        .frame(width: 620)
        .task { tools = await Task.detached { ConnectGuide.Tool.detected() }.value }
        .onAppear { app.resumeSetup(); app.setup?.watched = true; check() }
        .onChange(of: found) { check() }
        .onChange(of: app.setup?.stage) { if app.setup?.stage == .ready { app.setup = nil; finish(); onGo(.chat) } }
        .onDisappear { app.setup?.watched = false }
    }

    /// What the plan depends on, besides memory.
    private var found: [String] {
        app.library == nil || app.state == nil ? [] : app.models.map(\.id) + app.engines.filter(\.installed).map(\.id)
    }
    private func check() {
        guard !found.isEmpty || app.library != nil, app.state != nil, app.setup == nil else { return }
        plan = app.firstRunPlan(); other = false
    }

    private func head(_ title: String, _ text: String, _ mode: GhostOrb.Mode = .idle) -> some View {
        HStack(spacing: 14) {
            GhostOrb(mode: mode, size: 60)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.weight(.semibold))
                Text(text).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: the best next step

    @ViewBuilder private var welcome: some View {
        head("Welcome to Ghost State", app.library.map { lib in
            let n = plan?.modelCount ?? 0
            let places = Set(app.models.map(\.sourceLabel)).subtracting(["Built into macOS"]).sorted().map { $0 == "Your folder" ? "your own folders" : $0 }
            return n == 0 ? "Run AI models on this Mac." : "It found \(n) model\(n == 1 ? "" : "s") (\(Fmt.disk(lib.totalBytes))) you already have, in \(ListFormatter.localizedString(byJoining: places))."
        } ?? "Run AI models on this Mac.")
        if let plan {
            if let running = app.runningEngines.compactMap(\.run).first(where: { r in app.textModels.contains { $0.id == r.modelID } }) {
                card(tag: "Running now", title: ModelNames.title(name: running.modelName), about: "Ready to chat", button: "Open Chat") { finish(); onGo(.chat) }
            } else { offer(plan.step) }
            checks(plan)
            if plan.modelCount > 0 { extras }
        } else {
            HStack { ProgressView().controlSize(.small); Text("Checking this Mac…").foregroundStyle(Spectral.inkSecondary) }.frame(height: 200, alignment: .top)
        }
        HStack(spacing: 8) {
            Text("Nothing you type leaves this Mac.").font(.caption).foregroundStyle(Spectral.inkTertiary)
            Spacer()
            Button("Use a Folder of Models…", action: chooseFolder)
            Button("Browse Discover") { finish(); onDiscover() }
            Button("Skip") { finish() }.help("Close the guide. Help › Welcome Guide opens it again.")
        }
    }

    @ViewBuilder private func offer(_ step: FirstRun.Step) -> some View {
        switch step {
        case .start(let a, let b):
            let m = other ? b ?? a : a
            card(tag: "The best next step", title: ModelNames.title(m), about: other ? "Smaller and quicker" : "The largest of yours that fits right now",
                 needs: need(m), foot: "\(ModelNames.size(m)), on \(app.preferredEngine(m).map(app.engineName) ?? "its engine"). Your models stay where they are.",
                 button: "Start and Chat") { app.setUp(.start(m, other: nil)) }
            if let b { instead(ModelNames.title(other ? a : b), other ? "The largest that fits" : "Smaller and quicker", ModelNames.size(other ? a : b)) }
        case .installEngine(let id, let a, let b):
            let m = other ? b ?? a : a
            card(tag: "The best next step", title: ModelNames.title(m), about: "You have the model. It needs an engine to run it",
                 needs: need(m), foot: "Installs \(app.engineName(id)), the engine, \(app.howInstalled(id)). Your models stay where they are.",
                 button: "Install and Chat") { app.setUp(.installEngine(id, then: m, other: nil)) }
            if let b { instead(ModelNames.title(other ? a : b), other ? "The largest that fits" : "Smaller and quicker", ModelNames.size(other ? a : b)) }
        case .download(let a, let b, let engine):
            let d = other ? b ?? a : a
            card(tag: other ? "Smaller and quicker" : "Suggested for this Mac", title: d.title, about: d.about, needs: d.memoryBytes,
                 foot: "Downloads the model, \(Fmt.disk(d.bytes)) from Hugging Face (unsloth)" + (engine.map { ", and \(app.engineName($0)), the engine that runs it, \(app.howInstalled($0))" } ?? "") + ".",
                 warn: app.state.map { d.fits($0.system) } == false ? "Memory is short right now. Closing a few apps first will help." : nil,
                 button: "Download and Chat") { app.setUp(.download(d, other: nil, engine: engine)) }
            if let b { instead((other ? a : b).title, (other ? a : b).about, Fmt.disk((other ? a : b).bytes)) }
        }
    }

    private func need(_ m: ModelRecord) -> Int64? {
        let ctx = app.firstContext(m)
        return app.fit(m, context: ctx, options: LaunchOptions(contextTokens: ctx))?.totalBytes
    }

    private func card(tag: String, title: String, about: String, needs: Int64? = nil, foot: String? = nil, warn: String? = nil,
                      button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(tag).font(.caption.weight(.semibold)).foregroundStyle(Spectral.cobalt)
                .padding(.horizontal, 9).padding(.vertical, 3).background(Capsule().fill(Spectral.cobalt.opacity(0.12)))
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(about).foregroundStyle(Spectral.inkSecondary)
                }
                Spacer(minLength: 8)
                Button(button, action: action).buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            }
            if let needs, let p = app.memoryParts {
                let total = Double(max(p.total, 1)), free = Int64(p.free) - needs
                VStack(alignment: .leading, spacing: 6) {
                    HalftoneBar(segments: MemoryTint.segments(p).dropLast() + [.init(fraction: Double(needs) / total, color: MemoryTint.models)], height: 15)
                    HStack(spacing: 14) {
                        Text("macOS and your apps \(Fmt.memory(p.macOS + p.apps))")
                        Text("This model about \(Fmt.memory(UInt64(max(0, needs))))").foregroundStyle(Spectral.cobalt).fontWeight(.semibold)
                        Text(free >= 0 ? "Free after \(Fmt.memory(UInt64(free)))" : "Short by \(Fmt.memory(UInt64(-free)))").foregroundStyle(free >= 0 ? Spectral.inkSecondary : Spectral.amber)
                    }
                    .font(.caption).foregroundStyle(Spectral.inkSecondary)
                }
                .accessibilityElement(children: .combine)
            }
            if let warn { Label(warn, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Spectral.amber) }
            if let foot { Text(foot).font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .spectralCard(padding: 16)
        .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.card, style: .continuous).strokeBorder(Spectral.cobalt, lineWidth: 1.5))
    }

    /// The other choice: it changes places with the first.
    private func instead(_ title: String, _ about: String, _ size: String) -> some View {
        HStack(spacing: 10) {
            Text("Or").foregroundStyle(Spectral.inkTertiary)
            Text(title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            Text(about).foregroundStyle(Spectral.inkSecondary).lineLimit(1)
            Spacer(minLength: 8)
            Text(size).monospacedDigit().foregroundStyle(Spectral.inkSecondary)
            Button("Choose") { withAnimation(Spectral.quick) { other.toggle() } }.accessibilityLabel("Choose \(title)")
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(Spectral.surface, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous).strokeBorder(Spectral.hairline))
    }

    /// What was looked at, and what it means here.
    private func checks(_ plan: FirstRun) -> some View {
        let needed: String? = { switch plan.step { case .installEngine(let id, _, _): id; case .download(_, _, let id): id; default: nil } }()
        let ready = app.engines.filter { $0.installed && $0.id != "apple" }.map(\.name)
        return VStack(alignment: .leading, spacing: 8) {
            Text("On this Mac").font(.callout.weight(.semibold))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 7) {
                if let p = app.memoryParts { line(true, "Memory", "\(Fmt.memory(p.free)) free of \(ByteFormat.macMemory(p.total))") }
                line(plan.modelCount > 0, "Models", plan.modelCount == 0 ? "None yet" : "\(plan.modelCount)")
                line(needed == nil, "Engine", needed.map { "\(app.engineName($0)) will be added" } ?? (ready.count > 2 ? "\(ready.prefix(2).joined(separator: ", ")) and \(ready.count - 2) more" : ready.joined(separator: ", ")))
                    .help(ready.isEmpty ? "The program that runs a model" : ready.joined(separator: ", "))
                line(plan.hasHomebrew, "Homebrew", plan.hasHomebrew ? "Installed" : "Not here, and not needed")
                    .help("A tool that installs other tools. Ghost State uses it when it is here, and gets llama.cpp from its makers when it isn't.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .spectralCard(padding: 14)
    }

    private func line(_ there: Bool, _ name: String, _ value: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: there ? "checkmark.circle.fill" : "circle.dotted").foregroundStyle(there ? Spectral.ok : Spectral.inkTertiary).accessibilityHidden(true)
            Text(name).foregroundStyle(Spectral.inkSecondary)
            Text(value).lineLimit(1)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    /// Using it from the tools here, and the two settings worth knowing on the first day.
    private var extras: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Use it from your tools too").font(.callout.weight(.semibold))
            if tools.isEmpty {
                Button("Open Connect") { leave(); onGo(.connect) }.help("Setup for 17 coding tools and chat apps, and for scripts")
            } else {
                HStack(spacing: 8) {
                    ForEach(tools.prefix(4)) { t in
                        Button { connectTool = t.rawValue; connectToolChosen = true; leave(); onGo(.connect) } label: { Label(t.title, systemImage: t.symbol).lineLimit(1) }
                            .help("Open Connect set up for \(t.title)").accessibilityLabel("Set up \(t.title)")
                    }
                }
            }
            Rectangle().fill(Spectral.hairline).frame(height: 1)
            HStack {
                Toggle("Open Ghost State at login", isOn: Binding(get: { app.opensAtLogin }, set: { app.opensAtLogin = $0 }))
                Spacer()
                // From a disk image the `ghoststate` command is inside the app, not on the PATH (CLI-01).
                if app.commandLineStatus != .installed { Button("Install Command Line Tool…") { app.installCommandLineTool() }.buttonStyle(.link) }
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .spectralCard(padding: 14)
    }

    // MARK: while it gets ready

    @ViewBuilder private func progress(_ s: FirstRunSetup) -> some View {
        let job = app.runningJobs.first { $0.id == s.jobID }
        TimelineView(.periodic(from: .now, by: 1)) { time in
            let done = job?.progress ?? 0
            let rate = s.stage == .download ? s.rate(done, now: time.date) : nil
            VStack(alignment: .leading, spacing: 14) {
                head(s.problem == nil ? "Getting \(s.title) ready" : "\(s.title) isn't ready yet",
                     s.problem != nil ? "One step didn't work. What is done stays done." : (left(s, done, rate).map { $0 + " Chat" } ?? "Chat") + " opens by itself when it's done.",
                     s.problem == nil ? .loading(s.stage == .download ? done : 0.5) : .stopped)
                VStack(alignment: .leading, spacing: 0) {
                    if let e = s.engine { row(1, "Get the engine", "\(e.name) · \(e.how)", .engine, s); rule }
                    if let d = s.starter {
                        let n = s.engine == nil ? 1 : 2
                        row(n, "Download the model", s.stage == .download ? "\(Fmt.disk(Int64(done * Double(d.bytes)))) of \(Fmt.disk(d.bytes))" + (rate.map { " · \(Fmt.disk(Int64($0)))/s" } ?? "") : Fmt.disk(d.bytes), .download, s)
                        if s.stage == .download, s.problem == nil {
                            HalftoneBar(segments: [.init(fraction: done, color: Spectral.cobalt)], height: 11).padding(.leading, 34).padding(.bottom, 12)
                                .accessibilityElement().accessibilityLabel("\(Int(done * 100)) percent downloaded")
                        }
                        rule
                    }
                    row((s.engine == nil ? 0 : 1) + (s.starter == nil ? 0 : 1) + 1, "Load it into memory", "", .load, s)
                }
                .padding(.vertical, 2)
                .spectralCard(padding: 14)
            }
            .onChange(of: done, initial: true) { app.noteSetupProgress(done) }
        }
        if let why = s.problem {
            Label(why, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Spectral.amber)
                .lineLimit(6).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        extras
        HStack(spacing: 8) {
            if s.stage == .download { Text("If you quit, the download picks up where it left off.").font(.caption).foregroundStyle(Spectral.inkTertiary) }
            Spacer()
            Button("Cancel") { app.cancelSetup(); check() }
            if s.problem != nil { Button("Try Again") { app.retrySetup() }.buttonStyle(.borderedProminent) }
            else { Button("Look Around Meanwhile") { leave() }.help("Closes the guide. This carries on.") }
        }
    }

    private var rule: some View { Rectangle().fill(Spectral.hairline).frame(height: 1) }

    private func left(_ s: FirstRunSetup, _ done: Double, _ rate: Double?) -> String? {
        guard let d = s.starter, let rate, rate > 0 else { return nil }
        let seconds = (1 - done) * Double(d.bytes) / rate
        return seconds < 60 ? "Less than a minute left." : "About \(Int((seconds / 60).rounded(.up))) minutes left."
    }

    private func row(_ n: Int, _ title: String, _ value: String, _ stage: FirstRunSetup.Stage, _ s: FirstRunSetup) -> some View {
        let done = s.stage.rawValue > stage.rawValue, now = s.stage == stage
        return HStack(spacing: 11) {
            ZStack {
                Circle().fill(done ? Spectral.ok : now ? (s.problem == nil ? Spectral.cobalt : Spectral.amber) : Spectral.inkTertiary.opacity(0.5))
                if done { Image(systemName: "checkmark").font(.caption.weight(.bold)) } else { Text("\(n)").font(Spectral.number(11)) }
            }
            .foregroundStyle(.white).frame(width: 23, height: 23)
            Text(title).fontWeight(.semibold)
            if now, s.problem == nil, stage != .download { ProgressView().controlSize(.small) }
            Spacer(minLength: 8)
            Text(value).monospacedDigit().foregroundStyle(Spectral.inkSecondary)
        }
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : now ? "Now" : "Waiting")
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "Use Folder"
        if panel.runModal() == .OK, let url = panel.url { app.addFolder(url) }
    }

    /// Closed while it works: it carries on, and says so only if something goes wrong.
    private func leave() { app.setup?.watched = false; finish() }
    private func finish() { welcomed = true; dismiss() }
}
