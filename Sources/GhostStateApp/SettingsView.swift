import AppKit
import GhostCore
import SwiftUI

/// The two looks of the app's icon (scripts/make-icon.swift draws both).
enum AppIconChoice: String, CaseIterable, Identifiable {
    case violet, dark
    static let key = "appIcon"
    static var saved: AppIconChoice { UserDefaults.standard.string(forKey: key).flatMap(AppIconChoice.init) ?? .violet }
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var image: NSImage? { Bundle.main.image(forResource: self == .violet ? "AppIcon" : "AppIconDark") }

    /// Changes the Dock icon of the running app. The app on disk is left alone: writing an icon into
    /// it would break its signature. Violet is the app's own icon, so it needs no override.
    @MainActor func apply() { NSApp.applicationIconImage = self == .violet ? nil : image }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("showInDock") private var showInDock = true
    @AppStorage("autoCheckUpdates") private var autoCheckUpdates = true
    @AppStorage(AppModel.previewKey) private var previewUpdates = UpdateCheck.isPreview(ghostStateVersion)
    @State private var folders: [String] = []
    @State private var loginItem = false
    @AppStorage("idleReminderMinutes") private var reminderMinutes = 30
    @AppStorage("notifyDownloads") private var notifyDownloads = true
    @AppStorage("notifyFinished") private var notifyFinished = true
    @AppStorage("notifyMemory") private var notifyMemory = true
    @AppStorage("notifyUpdates") private var notifyUpdates = true
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage(AppIconChoice.key) private var appIcon = AppIconChoice.violet
    @State private var toolStatus: CommandLineTool.Status = .notInstalled
    /// nil while Hugging Face is being asked.
    @State private var hub: HubAccount.Status?

