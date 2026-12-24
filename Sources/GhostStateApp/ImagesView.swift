import AppKit
import GhostCore
import SwiftUI
import UniformTypeIdentifiers

/// Images: describe a picture, watch it being drawn, and keep it. Everything goes through the router, as
/// it would from any other app, so what works here works there.
struct ImagesView: View {
    @Environment(AppModel.self) private var app
    @State private var choosing = false
    @State private var dropping = false

    private var usable: [ModelRecord] { app.models.filter { $0.kind == .image && !ImageModelSet.engines.isDisjoint(with: $0.engines) } }

    var body: some View {
        let studio = app.images
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    ImageForm(models: usable, choosing: $choosing).frame(width: 316)
                    ImageStage()
                }
                YourPictures()
                ImageModelsCard()
            }
            .frame(maxWidth: Spectral.readableWidth, alignment: .leading)
            .padding(Spectral.pageInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .solidHeader()
        .navigationTitle("Images")
        .onAppear { studio.reload(); chooseModel() }
        .onChange(of: usable.map(\.name)) { chooseModel() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.image]) { result in
            guard let url = try? result.get() else { return }
            let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            studio.use(try? Data(contentsOf: url))
        }
        .onDrop(of: [.image, .fileURL], isTargeted: $dropping) { providers in
            guard let p = providers.first else { return false }
            if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                _ = p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in Task { @MainActor in studio.use(data) } }
            } else {
                _ = p.loadObject(ofClass: URL.self) { url, _ in let data = url.flatMap { try? Data(contentsOf: $0) }; Task { @MainActor in studio.use(data) } }
            }
            return true
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 12).strokeBorder(Spectral.cobalt, style: StrokeStyle(lineWidth: 2, dash: [6])).padding(6).allowsHitTesting(false) } }
        .onPasteCommand(of: [.png, .tiff, .jpeg]) { providers in
            guard let p = providers.first, let type = p.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { return }
            _ = p.loadDataRepresentation(forTypeIdentifier: type) { data, _ in Task { @MainActor in studio.use(data) } }
        }
    }

    private func chooseModel() {
        let studio = app.images
        if !usable.contains(where: { $0.name == studio.model }) { studio.model = (usable.first { app.isRunning($0) } ?? usable.first)?.name ?? "" }
    }
}

/// A picture being asked for: its words, the picture it starts from, and its settings.
private struct ImageForm: View {
    @Environment(AppModel.self) private var app
    let models: [ModelRecord]
    @Binding var choosing: Bool

    private var chosen: ModelRecord? { models.first { $0.name == app.images.model } }
    private var set: ImageModelSet? { chosen.flatMap(ImageModelSet.of) }

    /// Why Make Picture can't be used now; nil when it can.
    private var blocked: String? {
        guard let set else { return models.isEmpty ? "Get an image model below to start." : "Choose a model." }
        if app.images.source != nil, !set.edits { return "\(set.name) draws from words only. FLUX.2 klein 4B and Ideogram 4.6 can change pictures." }
        return nil
    }

