import GhostCore
import SwiftUI

/// Shown on first launch: what Ghost State found, what is missing, and how to use it.
struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("welcomed") private var welcomed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                if let icon = NSImage(named: "AppIcon") ?? NSApp.applicationIconImage {
                    Image(nsImage: icon).resizable().frame(width: 64, height: 64)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Ghost State").font(.title.weight(.semibold))
                    Text("Every local model and engine on this Mac, in one place.").foregroundStyle(.secondary)
                }
            }

            step(1, "Your models", systemImage: "shippingbox") {
                if let lib = app.library {
                    Text("Found \(lib.modelCount) models (\(Fmt.bytes(lib.totalBytes))) in the Hugging Face cache, LM Studio, Ollama, ComfyUI and Ghost State's own folder.")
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
            }

            Toggle("Open Ghost State at login", isOn: Binding(get: { app.opensAtLogin }, set: { app.opensAtLogin = $0 }))
            HStack {
                Text("Ghost State runs on this Mac only. No account, no telemetry.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Get Started") { welcomed = true; dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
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