    private func iconButton(_ choice: AppIconChoice) -> some View {
        let on = appIcon == choice
        return Button { appIcon = choice } label: {
            VStack(spacing: 4) {
                if let image = choice.image { Image(nsImage: image).resizable().frame(width: 56, height: 56) }
                Text(choice.title).font(.caption.weight(on ? .semibold : .regular)).foregroundStyle(on ? Spectral.ink : Spectral.inkSecondary)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? Spectral.cobalt.opacity(0.12) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? Spectral.cobalt : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(choice.title) app icon")
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    var body: some View {
        @Bindable var app = app
        // Everything stays below the title bar: macOS draws it solid in a Settings window, over whatever is behind it.
        HStack(spacing: 0) {
            SettingsSidebar(selection: $app.settingsPane, state: state)
                .frame(maxHeight: .infinity).background(Spectral.hairline.opacity(0.6))
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(app.settingsPane.title).font(.title2.weight(.semibold)).padding(.leading, 22).padding(.top, 16)
                    .accessibilityAddTraits(.isHeader)
                Form { page(app.settingsPane) }.formStyle(.grouped).scrollContentBackground(.hidden).id(app.settingsPane)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Spectral.canvas)
        }
        .frame(width: 780).frame(minHeight: 560, idealHeight: 600, maxHeight: .infinity)
        .onAppear { reload(); loginItem = app.opensAtLogin; toolStatus = app.commandLineStatus }
        .task { hub = await HubAccount.status() }
    }

    /// How a page is set now, under its name.
    private func state(_ pane: SettingsPane) -> String {
        switch pane {
        case .general:
            let look = switch appearance { case "light": "Light"; case "dark": "Dark"; default: "Matches the Mac" }
            return look + (showInDock ? ", in Dock" : ", not in Dock")
        case .memory:
            guard let m = app.state?.system, let limit = m.gpuLimitBytes else { return "GPU limit" }
            return "\(GPULimitText.gb(limit)) of \(GPULimitText.gb(m.totalBytes)) for models"
        case .folders:
            return folders.isEmpty ? "The usual places" : folders.count == 1 ? "1 folder added" : "\(folders.count) folders added"
        case .notifications:
            let on = [notifyDownloads, notifyFinished, notifyMemory, notifyUpdates].filter { $0 }.count
            return on == 4 ? "All on" : on == 0 ? "All off" : "\(on) of 4 on"
        case .huggingFace:
            switch hub {
            case nil: return "Checking…"
            case .signedOut?: return "Not signed in"
            case .signedIn?, .unchecked?: return "Signed in"
            case .refused?: return "Sign in again"
            }
        case .updates:
            return app.update.map { "Version \($0.version.hasPrefix("v") ? String($0.version.dropFirst()) : $0.version) is out" } ?? ghostStateVersion
        case .commandLine:
            switch toolStatus {
            case .installed: return "Installed"
            case .otherCopy: return "Points at another copy"
            case .notInstalled: return "Not installed"
            case .occupied: return "Can’t be installed"
            }
        }
    }

    @ViewBuilder private func page(_ pane: SettingsPane) -> some View {
        switch pane {
        case .general: general
        case .memory: GPULimitSettings(); unused
        case .folders: modelFolders
        case .notifications: notifications
        case .huggingFace: HuggingFaceSettings(status: $hub)
        case .updates: updates
        case .commandLine: commandLine
        }
    }

    @ViewBuilder private var general: some View {
        Section("Look") {
            Picker("Appearance", selection: $appearance) {
                Text("Match the Mac").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
            // Hidden in a `swift run` build, which has no icon files.
            if AppIconChoice.allCases.allSatisfy({ $0.image != nil }) {
                LabeledContent {
                    HStack(spacing: 12) { ForEach(AppIconChoice.allCases) { iconButton($0) } }
                } label: {
                    Text("App icon")
                    Text("Shown in the Dock while Ghost State is open. Finder, and the Dock when it's closed, show Violet.")
                }
                .onChange(of: appIcon) { appIcon.apply() }
            }
        }
        Section("Opening") {
            Toggle("Open at login", isOn: Binding(get: { loginItem }, set: { app.opensAtLogin = $0; loginItem = app.opensAtLogin })).accessibilityLabel("Open at login")
            Toggle("Show in Dock", isOn: $showInDock).accessibilityLabel("Show in Dock")
                .onChange(of: showInDock) { applyDockPolicy(showInDock) }
            Text("The menu bar icon is always there. Closing the window keeps models running.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Both idle settings in one place (UX S3).
    @ViewBuilder private var unused: some View {
        Section("When a model sits unused") {
            Picker("Stop it", selection: Binding(get: { app.idleMinutes ?? 0 }, set: { app.setIdle($0 == 0 ? nil : $0) })) {
                Text("Never").tag(0)
                Text("After 15 minutes").tag(15)
                Text("After 30 minutes").tag(30)
                Text("After 1 hour").tag(60)
                Text("After 2 hours").tag(120)
            }
            .help("Works for any model whose requests go through Ghost State's router, and for engines that report their own activity (llama.cpp, Splash).")
            Picker("Remind me", selection: $reminderMinutes) {
                Text("Never").tag(0)
                Text("After 15 minutes").tag(15)
                Text("After 30 minutes").tag(30)
                Text("After 1 hour").tag(60)
            }
            Text("Stopping a model frees its memory. The reminder has a Stop button, and comes sooner when memory is short.")
                .font(.caption).foregroundStyle(.secondary)
                .help("One reminder each time a model goes unused; after 10 minutes when memory is short. Not sent if Ghost State would stop the model sooner itself.")
        }
    }

    @ViewBuilder private var modelFolders: some View {
        Section("Downloads go to") {
            LabeledContent {
                Button("Show in Finder") {
                    let dir = GhostPaths.modelsDirectory
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: dir))
                }
            } label: {
                Text(Fmt.path(GhostPaths.modelsDirectory))
                    .font(.callout.monospaced())
            }
            Text("Models from Discover are kept here. The folder is hidden in Finder.")
                .font(.caption).foregroundStyle(.secondary)
                .help("Copies Ghost State makes, such as one-file copies for Splash, are kept here too. Hidden like ~/.ollama and ~/.lmstudio.")
        }
        Section("Also look in") {
            ForEach(folders, id: \.self) { f in
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(Fmt.path(f)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Show") { app.reveal(f) }.buttonStyle(.borderless)
                    Button { app.removeFolder(f); reload() } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("Stop scanning this folder (nothing is deleted)")
                }
            }
            Button("Add Folder…") { pickFolder() }
            Text("Ghost State always looks in its own folder, the Hugging Face cache, LM Studio, Ollama and ComfyUI. Add any others that hold GGUF files.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var notifications: some View {
        Section("Tell me") {
            Toggle("When a download finishes", isOn: $notifyDownloads).accessibilityLabel("When a download finishes")
            Toggle("When a start, benchmark or other task finishes", isOn: $notifyFinished).accessibilityLabel("When a start, benchmark or other task finishes")
            Toggle("When memory is short while a model runs (at most once an hour)", isOn: $notifyMemory).accessibilityLabel("When memory is short while a model runs (at most once an hour)")
            Toggle("When a new version of Ghost State is out", isOn: $notifyUpdates).accessibilityLabel("When a new version of Ghost State is out")
            Text("Failures are always shown. Notifications appear only while Ghost State is in the background.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var updates: some View {
        Section("Ghost State") {
            LabeledContent("This version", value: ghostStateVersion)
            if let u = app.update { UpdateRow(release: u) }
            LabeledContent(app.lastUpdateCheck ?? "Check for a newer version") {
                Button("Check Now") { Task { await app.checkForUpdates(force: true) } }
            }
        }
        Section("Checking") {
            Toggle("Check for updates automatically", isOn: $autoCheckUpdates).accessibilityLabel("Check for updates automatically")
            Toggle("Include preview versions", isOn: $previewUpdates).accessibilityLabel("Include preview versions")
                .help("Newer versions of Ghost State that testers try before everyone gets them.")
                .onChange(of: previewUpdates) { Task { await app.checkForUpdates(force: true) } }
            Text("Once a day for Ghost State and every 6 hours for engines. Nothing about you or your models is sent.")
                .font(.caption).foregroundStyle(.secondary)
                .help("Asks GitHub about Ghost State, and Homebrew, PyPI and GitHub about engines, for version numbers only. Off, nothing is checked until you ask.")
        }
    }

    @ViewBuilder private var commandLine: some View {
        Section("Command line") {
            LabeledContent("ghoststate") {
                switch toolStatus {
                case .installed:
                    HStack {
                        Text("In \((CommandLineTool.defaultLink as NSString).deletingLastPathComponent)").foregroundStyle(.secondary)
                        Button("Remove…") { app.removeCommandLineTool(); toolStatus = app.commandLineStatus }
                    }
                case .otherCopy(let path):
                    HStack {
                        Text("Points at another copy").foregroundStyle(.secondary).help(path)
                        Button("Update…") { app.installCommandLineTool(); toolStatus = app.commandLineStatus }
                    }
                case .notInstalled:
                    Button("Install…") { app.installCommandLineTool(); toolStatus = app.commandLineStatus }
                case .occupied(let path):
                    Text("\(CommandLineTool.defaultLink) is another program's").foregroundStyle(.secondary).help(path)
                }
            }
            Text("Puts the ghoststate command in \(CommandLineTool.defaultLink), so it works in any Terminal window: ghoststate status, ghoststate claude MODEL, and the rest.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Helper") {
            LabeledContent("Version", value: app.state?.version ?? "—")
            LabeledContent("API", value: "http://127.0.0.1:\(app.config.port)/v1")
            LabeledContent("Data folder") {
                Button("Show in Finder") { app.reveal(GhostPaths.defaultStateDirectory.path) }
            }
        }
    }

    private func reload() { folders = app.config.modelDirectories }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        if panel.runModal() == .OK, let url = panel.url { app.addFolder(url); reload() }
    }
}

@MainActor func applyDockPolicy(_ show: Bool) {
    NSApp.setActivationPolicy(show ? .regular : .accessory)
    if show { NSApp.activate() }
}

/// A newer Ghost State is out: install it, or how to get it when this copy can't replace itself.
struct UpdateRow: View {
    @Environment(AppModel.self) private var app
    let release: UpdateCheck.Release
    private var version: String { release.version.hasPrefix("v") ? String(release.version.dropFirst()) : release.version }

    var body: some View {
        LabeledContent {
            HStack {
                if app.installingUpdate { ProgressView().controlSize(.small); Text("Downloading and checking…").foregroundStyle(.secondary) }
                else {
                    if let notes = URL(string: release.pageURL) { Link("What's New", destination: notes) }
                    switch SelfUpdate.way(app: Bundle.main.bundleURL) {
                    case .install where release.downloadURL != nil:
                        Button("Install and Reopen") { app.installUpdate(release) }.buttonStyle(.borderedProminent)
                    case .homebrew(let command): CopyButton(text: command)
                    default: if let url = URL(string: release.downloadURL ?? release.pageURL) { Link("Download", destination: url) }
                    }
                }
            }
        } label: {
            Text("Version \(version) is out")
            switch SelfUpdate.way(app: Bundle.main.bundleURL) {
            case .install: Text("Models keep running while Ghost State reopens.")
            case .homebrew(let command): Text("Installed with Homebrew. Run: \(command)")
            case .manual(let why): Text(why)
            }
        }
    }
}
