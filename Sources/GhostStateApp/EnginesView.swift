import GhostCore
import SwiftUI

/// The engines: what is running, then updates, then the rest; and the chosen one's speeds, models and output.
struct EnginesView: View {
    @Environment(AppModel.self) private var app
    @State private var selection: String?
    @State private var asking: Ask?

    /// What a button in the list asks before doing.
    private enum Ask: Hashable { case update(String), updateAll([String]), install(String) }

    private func engines(in section: EngineScreen.Section) -> [EngineState] {
        app.engines.filter { EngineScreen.section($0, updateAvailable: app.version($0.id)?.updateAvailable == true) == section }
    }

    var body: some View {
        @Bindable var app = app
        HStack(spacing: 0) {
            VStack(spacing: 0) {
            HStack {
                Text("\(app.engines.filter(\.installed).count) installed").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { selection = nil; app.engineDraft = CustomEngine() } label: { Label("Add Engine", systemImage: "plus") }
                    .disabled(app.engineDraft?.id == "")
                    .help("Use an engine Ghost State doesn't include")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            List(selection: $selection) {
                ForEach(EngineScreen.Section.allCases, id: \.self) { section in
                    let all = engines(in: section)
                    if !all.isEmpty {
                        Section {
                            ForEach(all) { e in row(e, section).tag(e.id) }
                        } header: {
                            HStack {
                                Text(section.rawValue)
                                Spacer()
                                if section == .updates { updateAll(all.map(\.id)) }
                            }
                        }
                    }
                }
            }
            }
            .frame(width: 290)
            Divider()

            Group {
                if app.engineDraft != nil {
                    AddEngineView(draft: Binding(get: { app.engineDraft ?? CustomEngine() }, set: { if app.engineDraft != nil { app.engineDraft = $0 } })) { id in
                        let back = id ?? app.engineDraft?.id
                        app.engineDraft = nil
                        selection = back?.isEmpty == false ? back : app.runningEngine?.id ?? app.engines.first?.id
                    }
                    .id(app.engineDraft?.id)
                } else if let id = selection, let e = app.engines.first(where: { $0.id == id }) {
                    EngineDetail(engine: e)
                } else {
                    EmptyState(title: "Select an engine", systemImage: "gearshape.2", message: "See its status and live output.")
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Engines")
        .toolbar { ToolbarItem { TermHelp(.engine) } }
        .onAppear {
            if let id = app.linkEngine { selection = id; app.linkEngine = nil }
            if selection == nil, app.engineDraft == nil { selection = app.runningEngine?.id ?? app.engines.first?.id }
        }
        .onChange(of: app.linkEngine) { if let id = app.linkEngine { selection = id; app.linkEngine = nil } }
        // Choosing an engine leaves the form; a new one's details are kept until it is added or cancelled.
        .onChange(of: selection) { if let id = selection, let d = app.engineDraft, d.id != id { app.engineDraft = nil } }
        .task { await app.refreshVersions() }
        .task { await app.refreshActivity() }
        .alert(title, isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { ask in
            switch ask {
            case .update(let id): Button("Update") { app.updateEngine(id) }
            case .updateAll(let ids): Button("Update All") { app.updateEngines(ids) }
            case .install(let id): Button("Install") { selection = id; app.install(id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { ask in
            switch ask {
            case .update(let id): Text(EngineFacts.updateMessage([app.engineUpdateCommand(id)]))
            case .updateAll(let ids):
                Text(EngineFacts.updateMessage(ids.map { let c = app.engineUpdateCommand($0); return c.isEmpty ? "\(app.engineName($0)): its latest release" : c }))
            case .install(let id): if let e = app.engines.first(where: { $0.id == id }) { Text(EngineFacts.installMessage(e)) }
            }
        }
    }

    private var title: String {
        switch asking {
        case .update(let id): "Update \(app.engineName(id)) to \(app.version(id)?.latest ?? "the latest version")?"
        case .updateAll(let ids): "Update \(ids.count) engines?"
        case .install(let id): "Install \(app.engineName(id))?"
        case nil: ""
        }
    }

    @ViewBuilder private func updateAll(_ ids: [String]) -> some View {
        if app.updatingEngines {
            ProgressView().controlSize(.small).accessibilityLabel("Updating engines")
        } else if ids.count > 1 {
            Button("Update All \(ids.count)") { asking = .updateAll(ids) }
                .buttonStyle(.borderedProminent).controlSize(.small).disabled(app.isEngineWorkBusy)
                .help("One after another. Engines running a model are left as they are.")
        }
    }

    private func row(_ e: EngineState, _ section: EngineScreen.Section) -> some View {
        HStack(spacing: 8) {
            Circle().fill(section == .running || e.status == .external ? e.status.color : Spectral.inkTertiary.opacity(0.4)).frame(width: 7, height: 7)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.name).font(.callout.weight(.semibold)).lineLimit(1)
                Text(detail(e, section)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).monospacedDigit()
            }
            Spacer(minLength: 4)
            trailing(e, section)
        }
        .padding(.vertical, 3)
        .help(detail(e, section))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func trailing(_ e: EngineState, _ section: EngineScreen.Section) -> some View {
        switch section {
        case .yours: EmptyView()
        case .running:
            if e.status == .running, let s = e.liveTokensPerSecond, s > 0.5 { Text(String(format: "%.0f tok/s", s)).font(.callout.weight(.semibold)).monospacedDigit() }
            else { Text(e.statusLabel).font(.caption).foregroundStyle(.secondary) }
        case .updates:
            if app.runningJobs.contains(where: { $0.kind == "update" && $0.label == "Update \(e.name)" }) {
                ProgressView().controlSize(.small).accessibilityLabel("Updating \(e.name)")
            } else {
                Button("Update") { asking = .update(e.id) }.controlSize(.small).disabled(app.isEngineWorkBusy || app.updatingEngines)
                    .accessibilityLabel("Update \(e.name)")
            }
        case .ready:
            if e.status == .external { Text(e.statusLabel).font(.caption).foregroundStyle(.secondary) }
            else if let best = app.engineSpeeds(e.id).values.map(\.tokensPerSecond).max() {
                Text(String(format: "%.0f tok/s", best)).font(.caption).foregroundStyle(.secondary).monospacedDigit().help("Its fastest of your models")
            }
        case .missing:
            // Only where Ghost State can install it itself; the panel says how to get the others.
            if app.runningJobs.contains(where: { $0.kind == "install" && $0.label == "Install \(e.name)" }) {
                ProgressView().controlSize(.small).accessibilityLabel("Installing \(e.name)")
            } else if e.id != "apple", e.install?.command != nil || e.install?.method == .release {
                Button("Install") { asking = .install(e.id) }.controlSize(.small).disabled(app.isEngineWorkBusy || app.updatingEngines)
                    .accessibilityLabel("Install \(e.name)")
            }
        }
    }

    /// Under the engine's name: what it is running, or its version and how many of your models it runs.
    private func detail(_ e: EngineState, _ section: EngineScreen.Section) -> String {
        let v = app.version(e.id)
        switch section {
        case .yours:
            if e.isTheirs { return "not answering" }
            return e.installed ? EngineFacts.runsLabel(app.models, e.id) : "its program is missing"
        case .running:
            return [e.run.map { ModelNames.title(name: $0.modelName) }, e.footprintBytes.map { Fmt.memory($0) },
                    v?.updateAvailable == true ? "\(v?.latest ?? "update") available" : nil].compactMap { $0 }.joined(separator: " · ")
        case .updates:
            return "\(v?.installed ?? "installed") → \(v?.latest ?? "newer")"
        case .ready:
            return [v?.installed, EngineFacts.runsLabel(app.models, e.id)].compactMap { $0 }.joined(separator: " · ")
        case .missing:
            let could = app.models.filter { !$0.isPart && $0.enginesNotInstalled.contains(e.id) }.count
            return could > 0 ? "could run \(could) of your models" : "none of your models need it"
        }
    }
}

/// Small facts about an engine shared by its list row and its summary card.
enum EngineFacts {
    static func runsCount(_ models: [ModelRecord], _ id: String) -> Int {
        models.filter { !$0.isPart && $0.engines.contains(id) }.count
    }
    static func runsLabel(_ models: [ModelRecord], _ id: String) -> String {
        let n = runsCount(models, id)
        return n == 1 ? "runs 1 model" : "runs \(n) models"
    }
    static func updateMessage(_ commands: [String]) -> String {
        let run = commands.filter { !$0.isEmpty }
        return (run.isEmpty ? "" : "Ghost State will run:\n\(run.joined(separator: "\n"))\n\n")
            + (commands.count > 1 ? "One after another. New versions come" : "The new version comes") + " from the same place the engine came from. Your models are not touched."
    }
    static func installMessage(_ e: EngineState) -> String {
        if e.install?.method == .release {
            return "Ghost State will download the latest release from github.com/\(e.install?.package ?? ""), check its checksum, and unpack it. It runs only when you start a model that needs it."
        }
        return "Ghost State will run:\n\(e.install?.command?.joined(separator: " ") ?? "")\n\nThis downloads the engine from its official source and can take a few minutes."
    }
}

struct EngineDetail: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState
    @State private var log = ""
    @State private var follow = true
    @State private var removing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if let mine = engine.custom {
                    if !engine.installed {
                        Label("Its program isn't at \(Fmt.path(mine.program)) any more. Press Edit to choose where it is now.", systemImage: "questionmark.folder")
                            .foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true)
                    }
                } else if !engine.installed { InstallPanel(engine: engine) }
                if engine.installed, let note = engine.statusNote { Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true) }
                if let why = engine.lastExit {
                    Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if engine.installed {
                    AnswerSpeedCard(engine: engine)
                    facts
                    EngineModelsCard(engine: engine)
                }
                if !engine.isTheirs { output }   // its output is wherever it was started
            }
            .padding(Spectral.pageInset)
            .frame(maxWidth: Spectral.readableWidth, alignment: .leading)
        }
        .solidHeader()
        .task(id: engine.id) {
            log = ""
            while !Task.isCancelled {
                let new = await app.logs(engine.id)
                if new != log { log = new }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(engine.name).font(.title2.weight(.semibold)).lineLimit(1)
                // Same as the list: an engine that is not installed is not "Stopped" (ENGUI-01).
                StatusPill(text: engine.installed ? engine.statusLabel : engine.custom != nil ? "Program missing" : "Not installed", color: engine.installed ? engine.status.color : .secondary)
                Spacer(minLength: 8)
                if let web = engine.webURL, let url = URL(string: web) {
                    Link(destination: url) { Label("Open \(engine.name)", systemImage: "safari") }.buttonStyle(.borderedProminent)
                }
                if let mine = engine.custom {
                    Button("Edit") { app.engineDraft = mine }.disabled(engine.run != nil && !engine.isTheirs).help(engine.isTheirs ? "Change its address, name or model" : engine.run == nil ? "Change its program, options or models" : "Stop it first")
                    Button("Remove…") { removing = true }.disabled(engine.run != nil && !engine.isTheirs).help(engine.run == nil || engine.isTheirs ? "Take it off this list" : "Stop it first")
                }
                if engine.run != nil {
                    if engine.api == .openAI {
                        Button("Benchmark") { app.benchmark(engine.id) }.disabled(engine.status != .running || app.isEngineWorkBusy)
                            .accessibilityLabel("Benchmark \(engine.run?.modelName ?? engine.name)")
                    }
                    if !engine.isTheirs {
                        Button("Stop") { app.stop(engine.id) }.tint(Spectral.danger).foregroundStyle(Spectral.danger).disabled(engine.status == .stopping)
                            .accessibilityLabel("Stop \(engine.run?.modelName ?? engine.name)")
                    }
                }
            }
            if let mine = engine.custom, let address = mine.address {
                Text(address).font(.callout.monospaced()).foregroundStyle(Spectral.inkSecondary).textSelection(.enabled).help("Its address")
                Text(engine.run == nil ? "Start it where you run it, and Ghost State connects by itself." : "You start and stop this server. Ghost State only connects to it.")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary)
            } else if let mine = engine.custom {
                Text(mine.arguments).font(.callout.monospaced()).foregroundStyle(Spectral.inkSecondary).lineLimit(2).textSelection(.enabled).help("Its start options")
                if let s = mine.source, let u = URL(string: "https://github.com/" + s) { Link("\(s)\(mine.release.map { " \($0)" } ?? "")", destination: u).font(.caption).help("Where it was downloaded from") }
            } else if engine.installed { VersionRow(engine: engine) }
        }
        .alert("Remove \(engine.name)?", isPresented: $removing) {
            Button("Remove", role: .destructive) { app.removeEngine(engine.id) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(engine.isTheirs ? "Ghost State forgets its address. The server itself is left as it is." : "Ghost State forgets it. " + (engine.custom.map { EngineFolder().keeps($0) } == true ? "Its copy of the program goes to the Trash" : "The program stays where it is") + ", and your models are not touched.") }
    }

    /// What the engine is doing and where it lives.
    private var facts: some View {
        FlowRow(spacing: 26) {
            fact("Model", engine.isTheirs ? engine.custom?.serves ?? "" : engine.run.map { ModelNames.title(name: $0.modelName) } ?? "None running")
            fact("Memory now", engine.isTheirs ? "Not measured" : engine.footprintBytes.map { Fmt.memory($0) } ?? "—")
            fact("Port", (engine.run?.port ?? (engine.isTheirs ? engine.custom?.port : nil)).map { String($0) } ?? "—")
            if !engine.isTheirs { fact("Last crash", engine.lastExit == nil ? "None" : "See above") }
            if let path = engine.executablePath {
                HStack(alignment: .bottom, spacing: 8) {
                    fact("Installed at", Fmt.path(path), mono: true)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }.controlSize(.small)
                }
            }
        }
        .spectralCard(padding: 14)
    }

    private func fact(_ label: String, _ value: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(Spectral.inkTertiary)
            Text(value).font(mono ? .callout.monospaced() : .callout.weight(.semibold))
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(value)
        }
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Output").font(.headline)
                Spacer()
                if !log.isEmpty { CopyButton(text: log).help("Copy the output") }
                Toggle("Follow", isOn: $follow).toggleStyle(.switch).controlSize(.small).accessibilityLabel("Follow the output")
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Text(log.isEmpty ? "No output yet." : log)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(log.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(height: log.isEmpty ? 40 : 240)
                // The theme's inset surface: a fixed black wash turned into a mid-grey block in light mode (ENGUI-01).
                .background(Spectral.inset, in: RoundedRectangle(cornerRadius: 10))
                .onChange(of: log) { if follow { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
    }
}

/// How to get a missing engine: run its Homebrew or uv command (after confirming), or open its site.
struct InstallPanel: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if engine.install?.method == .recipe, let recipe = AppRecipes.all().first(where: { $0.engineID == engine.id }) {
                RecipePanel(recipe: recipe)
            } else if engine.id == "apple" {
                Label("Apple's on-device model isn't available", systemImage: "apple.logo").font(.headline)
                Text(AppleOnDevice.status().reason ?? "It needs macOS 26 and Apple Intelligence.").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
            Label("\(engine.name) is not installed", systemImage: "arrow.down.circle").font(.headline)
            if let recipe = engine.install {
                if let command = recipe.command {
                    Text("Ghost State can install it for you with this command:").foregroundStyle(.secondary)
                    HStack {
                        Text(command.joined(separator: " ")).font(.callout.monospaced()).textSelection(.enabled)
                        CopyButton(text: command.joined(separator: " "))
                    }
                    HStack {
                        Button("Install \(engine.name)…") { confirming = true }
                            .buttonStyle(.borderedProminent)
                            .disabled(app.runningJobs.contains { $0.kind == "install" })
                        if let url = URL(string: recipe.url) { Link("About \(engine.name)", destination: url) }
                        if app.runningJobs.contains(where: { $0.kind == "install" && $0.label.hasSuffix(engine.name) }) {
                            ProgressView().controlSize(.small)
                            Text("Installing…").foregroundStyle(.secondary)
                        }
                    }
                } else if recipe.method == .release {
                    Text("From its GitHub release, about \(engine.id == "sdcpp" ? "50" : engine.id.hasPrefix("llamacpp") ? "17" : "13") MB")
                        .help("Ghost State downloads the latest build for Apple Silicon, checks it and unpacks it into ~/.ghoststate/engines/\(engine.id). Nothing is compiled, and nothing else on your Mac changes.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Install \(engine.name)…") { confirming = true }
                            .buttonStyle(.borderedProminent)
                            .disabled(app.runningJobs.contains { $0.kind == "install" })
                        if let url = URL(string: recipe.url) { Link("Releases", destination: url) }
                        if app.runningJobs.contains(where: { $0.kind == "install" && $0.label.hasSuffix(engine.name) }) {
                            ProgressView().controlSize(.small)
                            Text("Installing…").foregroundStyle(.secondary)
                        }
                    }
                } else if let url = URL(string: recipe.url) {
                    Text("\(engine.name) is a separate Mac app. Download it, open it once, and Ghost State finds it.")
                        .foregroundStyle(.secondary)
                    Link(destination: url) { Label("Download \(engine.name)", systemImage: "arrow.down.app") }
                        .buttonStyle(.borderedProminent)
                    if let command = recipe.terminalCommand {
                        Text("Or install it yourself in Terminal (Ghost State doesn't run this):").foregroundStyle(.secondary)
                        HStack {
                            Text(command).font(.callout.monospaced()).textSelection(.enabled)
                            CopyButton(text: command)
                        }
                    }
                }
            }
            }
        }
        .glassCard(cornerRadius: 14, padding: 14)
        .alert("Install \(engine.name)?", isPresented: $confirming) {
            Button("Install") { app.install(engine.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(EngineFacts.installMessage(engine))
        }
    }
}

/// The engine's version, whether a newer one is out, and Update (with the command it runs).
struct VersionRow: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState
    @State private var confirm = false

    var body: some View {
        let v = app.version(engine.id)
        let updating = app.runningJobs.contains { $0.kind == "update" && $0.label.hasSuffix(engine.name) }
        HStack(spacing: 10) {
            Image(systemName: v?.updateAvailable == true ? "arrow.up.circle.fill" : "checkmark.seal").foregroundStyle(v?.updateAvailable == true ? Spectral.cobalt : Spectral.inkTertiary)
            VStack(alignment: .leading, spacing: 2) {
                if let installed = v?.installed {
                    Text(v?.updateAvailable == true ? "Version \(installed) · \(v?.latest ?? "") is available" : "Version \(installed) · up to date")
                        .font(.callout.weight(.medium))
                } else {
                    Text(v == nil ? "Checking the version…" : "Version unknown").font(.callout.weight(.medium))
                }
                if let note = v?.note {
                    Text(note).font(.caption).foregroundStyle(Spectral.inkTertiary)
                } else if v?.updateAvailable == true, engine.run != nil {
                    Text("Stop it to update; models start again on the next request.").font(.caption).foregroundStyle(Spectral.inkTertiary)
                } else if let checked = v?.checked {
                    Text("Checked \(checked.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Spectral.inkTertiary)
                }
            }
            Spacer()
            if updating {
                ProgressView().controlSize(.small); Text("Updating…").font(.callout).foregroundStyle(Spectral.inkSecondary)
            } else if v?.updateAvailable == true {
                Button("Update…") { confirm = true }.buttonStyle(.borderedProminent).disabled(engine.run != nil || app.isEngineWorkBusy)
            }
            if v?.method != "self" {
                Button { Task { await app.refreshVersions(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Check for a newer version now").disabled(app.checkingVersions)
            }
        }
        .alert("Update \(engine.name) to \(v?.latest ?? "the latest version")?", isPresented: $confirm) {
            Button("Update") { app.updateEngine(engine.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(EngineFacts.updateMessage([app.engineUpdateCommand(engine.id)]))
        }
    }
}
