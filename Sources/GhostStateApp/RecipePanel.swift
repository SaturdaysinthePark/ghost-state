import GhostCore
import SwiftUI

/// An app recipe in three steps: install its app, download a checkpoint, start it (then open it).
/// Shown on its Discover card and on the Engines screen.
struct RecipePanel: View {
    @Environment(AppModel.self) private var app
    let recipe: AppRecipe
    @State private var checkpoint = ""
    @State private var confirmInstall = false

    private var engine: EngineState? { app.engines.first { $0.id == recipe.engineID } }
    private var installed: Bool { engine?.installed == true }
    private var installing: JobRecord? { app.runningJobs.first { $0.kind == "install" && $0.label.hasSuffix(recipe.name) } }
    private func model(_ file: String) -> ModelRecord? {
        let path = recipe.checkpointDirectory() + "/" + file
        return app.models.first { $0.path == path }
    }
    private var downloading: JobRecord? { app.downloadQueue.first { $0.label.contains(checkpoint) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "cube.transparent").font(.title2).foregroundStyle(Spectral.mint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Runs in its own app: \(recipe.name)").font(.headline)
                    Text(recipe.summary).font(.callout).foregroundStyle(Spectral.inkSecondary)
                }
            }
            if recipe.license.restricted, let url = URL(string: recipe.license.url) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "doc.text").foregroundStyle(Spectral.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(recipe.license.name). Ghost State installs it for you; check the terms fit what you will do with it.")
                            .font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                        Link("Read the licence", destination: url).font(.caption)
                    }
                }
            }
            step(1, "Install \(recipe.name)", done: installed) {
                if installed {
                    Text("Installed in ~/.ghoststate/apps/\(recipe.id)").font(.caption).foregroundStyle(Spectral.inkTertiary)
                } else if let job = installing {
                    HStack { ProgressView().controlSize(.small); Text("Installing… \(Fmt.duration(job.elapsed())) so far; this takes a few minutes.").font(.callout).foregroundStyle(Spectral.inkSecondary) }
                } else {
                    Button("Install \(recipe.name)…") { confirmInstall = true }.buttonStyle(.borderedProminent)
                    Text("Gets its code from \(host(recipe.source.git)) and sets it up with its own script. Nothing else on your Mac changes.")
                        .font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            step(2, "Download a checkpoint", done: model(checkpoint) != nil) {
                Dropdown(recipe.checkpoints.map { ($0.file, $0.title) }, selection: $checkpoint)
                if model(checkpoint) != nil {
                    Label("Downloaded", systemImage: "checkmark").font(.caption).foregroundStyle(Spectral.ok)
                } else if let job = downloading {
                    PixelProgress(value: job.progress ?? 0).frame(height: 8)
                } else {
                    Button("Download") { app.downloadFiles(repo: recipe.huggingFace, files: [checkpoint]) }
                }
            }
            step(3, "Start it", done: engine?.run != nil, last: true) {
                if let e = engine, let run = e.run {
                    HStack {
                        if let web = e.webURL, let url = URL(string: web) {
                            Link(destination: url) { Label("Open \(recipe.name)", systemImage: "safari") }.buttonStyle(.borderedProminent)
                        } else {
                            ProgressView().controlSize(.small); Text("Starting… the first start downloads more of what it needs.").font(.callout).foregroundStyle(Spectral.inkSecondary)
                        }
                        Spacer()
                        IconAction("Stop \(recipe.name)", systemImage: "stop.fill", tint: Spectral.danger) { app.stop(e.id) }
                    }
                    Text(run.modelName).font(.caption).foregroundStyle(Spectral.inkTertiary)
                } else {
                    Button { if let m = model(checkpoint) { app.requestStart(m, on: recipe.engineID) } } label: {
                        Label("Start \(recipe.name)", systemImage: "play.fill")
                    }
                    .disabled(!installed || model(checkpoint) == nil || app.isBusy)
                }
            }
        }
        .onAppear { if checkpoint.isEmpty { checkpoint = recipe.checkpoints.first { model($0.file) != nil }?.file ?? recipe.recommendedCheckpoint?.file ?? "" } }
        .alert("Install \(recipe.name)?", isPresented: $confirmInstall) {
            Button("Install") { app.install(recipe.engineID) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Ghost State will get \(recipe.name)'s code from \(recipe.source.git) into ~/.ghoststate/apps/\(recipe.id) and run its setup (\(recipe.setup.map { $0.joined(separator: " ") }.joined(separator: "; "))). That downloads its own tools and Python packages and takes a few minutes.\n\n\(recipe.license.name).")
        }
    }

    private func host(_ git: String) -> String { URL(string: git)?.host ?? git }

    private func step<C: View>(_ n: Int, _ title: String, done: Bool, last: Bool = false, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Spectral.ok : Spectral.ink).frame(width: 22, height: 22)
                if done { Image(systemName: "checkmark").font(.caption2.weight(.heavy)).foregroundStyle(Spectral.surface) }
                else { Text("\(n)").font(Spectral.number(12)).foregroundStyle(Spectral.surface) }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.callout.weight(.semibold))
                content()
            }
            Spacer(minLength: 0)
        }
    }
}
