import GhostCore
import SwiftUI

/// Every model on disk: filter by kind, search, start, reveal or move to the Trash.
struct ModelsView: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var kind: ModelKind? = nil
    @State private var selection: ModelRecord.ID?
    @State private var sortOrder = [KeyPathComparator(\ModelRecord.sizeBytes, order: .reverse)]
    @State private var showInspector = false
    @State private var pendingTrash: ModelRecord?
    @State private var showDuplicates = false
    @State private var showUnused = false

    private var filtered: [ModelRecord] {
        app.models
            .filter { kind == nil || $0.kind == kind }
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || $0.architecture.localizedCaseInsensitiveContains(search) || $0.quant.localizedCaseInsensitiveContains(search) }
            .sorted(using: sortOrder)
    }

    var body: some View {
        VStack(spacing: 0) {
            kindFilter
                .padding(.horizontal, 16).padding(.vertical, 10)
            if !app.duplicates.isEmpty {
                let total = app.duplicates.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
                HStack(spacing: 10) {
                    Image(systemName: "square.on.square").foregroundStyle(Spectral.amber)
                    Text("\(app.duplicates.count) model\(app.duplicates.count == 1 ? " is" : "s are") stored more than once. Removing the extra copies frees \(Fmt.bytes(total)).")
                        .font(.callout)
                    Spacer()
                    Button("Review Copies") { showDuplicates = true }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Spectral.amber.opacity(0.10))
            }
            let unused = app.unusedModels
            if unused.count >= 2 {
                HStack(spacing: 10) {
                    Image(systemName: "moon.zzz").foregroundStyle(Spectral.lilac)
                    Text("\(unused.count) models haven't been used in 30 days · \(Fmt.bytes(unused.reduce(Int64(0)) { $0 + $1.sizeBytes }))")
                        .font(.callout)
                    Spacer()
                    Button("Review") { showUnused = true }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Spectral.lilac.opacity(0.08))
            }
            Divider()
            table
        }
        .navigationTitle("Models")
        .searchable(text: $search, placement: .toolbar, prompt: "Search models")
        .toolbar {
            ToolbarItemGroup {
                Button { Task { await app.refreshModels(force: true) } } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(app.loadingModels)
                .help("Look for new or removed models")
                Button { showInspector.toggle() } label: { Label("Details", systemImage: "sidebar.trailing") }
            }
        }
        .inspector(isPresented: $showInspector) {
            Group {
                if let id = selection, let m = app.models.first(where: { $0.id == id }) {
                    ModelInspector(model: m, onTrash: { pendingTrash = m })
                } else {
                    EmptyState(title: "No model selected", systemImage: "cube.transparent",
                               message: "Select a model to see its details and start it.")
                }
            }
            .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
        }
        .onChange(of: selection) { if selection != nil { showInspector = true } }
        .task { await app.refreshDuplicates() }
        .sheet(isPresented: $showDuplicates) { DuplicatesSheet() }
        .sheet(isPresented: $showUnused) { UnusedSheet() }
        .alert(item: $pendingTrash) { m in
            Alert(title: Text("Move “\(m.name)” to the Trash?"),
                  message: Text("\(Fmt.bytes(m.sizeBytes)) at \(Library.trashTarget(for: m))\n\nYou can put it back from the Trash until you empty it."),
                  primaryButton: .destructive(Text("Move to Trash")) { app.trash(m) },
                  secondaryButton: .cancel())
        }
    }

    private var kindFilter: some View {
        let counts = Dictionary(grouping: app.models, by: \.kind).mapValues(\.count)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("All", count: app.models.count, selected: kind == nil) { kind = nil }
                ForEach(ModelKind.allCases.filter { counts[$0] != nil }, id: \.self) { k in
                    chip(k.label, symbol: k.symbol, count: counts[k] ?? 0, selected: kind == k) { kind = k }
                }
                Spacer()
                if app.loadingModels { ProgressView().controlSize(.small) }
            }
        }
    }

    private func chip(_ title: String, symbol: String? = nil, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
                Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(selected ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.quaternary.opacity(0.5)), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var table: some View {
        Table(filtered, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { m in
                HStack(spacing: 8) {
                    Image(systemName: m.kind.symbol).foregroundStyle(m.kind.tint).frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(m.name).lineLimit(1).truncationMode(.middle)
                        if !m.architecture.isEmpty {
                            Text(m.architecture).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    if app.isRunning(m) { StatusPill(text: "Running", color: .green) }
                }
                .help(m.path)
            }
            .width(min: 200, ideal: 300)
            TableColumn("Kind", value: \.kind.rawValue) { m in KindBadge(kind: m.kind) }
                .width(min: 90, ideal: 110)
            TableColumn("Params", value: \.parameters) { m in Text(m.parameters).monospacedDigit() }
                .width(min: 60, ideal: 80)
            TableColumn("Quant", value: \.quant) { m in Text(m.quant).monospaced() }
                .width(min: 60, ideal: 80)
            TableColumn("Size", value: \.sizeBytes) { m in Text(Fmt.bytes(m.sizeBytes)).monospacedDigit() }
                .width(min: 60, ideal: 80)
            TableColumn("Runs on") { m in
                Text(m.engines.isEmpty ? "—" : m.engines.map(app.engineName).joined(separator: ", "))
                    .foregroundStyle(m.engines.isEmpty ? .tertiary : .primary)
                    .lineLimit(1)
            }
            .width(min: 80, ideal: 120)
        }
        .contextMenu(forSelectionType: ModelRecord.ID.self) { ids in
            if let id = ids.first, let m = app.models.first(where: { $0.id == id }) {
                ForEach(m.engines, id: \.self) { e in
                    Button("Start on \(app.engineName(e))") { app.requestStart(m, on: e) }.disabled(app.isBusy)
                }
                if !m.engines.isEmpty { Divider() }
                Button("Show in Finder") { app.reveal(m.path) }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m.path, forType: .string)
                }
                if m.source.hasPrefix("https://") {
                    Button("Open Model Page") { NSWorkspace.shared.open(URL(string: m.source)!) }
                }
                Divider()
                Button("Move to Trash…", role: .destructive) { pendingTrash = m }.disabled(app.isRunning(m))
            }
        } primaryAction: { ids in
            if let id = ids.first, let m = app.models.first(where: { $0.id == id }), let e = app.preferredEngine(m), !app.isBusy {
                app.requestStart(m, on: e)
            }
        }
        .overlay {
            if filtered.isEmpty && !app.loadingModels {
                EmptyState(title: search.isEmpty ? "No models" : "No matches", systemImage: "magnifyingglass",
                           message: search.isEmpty ? "Add a folder with models in Settings." : "Try a different search or kind.")
            }
        }
    }
}

