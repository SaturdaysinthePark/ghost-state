import GhostCore
import SwiftUI

/// An app recipe in three steps: install its app, download a checkpoint, start it (then open it).
/// One layout for every step: number on a rail, what it is and where it stands, and its action on
/// the right; only the next step's action is highlighted. Shown on Discover and on Engines.
struct RecipePanel: View {
    @Environment(AppModel.self) private var app
    let recipe: AppRecipe
    @State private var checkpoint = ""
    @State private var confirmInstall = false
    @State private var sizes: [String: Int64] = [:]

    private var engine: EngineState? { app.engines.first { $0.id == recipe.engineID } }
    private var installed: Bool { engine?.installed == true }
    private var installing: JobRecord? { app.runningJobs.first { $0.kind == "install" && $0.label.hasSuffix(recipe.name) } }
    private func model(_ file: String) -> ModelRecord? {
        let path = recipe.checkpointDirectory() + "/" + file
        return app.models.first { $0.path == path }
    }
    private var downloaded: Bool { model(checkpoint) != nil }
    private var downloading: JobRecord? { app.downloadQueue.first { !checkpoint.isEmpty && $0.label.contains(checkpoint) } }
    private var running: Bool { engine?.run != nil }
    /// The first step not done yet: its action is the highlighted one.
    private var next: Int { !installed ? 1 : !downloaded ? 2 : running ? 0 : 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "cube.transparent").font(.title2).foregroundStyle(Spectral.mint).frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Runs in its own app").font(.headline)
                    Text(recipe.summary).font(.callout).foregroundStyle(Spectral.inkSecondary)
                    if recipe.license.restricted, let url = URL(string: recipe.license.url) {
                        HStack(spacing: 4) {
                            Text(recipe.license.name + ".").foregroundStyle(Spectral.inkTertiary)
                            Link("Read it", destination: url)
                        }
                        .font(.caption)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                step(1, "Install \(recipe.name)", detail: installDetail, done: installed) {
                    if !installed && installing == nil {
                        action("Install…", n: 1) { confirmInstall = true }
                    } else if installing != nil {
                        ProgressView().controlSize(.small)
                    }
                }
                step(2, "Download a checkpoint", detail: downloadDetail, done: downloaded) {
                    if !downloaded && downloading == nil {
                        action("Download\(size(checkpoint).map { " " + $0 } ?? "")", n: 2) { app.downloadFiles(repo: recipe.huggingFace, files: [checkpoint]) }
                            .disabled(checkpoint.isEmpty)
                    }
                } below: {
                    Dropdown(recipe.checkpoints.map { c in (c.file, c.title + (model(c.file) != nil ? "  ✓" : size(c.file).map { "  ·  " + $0 } ?? "")) },
                             selection: $checkpoint)
                        .frame(maxWidth: 420)
                    if let job = downloading { PixelProgress(value: job.progress ?? 0).frame(maxWidth: 420).frame(height: 8) }
                }
                step(3, running ? "\(recipe.name) is running" : "Start it", detail: startDetail, done: running, last: true) {
                    if let e = engine, e.run != nil {
                        HStack(spacing: 8) {
                            if let web = e.webURL, let url = URL(string: web) {
                                Link(destination: url) { Label("Open \(recipe.name)", systemImage: "safari") }.buttonStyle(.borderedProminent)
                            } else {
                                ProgressView().controlSize(.small)
                            }
                            IconAction("Stop \(recipe.name)", systemImage: "stop.fill", tint: Spectral.danger, size: 26) { app.stop(e.id) }
                        }
                    } else {
                        action("Start", n: 3) { if let m = model(checkpoint) { app.requestStart(m, on: recipe.engineID) } }
                            .disabled(!installed || !downloaded || app.isEngineBusy)
                    }
                }
            }
        }
        .onAppear { if checkpoint.isEmpty { checkpoint = recipe.checkpoints.first { model($0.file) != nil }?.file ?? recipe.recommendedCheckpoint?.file ?? "" } }
        .task {
            let files = await app.hubFiles(recipe.huggingFace)
            sizes = Dictionary(files.map { ($0.path, $0.size) }, uniquingKeysWith: { a, _ in a })
        }
        .alert("Install \(recipe.name)?", isPresented: $confirmInstall) {
            Button("Install") { app.install(recipe.engineID) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Ghost State will get \(recipe.name)'s code from \(recipe.source.git) into ~/.ghoststate/apps/\(recipe.id) and run its setup (\(recipe.setup.map { $0.joined(separator: " ") }.joined(separator: "; "))). That downloads its own tools and Python packages and takes a few minutes.\n\n\(recipe.license.name).")
        }
    }

    // MARK: words

    private var installDetail: String {
        if installed { return "In ~/.ghoststate/apps/\(recipe.id)" }
        if let job = installing { return "Installing… \(Fmt.duration(job.elapsed())) so far; this takes a few minutes" }
        return "Gets its code from \(URL(string: recipe.source.git)?.host ?? "its source") and runs its own setup. Nothing else changes."
    }
    private var downloadDetail: String {
        if downloaded { return "Downloaded to ~/.ghoststate/models/\(recipe.huggingFace)" }
        if let job = downloading { return job.waiting == true ? "Waiting its turn" : "Downloading… \(Int((job.progress ?? 0) * 100))%" }
        return "Choose one; the first is the quickest."
    }
    private var startDetail: String {
        if let e = engine, e.run != nil { return e.webURL == nil ? "Starting… the first start downloads more of what it needs" : "Open it to turn a photo into a 3D object" }
        if !installed { return "After installing" }
        if !downloaded { return "After downloading a checkpoint" }
        return "Opens its own page in your browser"
    }

    private func size(_ file: String) -> String? { sizes[file].map { Fmt.disk($0) } }

    // MARK: layout

    /// The step's action: highlighted when it is the next thing to do.
    @ViewBuilder private func action(_ title: String, n: Int, _ run: @escaping () -> Void) -> some View {
        if n == next {
            Button(title, action: run).buttonStyle(.borderedProminent)
        } else {
            Button(title, action: run).buttonStyle(.bordered)
        }
    }

    private func step<Trailing: View, Below: View>(_ n: Int, _ title: String, detail: String, done: Bool, last: Bool = false,
                                                  @ViewBuilder _ trailing: () -> Trailing,
                                                  @ViewBuilder below: () -> Below = { EmptyView() }) -> some View {
        let current = n == next
        return HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(done ? Spectral.ok : current ? Spectral.ink : Spectral.inset).frame(width: 24, height: 24)
                    Circle().strokeBorder(done || current ? .clear : Spectral.hairline).frame(width: 24, height: 24)
                    if done { Image(systemName: "checkmark").font(.caption2.weight(.heavy)).foregroundStyle(.white) }
                    else { Text("\(n)").font(Spectral.number(12)).foregroundStyle(current ? Spectral.surface : Spectral.inkTertiary) }
                }
                if !last { Rectangle().fill(done ? Spectral.ok.opacity(0.5) : Spectral.hairline).frame(width: 1.5).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.callout.weight(.semibold)).foregroundStyle(done || current ? Spectral.ink : Spectral.inkSecondary)
                        Text(detail).font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    trailing()
                }
                below()
            }
            .padding(.bottom, last ? 0 : 18)
        }
    }
}
