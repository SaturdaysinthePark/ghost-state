import GhostCore
import SwiftUI

/// Shown on first launch: what Ghost State found, what is missing, and how to use it.
struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("welcomed") private var welcomed = false
    var onDiscover: () -> Void = {}

    /// The smallest runnable language model that fits: the one-click first start.
    private var firstModel: ModelRecord? {
        app.textModels.filter { app.fit($0, context: 8192, options: LaunchOptions(contextTokens: 8192))?.verdict == .fits }
            .min { $0.sizeBytes < $1.sizeBytes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                GhostOrb(mode: .idle, size: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Ghost State").font(.title.weight(.semibold))
                    Text("Every local model and engine on this Mac, in one place.").foregroundStyle(.secondary)
                }
            }

            step(1, "Your models", systemImage: "shippingbox") {
                if let lib = app.library {
                    Text("Found \(lib.modelCount) models (\(Fmt.disk(lib.totalBytes))) in the Hugging Face cache, LM Studio, Ollama, ComfyUI and Ghost State's own folder.")
                } else {
                    Text("Looking for models…")
                }
                Text("Keep models elsewhere? Add the folder in Settings. Need one? Use Discover.").foregroundStyle(.secondary)
            }

            step(2, "Your engines", systemImage: "gearshape.2") {
                let installed = app.engines.filter(\.installed).map(\.name)
                let missing = app.engines.filter { !$0.installed }.map(\.name)
                Text(installed.isEmpty ? "No engines found yet." : "Ready: \(installed.joined(separator: ", ")).")
                if !missing.isEmpty {
                    Text("Not installed: \(missing.joined(separator: ", ")). The Engines screen shows how to get each one; Ghost State installs nothing without asking.")
                        .foregroundStyle(.secondary)
                }
            }

            step(3, "Use them anywhere", systemImage: "point.3.filled.connected.trianglepath.dotted") {
                Text("Coding tools and scripts can use any model at \(ConnectGuide.baseURL(port: app.routerPort))/v1; Ghost State starts the model on demand. The Connect screen has settings for Claude Code, OpenCode and Cline.")
                if app.commandLineStatus != .installed {
                    // From a disk image the `ghoststate` command is inside the app, not on the PATH (CLI-01).
                    HStack(spacing: 6) {
                        Text("Prefer the terminal? Add the ghoststate command.").foregroundStyle(.secondary)
                        Button("Install Command Line Tool…") { app.installCommandLineTool() }.buttonStyle(.link)
                    }
                    .font(.callout)
                }
            }

            Toggle("Open Ghost State at login", isOn: Binding(get: { app.opensAtLogin }, set: { app.opensAtLogin = $0 }))
            HStack {
                Text("Your prompts, answers and models stay on this Mac. No account, no telemetry.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let m = firstModel, let engine = app.preferredEngine(m) {
                    Button("Later") { welcomed = true; dismiss() }
                    Button("Start \(m.name)") { welcomed = true; dismiss(); app.requestStart(m, on: engine) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .help("Starts the smallest model that fits comfortably, so you can try it in Chat or from a tool")
                } else {
                    Button("Later") { welcomed = true; dismiss() }
                    Button("Find a Model") { welcomed = true; dismiss(); onDiscover() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(28)
        .frame(width: 560)
    }

    private func step<Content: View>(_ n: Int, _ title: String, systemImage: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage).font(.title2).foregroundStyle(.tint).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                content().font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