extension ModelRecord {
    /// Copies of this model in other formats or quantizations.
    func siblings(in all: [ModelRecord]) -> [ModelRecord] { all.filter { $0.group == group && $0.id != id } }
}

struct ModelInspector: View {
    @Environment(AppModel.self) private var app
    let model: ModelRecord
    let onTrash: () -> Void
    @State private var engineID = ""
    @State private var context = 16384
    @State private var memoryLimit: Double = 0
    @State private var vision = true
    /// "" means the engine's default (none, or Splash's built-in DFlash2 draft).
    @State private var draftID = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    KindBadge(kind: model.kind)
                    Text(model.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                    Text([model.parameters, model.quant, Fmt.bytes(model.sizeBytes)].filter { !$0.isEmpty }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }

                if !model.engines.isEmpty { startSection }
                else if model.enginesAfterJoining.isEmpty {
                    Label(whyNotRunnable, systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !model.enginesAfterJoining.isEmpty { joinSection }
                if !model.companions.isEmpty { companionsSection }

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    row("Format", model.format.rawValue.uppercased())
                    if !model.architecture.isEmpty { row("Architecture", model.architecture) }
                    if let c = model.contextLength { row("Context", "\(Fmt.tokens(c)) tokens") }
                    row("Source", model.sourceKind == .huggingface ? "Hugging Face cache"
                        : model.sourceKind == .lmstudio ? "LM Studio" : "Local folder")
                    if model.kind == .text {
                        row("Last used", app.lastUsed(model).map { $0.formatted(.relative(presentation: .named)) } ?? "Not through the router yet")
                    }
                }
                .font(.callout)

                let sibs = model.siblings(in: app.models)
                if !sibs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Other copies").font(.headline)
                        ForEach(sibs) { s in
                            Text("\(s.name) · \(s.quant.isEmpty ? s.format.rawValue : s.quant) · \(Fmt.bytes(s.sizeBytes))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Keeping one copy frees \(Fmt.bytes(sibs.reduce(0) { $0 + $1.sizeBytes })) if you don’t need the others.")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Location").font(.headline)
                    Text(model.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    HStack {
                        Button("Show in Finder") { app.reveal(model.path) }
                        if model.source.hasPrefix("https://"), let url = URL(string: model.source) {
                            Link("Model page", destination: url)
                        }
                    }
                    .controlSize(.small)
                }

                if app.isRunning(model) {
                    Button("Move to Trash…", role: .destructive, action: onTrash).disabled(true).help("Stop the model first")
                } else {
                    HoldToConfirmButton(title: "Hold to Move to Trash") { app.trash(model) }
                    Text("Press and hold. You can put it back from the Trash until you empty it.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
            .padding(16)
        }
        .onAppear(perform: reset)
        .onChange(of: model.id) { reset() }
    }

    private var whyNotRunnable: String {
        switch model.kind {
        case .image: return "Image models run in ComfyUI. Install ComfyUI (Engines) to start this model."
        case .speech: return "Speech models are listed so you can see and manage their disk use."
        case .draft: return "A draft model speeds up a bigger model; it is not run on its own."
        case .component: return "This file is used alongside a model, not on its own."
        default: return "No installed engine can run this model."
        }
    }

    private var startSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Engine", selection: $engineID) {
                ForEach(model.engines, id: \.self) { Text(app.engineName($0)).tag($0) }
            }
            Picker("Context", selection: $context) {
                ForEach([4096, 8192, 16384, 32768, 65536, 131072].filter { $0 <= (model.contextLength ?? .max) }, id: \.self) {
                    Text("\(Fmt.tokens($0)) tokens").tag($0)
                }
            }
            if model.companions.visionProjector != nil {
                Toggle("Image input (vision)", isOn: $vision)
                    .help("Loads the vision projector so the model can read images. Uses a little more memory.")
            }
            let drafts = usableDrafts
            if !drafts.isEmpty || app.adapter(engineID)?.hasBuiltInDraft == true {
                Picker("Speed-up draft", selection: $draftID) {
                    Text(app.adapter(engineID)?.hasBuiltInDraft == true ? "Built in (\(app.engineName(engineID)) picks)" : "None").tag("")
                    ForEach(drafts) { d in Text("\(d.name) · \(Fmt.bytes(d.sizeBytes))").tag(d.id) }
                }
                .help("A small draft model of the same family predicts tokens that the big model then checks: same answers, often much faster.")
            }
            if engineID == "splash" {
                HStack {
                    Text("Memory limit")
                    Slider(value: $memoryLimit, in: 0...app.totalMemoryGB, step: 1)
                    Text(memoryLimit == 0 ? "Auto" : "\(Int(memoryLimit)) GB").monospacedDigit().frame(width: 50, alignment: .trailing)
                }
            }
            if !app.isRunning(model), let fit = app.fit(model, context: context, options: launchOptions) {
                FitAdvice(fit: fit)
            }
            if model.kind == .text { toolsRow }
            if app.isRunning(model) {
                Label("Running", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button {
                    app.requestStart(model, on: engineID, options: launchOptions)
                } label: {
                    Label("Start on \(app.engineName(engineID))", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(app.isBusy || engineID.isEmpty)
                if let other = app.runningEngine, other.run?.modelID != model.id {
                    Text("\(other.run?.modelName ?? other.name) will be stopped first to free memory.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .glassCard(cornerRadius: 14, padding: 12)
    }

    /// What the router uses when a tool asks for this model: saved engine and context, or the defaults.
    private var toolsRow: some View {
        let savedEngine = app.router.routerEngines?[model.id], savedContext = app.router.routerModelContext?[model.id]
        let saved = savedEngine != nil || savedContext != nil
        let effectiveEngine = app.preferredEngine(model) ?? ""
        let effectiveContext = savedContext ?? app.router.routerContextTokens ?? 32768
        let matches = effectiveEngine == engineID && effectiveContext == context
        return VStack(alignment: .leading, spacing: 6) {
            Text("When a tool asks for this model, Ghost State starts it on \(app.engineName(effectiveEngine)) with \(Fmt.tokens(effectiveContext)) tokens\(saved ? "" : " (the defaults)").")
                .font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(matches ? "Tools use these settings" : "Use These Settings for Tools") {
                    var s = GhostSettings(); s.routerEngines = [model.id: engineID]; s.routerModelContext = [model.id: context]; app.updateRouter(s)
                }
                .disabled(matches)
                if saved {
                    Button("Back to Defaults") {
                        var s = GhostSettings(); s.routerEngines = [model.id: ""]; s.routerModelContext = [model.id: 0]; app.updateRouter(s)
                    }
                }
            }
            .controlSize(.small)
        }
    }

    private var launchOptions: LaunchOptions {
        LaunchOptions(contextTokens: context, memoryLimitGB: memoryLimit > 0 ? memoryLimit : nil,
                      draftModelID: draftID.isEmpty ? nil : draftID,
                      vision: model.companions.visionProjector == nil ? nil : vision)
    }

    /// Drafts that fit this model and that the chosen engine can use.
    private var usableDrafts: [ModelRecord] {
        guard let a = app.adapter(engineID) else { return [] }
        return model.companions.draftIDs.compactMap(app.model(id:)).filter(a.acceptsDraft)
    }

    /// For models an engine could run once their parts are in one file (Splash and split models).
    private var joinSection: some View {
        let names = model.enginesAfterJoining.map(app.engineName).joined(separator: ", ")
        let extra = model.companions.engram.map { Int64(Files.size(atPath: $0)) } ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            Label("Run on \(names)", systemImage: "square.stack.3d.down.forward").font(.headline)
            if let copy = model.joinedCopyPath {
                Text("A one-file copy is ready: \((copy as NSString).lastPathComponent). Select it in the list to start it on \(names).")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Show copy in Finder") { app.reveal(copy) }.controlSize(.small)
            } else if let job = app.runningJob(kind: "join", about: model) {
                ProgressView(value: job.progress ?? 0) { Text("Making a one-file copy…") }
            } else {
                Text("\(names) needs this model as one file, but it comes as \(model.parts.isEmpty ? "a model plus a separate engram table" : "\(model.parts.count + 1) parts"). Ghost State can join them into a copy (\(Fmt.bytes(model.sizeBytes + extra)) of disk space); the original stays as it is.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Make a one-file copy") { app.join(model) }
                    .disabled(app.runningJobs.contains { $0.kind == "join" })
            }
        }
        .glassCard(cornerRadius: 14, padding: 12)
    }

    private var companionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Used with this model").font(.headline)
            if let e = model.companions.engram {
                Label((e as NSString).lastPathComponent, systemImage: "puzzlepiece").help("Engram table, added automatically")
            }
            if let v = model.companions.visionProjector {
                Label((v as NSString).lastPathComponent, systemImage: "eye").help("Vision projector")
            }
            ForEach(model.companions.draftIDs.compactMap(app.model(id:))) { d in
                Label(d.name, systemImage: "hare").help("Draft model that can speed this model up")
            }
        }
        .font(.caption)
        .lineLimit(1).truncationMode(.middle)
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled)
        }
    }

    private func reset() {
        // Start from what tools get for this model, when that was saved.
        let savedEngine = app.router.routerEngines?[model.id].flatMap { model.engines.contains($0) ? $0 : nil }
        engineID = savedEngine ?? app.preferredEngine(model) ?? ""
        let fallback = model.contextLength.map { min($0, 16384) } ?? 16384
        context = app.router.routerModelContext?[model.id] ?? [4096, 8192, 16384, 32768, 65536, 131072].last { $0 <= fallback } ?? 4096
        memoryLimit = 0
        vision = true
        draftID = ""
    }
}

/// Identical copies of a model in different places: keep one, move the rest to the Trash.
struct DuplicatesSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Copies of the same model").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("These files are byte-for-byte the same model, kept by different apps or folders. The first in each group is the one to keep (the one in use, else Ghost State's own copy, else the oldest). Apps that used a removed copy will need to be pointed at the kept one.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if app.duplicates.isEmpty {
                EmptyState(title: "No copies left", systemImage: "checkmark.circle", message: "Every model is stored once.")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(app.duplicates) { g in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(app.model(id: g.modelIDs[0])?.name ?? "Model") · \(Fmt.bytes(g.sizeBytes)) each · frees \(Fmt.bytes(g.reclaimableBytes))")
                                .font(.headline)
                            ForEach(Array(g.modelIDs.enumerated()), id: \.element) { i, id in
                                HStack(spacing: 10) {
                                    Image(systemName: i == 0 ? "star.fill" : "doc").foregroundStyle(i == 0 ? Spectral.mint : .secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.model(id: id).map { sourceName($0) } ?? "").font(.callout)
                                        Text(g.paths[i].replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                            .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    Button("Show") { app.reveal(g.paths[i]) }.buttonStyle(.borderless)
                                    if i == 0 {
                                        Text("Keep").font(.caption).foregroundStyle(Spectral.mint)
                                    } else if let m = app.model(id: id), !app.isRunning(m) {
                                        HoldToConfirmButton(title: "Hold to Trash") { app.trash(m) }
                                    }
                                }
                            }
                        }
                        .spectralCard(padding: 14, radius: Spectral.Radius.inner)
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 720, height: 560)
    }