    var body: some View {
        @Bindable var studio = app.images
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(studio.source == nil ? "Describe the picture" : "Say what to change").font(.headline)
                TextField(studio.source == nil ? "A fox reading a newspaper in a Paris café, morning light" : "Make it night, with rain on the window", text: $studio.prompt, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(4...10).padding(10)
                    .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous).strokeBorder(Spectral.hairline))
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("Start from a picture").font(.headline); Text("optional").font(.caption).foregroundStyle(Spectral.inkTertiary) }
                source
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Shape").font(.headline)
                ChoiceChips(options: ImageStudio.Shape.allCases.filter { $0 != .original || studio.source != nil }.map { ($0.rawValue, $0.title) },
                            selection: Binding(get: { studio.shape.rawValue }, set: { studio.shape = ImageStudio.Shape(rawValue: $0) ?? .square }))
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                row("Model") { Dropdown(models.map { ($0.name, title($0)) }, selection: $studio.model, placeholder: "None yet") }
                if studio.shape == .custom {
                    row("Size") {
                        HStack(spacing: 6) {
                            TextField("Width", value: $studio.customWidth, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).accessibilityLabel("Width")
                            Text("×").foregroundStyle(Spectral.inkSecondary)
                            TextField("Height", value: $studio.customHeight, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).accessibilityLabel("Height")
                        }
                        .help("256 to 2048, rounded to the nearest size the model can draw.")
                    }
                } else if studio.shape != .original {
                    row("Size") { Dropdown(studio.shape.sizes.map { ("\($0.0)x\($0.1)", "\($0.0) × \($0.1)") }, selection: $studio.size) }
                }
                row("How many") { Dropdown([1, 2, 3, 4].map { ($0, "\($0)") }, selection: $studio.count) }
                row("Steps") { Dropdown([(0, "\(set?.steps ?? 4) (default)")] + [2, 4, 6, 9, 12, 20].filter { $0 != set?.steps }.map { ($0, "\($0)") }, selection: $studio.steps) }
                    .help("More steps take longer. These models are made to draw in few, so more rarely looks better.")
                row("Seed") {
                    HStack(spacing: 6) {
                        TextField("New each time", text: $studio.seed).textFieldStyle(.roundedBorder)
                            .onChange(of: studio.seed) { studio.seed = String(studio.seed.filter(\.isNumber).prefix(9)) }
                        if !studio.seed.isEmpty { IconAction("New seed each time", systemImage: "xmark", tint: Spectral.inkSecondary, size: 22) { studio.seed = "" } }
                    }
                    .help("The same seed, words and settings draw the same picture again.")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Button { if let set { studio.draw(set: set, port: app.routerPort) } } label: {
                    Text(studio.count == 1 ? "Make Picture" : "Make \(studio.count) Pictures").font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent).tint(Spectral.cobalt)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(blocked != nil || studio.drawing || studio.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                note
            }
        }
        .spectralCard()
    }

    /// Under the button: what is in the way, or what drawing will do to the models running.
    @ViewBuilder private var note: some View {
        if let blocked { Text(blocked).font(.caption).foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true) }
        else if let m = chosen {
            if app.isRunning(m) { Text("Loaded and ready").font(.caption).foregroundStyle(Spectral.ok) }
            else if let e = app.startEffect(m) { Text(e.text).font(.caption).foregroundStyle(e.stops ? Spectral.amber : Spectral.ok).fixedSize(horizontal: false, vertical: true) }
            else { Text("Loads the model first, which takes a few seconds").font(.caption).foregroundStyle(Spectral.inkTertiary) }
        }
    }

    @ViewBuilder private var source: some View {
        if let data = app.images.source {
            HStack(spacing: 10) {
                Picture(data: data, height: 64)
                Spacer(minLength: 0)
                Button("Remove") { app.images.dropSource() }
            }
        } else {
            Button { choosing = true } label: {
                Text("Drop or paste one here, or **choose a file**").font(.callout).foregroundStyle(Spectral.inkSecondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous).strokeBorder(Spectral.inkTertiary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [5])))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func title(_ m: ModelRecord) -> String {
        let set = ImageModelSet.of(m)
        return (set?.name ?? ModelNames.title(m)) + (m.quant.isEmpty ? "" : " · \(m.quant)") + (set?.engine == "mflux" && set?.listed == false ? " · mflux" : "")
    }
    private func row<V: View>(_ title: String, @ViewBuilder _ control: () -> V) -> some View {
        GridRow { Text(title).foregroundStyle(Spectral.inkSecondary).fixedSize(); control().frame(maxWidth: .infinity, alignment: .leading) }
    }
}

