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
    @State private var folders: [String] = []
    @State private var loginItem = false
    @AppStorage("idleReminderMinutes") private var reminderMinutes = 30
    @AppStorage("notifyDownloads") private var notifyDownloads = true
    @AppStorage("notifyFinished") private var notifyFinished = true
    @AppStorage("notifyMemory") private var notifyMemory = true
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage(AppIconChoice.key) private var appIcon = AppIconChoice.violet
    @State private var toolStatus: CommandLineTool.Status = .notInstalled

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
        Form {
            GPULimitSettings()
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
                Text("Models you download in Discover, and copies Ghost State makes (such as one-file copies for Splash), are kept here. The folder is hidden in Finder, like ~/.ollama and ~/.lmstudio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Also look in") {
                Text("Ghost State always looks in its own folder, the Hugging Face cache, LM Studio, Ollama and ComfyUI. Add any other folders that hold GGUF files.")
                    .font(.callout).foregroundStyle(.secondary)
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
            }
            // Both idle settings in one place (UX S3).
            Section("When a model sits unused") {
                Picker("Stop it", selection: Binding(get: { app.idleMinutes ?? 0 }, set: { app.setIdle($0 == 0 ? nil : $0) })) {
                    Text("Never").tag(0)
                    Text("After 15 minutes").tag(15)
                    Text("After 30 minutes").tag(30)
                    Text("After 1 hour").tag(60)
                    Text("After 2 hours").tag(120)
                }
                Text("Frees memory when a model has had no requests for a while. Works for any model whose requests go through Ghost State's router, and for engines that report their own activity (llama.cpp, Splash).")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Remind me", selection: $reminderMinutes) {
                    Text("Never").tag(0)
                    Text("After 15 minutes").tag(15)
                    Text("After 30 minutes").tag(30)
                    Text("After 1 hour").tag(60)
                }
                Text("A notification with a Stop button, once per idle stretch. When your Mac is short of memory it comes after 10 minutes. Not sent if Ghost State would stop the model sooner itself.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Notifications") {
                Toggle("When a download finishes", isOn: $notifyDownloads).accessibilityLabel("When a download finishes")
                Toggle("When a start, benchmark or other task finishes", isOn: $notifyFinished).accessibilityLabel("When a start, benchmark or other task finishes")
                Toggle("When memory is short while a model runs (at most once an hour)", isOn: $notifyMemory).accessibilityLabel("When memory is short while a model runs (at most once an hour)")
                Text("Failures are always shown. Notifications appear only while Ghost State is in the background.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("App") {
                Picker("Appearance", selection: $appearance) {
                    Text("Match the Mac").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                Toggle("Open at login", isOn: Binding(get: { loginItem }, set: { app.opensAtLogin = $0; loginItem = app.opensAtLogin })).accessibilityLabel("Open at login")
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
                Toggle("Show in Dock", isOn: $showInDock).accessibilityLabel("Show in Dock")
                    .onChange(of: showInDock) { applyDockPolicy(showInDock) }
                Text("The menu bar icon is always there. Closing the window keeps models running.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HuggingFaceSettings()
            Section("Updates") {
                LabeledContent("This version", value: ghostStateVersion)
                if let u = app.update { UpdateRow(release: u) }
                HStack {
                    Button("Check Now") { Task { await app.checkForUpdates(force: true) } }
                    if let s = app.lastUpdateCheck { Text(s).font(.caption).foregroundStyle(.secondary) }
                }
                Toggle("Check for updates automatically", isOn: $autoCheckUpdates).accessibilityLabel("Check for updates automatically")
                Text("Once a day for Ghost State (GitHub) and every 6 hours for engines (Homebrew, PyPI, GitHub). Only version numbers are asked for; nothing about you or your models is sent. Off, nothing is checked until you ask.")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
        .formStyle(.grouped)
        .frame(width: 560, height: 680)
        .onAppear { reload(); loginItem = app.opensAtLogin; toolStatus = app.commandLineStatus }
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