    private func sourceName(_ m: ModelRecord) -> String {
        if m.path.hasPrefix(GhostPaths.modelsDirectory) { return "Ghost State" }
        switch m.sourceKind {
        case .huggingface: return "Hugging Face cache"
        case .lmstudio: return "LM Studio"
        default: return m.source.isEmpty ? "Folder" : m.source
        }
    }
}

/// Models nobody has used in 30 days, biggest first, each with hold to Trash.
struct UnusedSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let unused = app.unusedModels
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Models you haven't used").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Not started in Ghost State or asked for by a tool in the last 30 days (as far back as Ghost State remembers), and on disk for longer than that. Other apps may still use them, so check before removing.")
                .font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            if unused.isEmpty {
                EmptyState(title: "Nothing left to review", systemImage: "checkmark.circle", message: "Every model has been used recently.")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(unused.enumerated()), id: \.element.id) { i, m in
                        if i > 0 { Rectangle().fill(Spectral.hairline).frame(height: 1) }
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.name).lineLimit(1).truncationMode(.middle)
                                Text([Fmt.bytes(m.sizeBytes), m.sourceKind == .lmstudio ? "LM Studio" : m.sourceKind == .huggingface ? "Hugging Face cache" : "Folder"]
                                    .joined(separator: " · ")).font(.caption).foregroundStyle(Spectral.inkSecondary)
                            }
                            Spacer()
                            Button("Show") { app.reveal(m.path) }.buttonStyle(.borderless)
                            HoldToConfirmButton(title: "Hold to Trash") { app.trash(m) }
                        }
                        .padding(.vertical, 10)
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 680, height: 520)
    }
}
