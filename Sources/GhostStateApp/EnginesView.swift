import GhostCore
import SwiftUI

/// Installed engines, their state, and their live log.
struct EnginesView: View {
    @Environment(AppModel.self) private var app
    @State private var selection: String?

    var body: some View {
        HStack(spacing: 0) {
            List(app.engines, selection: $selection) { e in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.name).font(.headline)
                        Text(rowDetail(e))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if e.installed, app.version(e.id)?.updateAvailable == true {
                        Text("Update").font(.caption.weight(.semibold)).foregroundStyle(Spectral.cobalt)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Spectral.cobalt.opacity(0.12)))
                    }
                    if e.installed { StatusPill(text: e.statusLabel, color: e.status.color) }
                }
                .padding(.vertical, 4)
                .tag(e.id)
            }
            .frame(width: 280)
            Divider()

            Group {
                if let id = selection, let e = app.engines.first(where: { $0.id == id }) {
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
            if selection == nil { selection = app.runningEngine?.id ?? app.engines.first?.id }
        }
        .onChange(of: app.linkEngine) { if let id = app.linkEngine { selection = id; app.linkEngine = nil } }
        .task { await app.refreshVersions() }
    }

    /// Under the engine's name: its version, how many of your models it runs, and what it is running.
    private func rowDetail(_ e: EngineState) -> String {
        if !e.installed {
            let could = app.models.filter { !$0.isPart && $0.enginesNotInstalled.contains(e.id) }.count
            return could > 0 ? "Not installed · could run \(could) of your models" : "Not installed"
        }
        var parts: [String] = []
        if let v = app.version(e.id), let installed = v.installed {
            parts.append(v.updateAvailable == true ? "\(installed) · \(v.latest ?? "newer") available" : installed)
        }
        parts.append(EngineFacts.runsLabel(app.models, e.id))
        if let run = e.run { parts.append("running \(ModelNames.title(name: run.modelName))") }
        return parts.joined(separator: " · ")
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
}

struct EngineDetail: View {
    @Environment(AppModel.self) private var app
    let engine: EngineState
    @State private var log = ""
    @State private var follow = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(engine.name).font(.title2.weight(.semibold))
                // Same as the list: an engine that is not installed is not "Stopped" (ENGUI-01).
                if engine.installed {
                    StatusPill(text: engine.statusLabel, color: engine.status.color)
                } else {
                    StatusPill(text: "Not installed", color: Color.secondary)
                }
                Spacer()
                if engine.run != nil {
                    if engine.api == .openAI {
                        IconAction("Benchmark \(engine.run?.modelName ?? engine.name)", systemImage: "speedometer", tint: Spectral.cyan) { app.benchmark(engine.id) }
                            .disabled(engine.status != .running || app.isEngineWorkBusy)
                    }
                    IconAction("Stop \(engine.run?.modelName ?? engine.name)", systemImage: "stop.fill", tint: Spectral.danger) { app.stop(engine.id) }
                }
            }
            if !engine.installed { InstallPanel(engine: engine) } else { VersionRow(engine: engine) }
            if let web = engine.webURL, let url = URL(string: web) {
                Link(destination: url) { Label("Open \(engine.name)", systemImage: "safari") }
                    .buttonStyle(.borderedProminent)
            }
            if engine.installed, let note = engine.statusNote { Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true) }
            if engine.installed { summary }
            if let why = engine.lastExit {
                Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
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
                // The theme's inset surface: a fixed black wash turned into a mid-grey block in light mode (ENGUI-01).
                .background(Spectral.inset, in: RoundedRectangle(cornerRadius: 10))
                .onChange(of: log) { if follow { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
        .padding(16)
        .task(id: engine.id) {
            while !Task.isCancelled {
                let new = await app.logs(engine.id)
                if new != log { log = new }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// What the engine is doing and where it lives, all at once: model, memory, speed, port, how many of
    /// your models it runs, its last crash and its folder.
    private var summary: some View {
        let cols = [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading),
                    GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)]
        return VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: cols, alignment: .leading, spacing: 12) {
                fact("Model", engine.run.map { ModelNames.title(name: $0.modelName) } ?? "None running")
                fact("Memory now", engine.footprintBytes.map { Fmt.memory($0) } ?? "—")
                fact("Speed now", engine.liveTokensPerSecond.map { $0 > 0.5 ? String(format: "%.0f tok/s", $0) : "Idle" } ?? (engine.run == nil ? "—" : "Idle"))
                fact("Port", engine.run.map { String($0.port) } ?? "—")
                fact("Runs", "\(EngineFacts.runsCount(app.models, engine.id)) of your models")
                fact("Last crash", engine.lastExit == nil ? "None" : "See below")
                fact("Installed at", engine.executablePath.map { Fmt.path($0) } ?? "—", mono: true)
                    .gridCellColumns(2)
            }
            if let path = engine.executablePath {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
            }
        }
        .padding(14)
        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
    }

    private func fact(_ label: String, _ value: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(Spectral.inkTertiary)
            Text(value).font(mono ? .callout.monospaced() : .callout.weight(.semibold))
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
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
                    Text("From its GitHub release, \(engine.id == "sdcpp" ? "about 50" : "about 13") MB")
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
            if engine.install?.method == .release {
                Text("Ghost State will download the latest release from github.com/\(engine.install?.package ?? ""), check its checksum, and unpack it. It runs only when you start a model that needs it.")
            } else {
                Text("Ghost State will run:\n\(engine.install?.command?.joined(separator: " ") ?? "")\n\nThis downloads the engine from its official source and can take a few minutes.")
            }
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
        .padding(12)
        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
        .alert("Update \(engine.name) to \(v?.latest ?? "the latest version")?", isPresented: $confirm) {
            Button("Update") { app.updateEngine(engine.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Ghost State will run:\n\(app.engineUpdateCommand(engine.id))\n\nIt downloads the new version from the same place it came from. Your models are not touched.")
        }
    }
}