/// The picture: while it is drawn, and when it is done.
private struct ImageStage: View {
    @Environment(AppModel.self) private var app
    /// The picture whose line for Terminal was copied last.
    @State private var copied: String?
    private var studio: ImageStudio { app.images }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            canvas
            if let p = studio.problem { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(Spectral.danger).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            if studio.drawing { progress } else if let p = studio.shown { details(p) }
        }
        .spectralCard()
    }

    private var canvas: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous).fill(Spectral.inset)
            if studio.drawing {
                if let image = studio.preview { fitted(image).blur(radius: 1.5) } else { ProgressView() }
            } else if let p = studio.shown, let image = NSImage(contentsOf: studio.store.url(p)) {
                fitted(image).accessibilityLabel(p.prompt)
                    .onDrag { NSItemProvider(contentsOf: studio.store.url(p)) ?? NSItemProvider() }
            } else {
                EmptyState(title: "Your picture appears here", systemImage: "photo", message: "Describe it on the left. It is drawn on this Mac, and nothing is sent anywhere.")
            }
        }
        .frame(height: 440)
    }
    private func fitted(_ image: NSImage) -> some View {
        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)).padding(8)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text((studio.asking > 1 && studio.current > 0 ? "Picture \(studio.current) of \(studio.asking): " : "") + doing).font(.headline)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { t in
                    Text("\(max(0, Int(t.date.timeIntervalSince(studio.began)))) s").monospacedDigit().foregroundStyle(Spectral.inkSecondary)
                }
                Button("Stop", systemImage: "stop.fill") { studio.stop() }
            }
            HalftoneBar(segments: [.init(fraction: done, color: Spectral.cobalt)], height: 12)
                .accessibilityLabel("Progress").accessibilityValue("\(Int(done * 100)) percent")
        }
    }
    private var doing: String {
        switch studio.stage {
        case "": "Loading the model"
        case "sampling": studio.stepsTotal.map { "Drawing, step \(min((studio.step ?? 0) + 1, $0)) of \($0)" } ?? "Drawing"
        case "vae_decode", "encoding", "upscaling": "Finishing the picture"
        case "queued", "waiting": "Waiting for another picture to finish"
        case "vae_encode": "Reading your picture"
        default: "Reading your words"
        }
    }
    /// How far along all the pictures are, 0 to 1.
    private var done: Double { (Double(max(0, studio.current - 1)) + thisPicture) / Double(studio.asking) }
    private var thisPicture: Double {
        switch studio.stage {
        case "sampling": 0.1 + 0.75 * Double(studio.step ?? 0) / Double(max(1, studio.stepsTotal ?? 1))
        case "vae_decode", "encoding", "upscaling": 0.92
        case "": 0.02
        default: 0.08
        }
    }

    private func details(_ p: MadePicture) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if studio.batch.count > 1 {
                HStack(spacing: 8) {
                    ForEach(studio.batch) { b in
                        Button { studio.shown = b } label: { Thumbnail(picture: b, side: 64, on: b == p) }.buttonStyle(.plain).accessibilityLabel("Picture with seed \(b.seed)")
                    }
                }
            }
            Text(p.prompt).lineLimit(3).textSelection(.enabled)
            Text([modelTitle(p), "\(p.width) × \(p.height)", "\(p.steps) steps", "seed \(p.seed)", Fmt.duration(p.seconds), p.created.formatted(date: .abbreviated, time: .shortened)].joined(separator: " · "))
                .font(.caption).foregroundStyle(Spectral.inkSecondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            FlowRow(spacing: 8) {
                Button("Save…", systemImage: "square.and.arrow.down") { PictureActions.save(p, studio) }
                Button("Copy", systemImage: "doc.on.doc") { PictureActions.copy(p, studio) }
                Button("Change This Picture", systemImage: "wand.and.stars") { studio.use(try? Data(contentsOf: studio.store.url(p))); studio.prompt = "" }
                Button("Reuse Seed and Settings", systemImage: "arrow.counterclockwise") { studio.reuse(p) }
                    .help("Fills in this picture's words, size, steps and seed. Change a few words and the rest stays much the same.")
                Button("Move to Trash", systemImage: "trash") { studio.trash(p) }
                Button(copied == p.id ? "Copied" : "Copy as curl", systemImage: copied == p.id ? "checkmark" : "terminal") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(curl(p), forType: .string); copied = p.id
                }
                .help("A line for Terminal that makes this picture through your address, the way another app would.")
            }
        }
    }
    private func curl(_ p: MadePicture) -> String {
        let body = RouterImages.body(model: p.model, prompt: p.prompt, count: 1, width: p.width, height: p.height, steps: p.steps, seed: p.seed, picture: nil)
        return RouterImages.curl(body, pictureFile: p.changed ? "your-picture.png" : nil, port: app.routerPort)
    }
}

