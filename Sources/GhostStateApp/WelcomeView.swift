import GhostCore
import SwiftUI

/// First run, as three short steps (UX W1): what Ghost State found, start one model, then use it
/// from the tools on this Mac. Every step can be skipped, and Help › Welcome Guide opens it again.
struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("welcomed") private var welcomed = false
    @AppStorage("connectTool") private var connectTool = ConnectGuide.Tool.claudeCode.rawValue
    @AppStorage("connectToolChosen") private var connectToolChosen = false
    var onDiscover: () -> Void = {}
    var onGo: (SidebarItem) -> Void = { _ in }

    @State private var page = 0
    @State private var pick: String?
    @State private var tools: [ConnectGuide.Tool] = []

    /// Up to three models that fit now, smallest first: the smallest starts fastest, so it is the default.
    /// One copy per model (the same model in two formats is one choice), and files only: Apple's
    /// built-in model needs Apple Intelligence and is listed in Models.
    private var suggestions: [ModelRecord] {
        var seen = Set<String>()
        let fitting = app.textModels
            .filter { $0.sizeBytes > 0 && app.fitVerdict($0) == .fits }
            .sorted { $0.sizeBytes < $1.sizeBytes }
            .filter { seen.insert(ModelNames.title($0).lowercased()).inserted }
        guard fitting.count > 3 else { return fitting }
        return [fitting[0], fitting[fitting.count / 2], fitting[fitting.count - 1]]
    }
    private var hasFiles: Bool { app.models.contains { !$0.path.hasPrefix("apple://") } }
    private var chosen: ModelRecord? {
        // Nothing downloaded yet: Apple's built-in model, when this Mac has it.
        suggestions.first { $0.id == pick } ?? suggestions.first
            ?? (hasFiles ? nil : app.models.first { $0.path.hasPrefix("apple://") && !$0.engines.isEmpty })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                GhostOrb(mode: .idle, size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Ghost State").font(.title2.weight(.semibold))
                    Text("Every local model and engine on this Mac, in one place.").foregroundStyle(.secondary)
                }
                Spacer()
                StepDots(count: 3, current: page)
            }
            Group {
                switch page {
                case 0: found
                case 1: start
                default: connect
                }
            }
            .frame(maxWidth: .infinity, minHeight: 250, alignment: .topLeading)
            Text("Your prompts, answers and models stay on this Mac. No account, no telemetry.")
                .font(.caption).foregroundStyle(.secondary)
            footer
        }
        .padding(28)
        .frame(width: 580)
        .task {
            tools = await Task.detached { ConnectGuide.Tool.detected() }.value
            if pick == nil { pick = suggestions.first?.id }
        }
    }

    // MARK: 1. what was found

    private var found: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("1  Here's what's on this Mac").font(.headline)
            if let lib = app.library {
                let labels = Set(app.models.map(\.sourceLabel)).subtracting(["Built into macOS"])
                let sources = labels.sorted().map { $0 == "Folder" ? "your own folders" : $0 }
                let files = app.models.filter { !$0.path.hasPrefix("apple://") }.count
                if files == 0 {
                    Text(app.models.isEmpty ? "No models yet. Discover has ones that fit this Mac."
                         : "No downloaded models yet. Apple's built-in model works right away, and Discover has more that fit this Mac.")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("\(files) \(files == 1 ? "model" : "models") (\(Fmt.disk(lib.totalBytes))) from \(ListFormatter.localizedString(byJoining: sources)).")
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Looking for models…") }
            }
            let ready = app.engines.filter(\.installed).map(\.name)
            Text(ready.isEmpty ? "No engines found yet. The Engines screen shows how to get one; nothing is installed without asking."
                 : "Engines ready: \(ListFormatter.localizedString(byJoining: ready)).")
                .foregroundStyle(.secondary)
            if suggestions.isEmpty, !hasFiles {
                Button("Find a Model") { finish(); onDiscover() }
            } else if suggestions.isEmpty {
                Text("None of your models fits in the memory free right now. Discover finds one that does.")
                    .foregroundStyle(Spectral.amber)
            } else {
                Text("These fit in memory now:").font(.callout.weight(.semibold)).padding(.top, 4)
                ForEach(suggestions) { m in
                    Button { pick = m.id } label: {
                        HStack(spacing: 10) {
                            Image(systemName: chosen?.id == m.id ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(chosen?.id == m.id ? Spectral.cobalt : Spectral.inkTertiary)
                            FitDot(verdict: .fits)
                            Text(ModelNames.title(m)).lineLimit(1).truncationMode(.middle)
                            Text(ModelNames.chip(m)).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(ModelNames.size(m)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6).padding(.horizontal, 10)
                        .background(chosen?.id == m.id ? Spectral.inset : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(m.name)
                }
            }
        }
        .font(.callout)
    }

    // MARK: 2. start one

    private var start: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("2  Start a model").font(.headline)
            if let m = chosen, let engine = app.preferredEngine(m) {
                let running = app.isRunning(m)
                let starting = app.engines.contains { $0.status == .starting && $0.run?.modelID == m.id }
                Text("\(ModelNames.title(m)) on \(app.engineName(engine)). \(m.sizeBytes > 0 ? "Ghost State loads it into memory; it stays there until you stop it." : "It's part of macOS, so there's nothing to download.")")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if running {
                        Label("Running", systemImage: "checkmark.circle.fill").foregroundStyle(Spectral.ok)
                        Button("Open Chat") { finish(); onGo(.chat) }
                    } else if starting {
                        ProgressView().controlSize(.small)
                        Text("Starting…").foregroundStyle(.secondary)
                    } else {
                        Button("Start \(ModelNames.title(m))") { app.requestStart(m, on: engine) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                Text("Once it runs, Chat is one place to try it. Tools on this Mac can use it too: that's the next step.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No model that fits is ready to start.")
                Button("Find a Model") { finish(); onDiscover() }
            }
        }
        .font(.callout)
    }

    // MARK: 3. use it from your tools

    private var connect: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("3  Use it from your tools").font(.headline)
            Text("Tools send requests to \(ConnectGuide.baseURL(port: app.routerPort))/v1, and Ghost State starts the model they name.")
                .fixedSize(horizontal: false, vertical: true)
            if tools.isEmpty {
                Text("No coding tools or chat apps found on this Mac. Connect has setup for 17 of them, and for scripts.")
                    .foregroundStyle(.secondary)
                Button("Open Connect") { finish(); onGo(.connect) }
            } else {
                Text("Found on this Mac. Pick one to set it up:").font(.callout.weight(.semibold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                    ForEach(tools) { t in
                        Button {
                            connectTool = t.rawValue; connectToolChosen = true
                            finish(); onGo(.connect)
                        } label: {
                            Label(t.title, systemImage: "arrow.right.circle")
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                            .buttonStyle(.bordered)
                        .help("Open Connect set up for \(t.title)")
                        .accessibilityLabel("Set up \(t.title)")
                    }
                }
            }
            if app.commandLineStatus != .installed {
                // From a disk image the `ghoststate` command is inside the app, not on the PATH (CLI-01).
                HStack(spacing: 6) {
                    Text("Prefer the terminal?").foregroundStyle(.secondary)
                    Button("Install Command Line Tool…") { app.installCommandLineTool() }.buttonStyle(.link)
                }
            }
            Toggle("Open Ghost State at login", isOn: Binding(get: { app.opensAtLogin }, set: { app.opensAtLogin = $0 }))
        }
        .font(.callout)
    }

    // MARK: footer

    private var footer: some View {
        HStack {
            Spacer()
            if page > 0 { Button("Back") { withAnimation(Spectral.quick) { page -= 1 } } }
            Button("Skip") { finish() }
                .help("Close the guide. Help › Welcome Guide opens it again.")
            Button(page == 2 ? "Done" : "Next") {
                if page == 2 { finish() } else { withAnimation(Spectral.quick) { page += 1 } }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func finish() { welcomed = true; dismiss() }
}

/// Which of a few steps is showing.
private struct StepDots: View {
    let count: Int
    let current: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Circle().fill(i == current ? Spectral.cobalt : Spectral.hairline).frame(width: 7, height: 7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current + 1) of \(count)")
    }
}
