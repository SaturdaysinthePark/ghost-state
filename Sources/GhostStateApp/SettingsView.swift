import AppKit
import GhostCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("showInDock") private var showInDock = true
    @State private var folders: [String] = []
    @State private var loginItem = false

    var body: some View {
        Form {
            Section("Ghost State models") {
                LabeledContent {
                    Button("Show in Finder") {
                        let dir = GhostPaths.modelsDirectory
                        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(URL(fileURLWithPath: dir))
                    }
                } label: {
                    Text(GhostPaths.modelsDirectory.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.callout.monospaced())
                }
                Text("Copies Ghost State makes (such as one-file copies for Splash) are kept here. The folder is hidden in Finder, like ~/.ollama and ~/.lmstudio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Model folders") {
                Text("Ghost State always looks in its own folder, the Hugging Face cache, LM Studio, Ollama and ComfyUI. Add any other folders that hold GGUF files.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(folders, id: \.self) { f in
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(f).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Show") { app.reveal(f) }.buttonStyle(.borderless)
                        Button { app.removeFolder(f); reload() } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Stop scanning this folder (nothing is deleted)")
                    }
                }
                Button("Add Folder…") { pickFolder() }
            }
            Section("Memory") {
                Picker("Stop idle models", selection: Binding(get: { app.idleMinutes ?? 0 }, set: { app.setIdle($0 == 0 ? nil : $0) })) {
                    Text("Never").tag(0)
                    Text("After 15 minutes").tag(15)
                    Text("After 30 minutes").tag(30)
                    Text("After 1 hour").tag(60)
                    Text("After 2 hours").tag(120)
                }
                Text("Frees memory when a model has had no requests for a while. Works for engines that report their activity (llama.cpp).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("App") {
                Toggle("Open at login", isOn: Binding(get: { loginItem }, set: { app.opensAtLogin = $0; loginItem = app.opensAtLogin }))
                Toggle("Show in Dock", isOn: $showInDock)
                    .onChange(of: showInDock) { applyDockPolicy(showInDock) }
                Text("The menu bar icon is always there. Closing the window keeps models running.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Updates") {
                LabeledContent("This version", value: ghostStateVersion)
                if let u = app.update, let url = URL(string: u.downloadURL ?? u.pageURL) {
                    Link("Download version \(u.version)", destination: url)
                }
                HStack {
                    Button("Check Now") { Task { await app.checkForUpdates(force: true) } }
                    if let s = app.lastUpdateCheck { Text(s).font(.caption).foregroundStyle(.secondary) }
                }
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
        .frame(width: 540, height: 600)
        .onAppear { reload(); loginItem = app.opensAtLogin }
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