@MainActor private func modelTitle(_ p: MadePicture) -> String { ImageModelSet.of(name: p.model)?.name ?? ModelNames.title(name: p.model) }

@MainActor private enum PictureActions {
    static func save(_ p: MadePicture, _ studio: ImageStudio) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]; panel.nameFieldStringValue = p.file
        guard panel.runModal() == .OK, let to = panel.url else { return }
        do { try Data(contentsOf: studio.store.url(p)).write(to: to, options: .atomic) } catch { studio.problem = error.localizedDescription }
    }
    static func copy(_ p: MadePicture, _ studio: ImageStudio) {
        guard let image = NSImage(contentsOf: studio.store.url(p)) else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([image])
    }
}

private struct Thumbnail: View {
    @Environment(AppModel.self) private var app
    let picture: MadePicture
    var side: CGFloat?
    var on = false
    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit).frame(width: side, height: side)
            .overlay { if let i = app.images.thumbnail(picture) { Image(nsImage: i).resizable().aspectRatio(contentMode: .fill) } else { Spectral.inset } }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? Spectral.cobalt : Spectral.hairline, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
    }
}

/// Every picture made here, newest first.
private struct YourPictures: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        let studio = app.images
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Your pictures").font(.headline)
                Spacer()
                if !studio.pictures.isEmpty {
                    Text("\(studio.pictures.count) \(studio.pictures.count == 1 ? "picture" : "pictures"), \(Fmt.disk(studio.bytes)), kept on this Mac").font(.callout).foregroundStyle(Spectral.inkSecondary)
                    Button("Show in Finder") { NSWorkspace.shared.open(studio.store.folder) }
                }
            }
            if studio.pictures.isEmpty {
                Text("The pictures you make are kept here until you delete them.").font(.callout).foregroundStyle(Spectral.inkSecondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 190), spacing: 12, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(studio.pictures) { p in
                        Button { studio.shown = p } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Thumbnail(picture: p, on: studio.shown == p)
                                Text(p.prompt).font(.callout).lineLimit(1)
                                Text("\(modelTitle(p)) · \(Fmt.duration(p.seconds))").font(.caption).foregroundStyle(Spectral.inkTertiary).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain).help(p.prompt)
                        .contextMenu {
                            Button("Copy") { PictureActions.copy(p, studio) }
                            Button("Show in Finder") { app.reveal(studio.store.url(p).path) }
                            Button("Move to Trash", role: .destructive) { studio.trash(p) }
                        }
                    }
                }
            }
        }
        .spectralCard()
    }
}

/// The image models Ghost State knows, whether they are here, and what getting them takes.
private struct ImageModelsCard: View {
    @Environment(AppModel.self) private var app
    /// The files each model still needs; nil until looked for.
    @State private var needed: [String: [ImageModelSet.File]] = [:]
    @State private var version: [String: Int] = [:]
    /// The engine waiting for a yes to its installation.
    @State private var installing: EngineState?

    /// The engines that draw and aren't here yet.
    private var missing: [EngineState] { app.engines.filter { ImageModelSet.engines.contains($0.id) && !$0.installed } }
    private static func about(_ id: String) -> String {
        id == "mflux" ? "Runs Ideogram 4.6 and Qwen-Image 2.1, on Apple's MLX. Installed with uv, about 250 MB."
            : "Runs FLUX.2 klein and Z-Image Turbo. From its GitHub release, about 50 MB, checked before it is used."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Image models").font(.headline).padding(.bottom, 10)
            ForEach(missing) { engine in
                line("\(engine.name) (engine)", Self.about(engine.id)) {
                    if app.runningJobs.contains(where: { $0.kind == "install" && $0.label.hasSuffix(engine.name) }) { ProgressView().controlSize(.small); Text("Installing…").foregroundStyle(Spectral.inkSecondary) }
                    else { Button("Install…") { installing = engine } }
                }
            }
            ForEach(ImageModelSet.all.filter(\.listed)) { set in
                line(set.name, "\(set.summary) \(set.license). Runs on \(app.engineName(set.engine)).", warn: set.restricted) { state(set) }
            }
        }
        .spectralCard()
        .alert("Install \(installing?.name ?? "")?", isPresented: Binding(get: { installing != nil }, set: { if !$0 { installing = nil } }), presenting: installing) { engine in
            Button("Install") { app.install(engine.id) }
            Button("Cancel", role: .cancel) {}
        } message: { engine in
            if let command = engine.install?.command { Text("Ghost State will run:\n\(command.joined(separator: " "))\n\nIt runs only when you make a picture with one of its models.") }
            else { Text("Ghost State will download the latest release (about 50 MB) from github.com/\(engine.install?.package ?? ""), check its checksum, and unpack it. It runs only when you make a picture.") }
        }
        .task(id: app.models.map(\.id).joined() + app.models.filter { $0.kind == .image }.map(\.name).joined() + "\(app.downloadQueue.count)") { await look() }
    }

    @ViewBuilder private func state(_ set: ImageModelSet) -> some View {
        let files = needed[set.id], jobs = downloads(set)
        if !jobs.isEmpty {
            let share = jobs.reduce(0) { $0 + ($1.progress ?? 0) } / Double(jobs.count)
            HalftoneBar(segments: [.init(fraction: share, color: Spectral.cobalt)], height: 10).frame(width: 110)
            Text("\(Int(share * 100))% of \(jobs.count == 1 ? "1 file" : "\(jobs.count) files")").monospacedDigit().foregroundStyle(Spectral.inkSecondary)
            Button("Cancel") { jobs.forEach(app.cancel) }
        } else if let files, files.isEmpty {
            Text("On this Mac").foregroundStyle(Spectral.ok)
        } else if let files {
            if set.models.count > 1, files.contains(where: { set.models.contains($0) }) {
                Dropdown(set.models.enumerated().map { ($0.offset, $0.offset == 0 ? "Smaller, \(Fmt.disk($0.element.bytes))" : "Finer detail, \(Fmt.disk($0.element.bytes))") }, selection: Binding(get: { version[set.id] ?? 0 }, set: { version[set.id] = $0 }), compact: true)
            }
            let get = files.map { f in set.models.contains(f) ? set.models[version[set.id] ?? 0] : f }
            Button("Download \(Fmt.disk(get.reduce(0) { $0 + $1.bytes }))") { get.forEach { $0.path.isEmpty ? app.download(repo: $0.repo, variant: $0.name) : app.downloadFiles(repo: $0.repo, files: [$0.path]) } }
                .help(get.map { "\($0.name), \(Fmt.disk($0.bytes))" }.joined(separator: "\n"))
        }
    }

    /// The downloads under way for this model's files.
    private func downloads(_ set: ImageModelSet) -> [JobRecord] {
        let files = needed[set.id] ?? []
        let all = files.contains { set.models.contains($0) } ? files + set.models : files
        return app.downloadQueue.filter { job in all.contains { job.label.hasSuffix(" " + ($0.path.isEmpty ? $0.name : $0.path)) } }
    }

    private func look() async {
        let folders = [GhostPaths.modelsDirectory] + app.config.modelDirectories.map { ($0 as NSString).expandingTildeInPath } + ComfyUIInstall.modelFolders()
        // Models anywhere Ghost State looks count, not only in its own folder: the Hugging Face cache holds some.
        let here = Set(app.models.compactMap { m in m.kind == .image ? ImageModelSet.of(m).flatMap { $0.missing(for: m).isEmpty ? $0.id : nil } : nil })
        needed = await Task.detached { Dictionary(uniqueKeysWithValues: ImageModelSet.all.map { ($0.id, here.contains($0.id) ? [] : $0.filesToGet($0.models[0], in: folders)) }) }.value
    }

    private func line<V: View>(_ name: String, _ about: String, warn: Bool = false, @ViewBuilder _ trailing: () -> V) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Spectral.hairline).frame(height: 1)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.callout.weight(.semibold))
                    Text(about).font(.caption).foregroundStyle(warn ? Spectral.amber : Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                trailing()
            }
            .font(.callout).padding(.vertical, 10)
        }
    }
}
