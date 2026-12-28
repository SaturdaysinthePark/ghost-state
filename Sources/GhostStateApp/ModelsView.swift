import GhostCore
import SwiftUI

/// Every model on disk: filter by kind, search, start, reveal or move to the Trash.
struct ModelsView: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var kind: ModelKind? = nil
    /// Files Ghost State cannot identify (no GGUF, no config.json model type) are hidden unless asked for,
    /// or unless the Kind filter picks them: none of them can be started (UIB-05).
    @AppStorage("modelsShowUnrecognised") private var showUnrecognised = false
    private var unrecognisedCount: Int { app.models.filter { $0.kind == .unknown }.count }
    /// Projectors, drafts and engram tables are listed under the model that uses them, not as
    /// models of their own, unless asked for or picked by the Kind filter (UX M1).
    @AppStorage("modelsShowParts") private var showParts = false
    private var partCount: Int { app.models.filter(\.isPart).count }
    @State private var engineFilter: String? = nil
    @State private var sizeFilter: SizeBand? = nil
    @State private var paramFilter: ParamBand? = nil
    @State private var quantFilter: String? = nil
    @State private var favoritesOnly = false
    @State private var selection: ModelRecord.ID?
    @State private var sortOrder = [KeyPathComparator(\ModelRow.lastUsed, order: .reverse), KeyPathComparator(\ModelRow.model.sizeBytes, order: .reverse)]
    @State private var uses: [String: ModelUse] = [:]
    @State private var showInspector = false
    @State private var pendingTrash: ModelRecord?
    @State private var showDuplicates = false
    @State private var showUnused = false

    /// What Speed and Last used are worked out from: they are worked out again only when this changes.
    private struct UseKey: Hashable { var models: Int, requests: Int, newest: Date?, jobs: Int, benchmarks: Int }
    private var useKey: UseKey {
        UseKey(models: app.models.count, requests: app.requests.count, newest: app.requests.first?.time, jobs: app.activity.count, benchmarks: app.benchmarks.count)
    }

    private var filtered: [ModelRow] {
        let shown: [ModelRecord] = app.models.filter { shownByKind($0) && passesFilters($0) }
        let rows: [ModelRow] = shown.map { ModelRow(model: $0, use: uses[$0.id], running: app.isRunning($0)) }
        return rows.sorted(using: sortOrder)
    }

    private func passesFilters(_ m: ModelRecord) -> Bool {
        if let e = engineFilter, !m.engines.contains(e) { return false }
        if let s = sizeFilter, !s.contains(m.sizeBytes) { return false }
        if let p = paramFilter, !p.contains(billions: Self.billions(m.parameters)) { return false }
        if let q = quantFilter, m.quant != q { return false }
        if favoritesOnly, !app.isFavorite(m) { return false }
        guard !search.isEmpty else { return true }
        return [m.name, m.architecture, m.quant].contains { $0.localizedCaseInsensitiveContains(search) }
    }

    private func shownByKind(_ m: ModelRecord) -> Bool {
        if let kind { return m.kind == kind }
        if m.kind == .unknown && !showUnrecognised { return false }
        if m.isPart && !showParts { return false }
        return true
    }

    var body: some View {
        // The details panel is a plain column, not SwiftUI's .inspector: under the window's clear
        // toolbar the inspector took clicks about a toolbar's height above where it drew its
        // controls, so its dropdowns only answered clicks above them.
        HStack(spacing: 0) {
            list
            if showInspector {
                Rectangle().fill(Spectral.hairline).frame(width: 1)
                    .ignoresSafeArea(.container, edges: .top)   // runs to the window's top edge, not stopping under the clear toolbar
                Group {
                    if let id = selection, let m = app.models.first(where: { $0.id == id }) {
                        ModelInspector(model: m, onTrash: { pendingTrash = m })
                    } else {
                        EmptyState(title: "No model selected", systemImage: "cube.transparent",
                                   message: "Select a model to see its details and start it.")
                    }
                }
                .frame(width: 330)
                .frame(maxHeight: .infinity)
                .transition(.move(edge: .trailing))
            }
        }
        .animation(Spectral.quick, value: showInspector)
        .navigationTitle("Models")
        .toolbar {
            ToolbarItemGroup {
                Button { Task { await app.refreshModels(force: true) } } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(app.loadingModels)
                .help("Look for new or removed models")
                Button { showInspector.toggle() } label: { Label("Details", systemImage: "sidebar.trailing") }
                    .help(showInspector ? "Hide the model's details" : "Show the selected model's details")
            }
        }
        .onChange(of: selection) { if selection != nil { showInspector = true } }
        .task { await app.refreshDuplicates() }
        .task { await app.refreshActivity() }
        .task(id: useKey) { uses = app.modelUses(app.models) }
        .sheet(isPresented: $showDuplicates) { DuplicatesSheet() }
        .sheet(isPresented: $showUnused) { UnusedSheet() }
        .alert(item: $pendingTrash) { m in
            Alert(title: Text("Move “\(m.name)” to the Trash?"),
                  message: Text("\(Fmt.disk(m.sizeBytes)) at \(Library.trashTarget(for: m))\n\nYou can put it back from the Trash until you empty it."),
                  primaryButton: .destructive(Text("Move to Trash")) { app.trash(m) },
                  secondaryButton: .cancel())
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            filterBar
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spectral.pageInset).padding(.vertical, 10)
            if !app.duplicates.isEmpty {
                let total = app.duplicates.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
                HStack(spacing: 10) {
                    Image(systemName: "square.on.square").foregroundStyle(Spectral.amber)
                    Text("\(app.duplicates.count) model\(app.duplicates.count == 1 ? " is" : "s are") stored more than once. Removing the extra copies frees \(Fmt.disk(total)).")
                        .font(.callout)
                    Spacer()
                    Button("Review Copies") { showDuplicates = true }
                }
                .padding(.horizontal, Spectral.pageInset).padding(.vertical, 8)
                .background(Spectral.amber.opacity(0.10))
            }
            let unused = app.unusedModels
            if unused.count >= 2 {
                HStack(spacing: 10) {
                    Image(systemName: "moon.zzz").foregroundStyle(Spectral.lilac)
                    Text("\(unused.count) models haven't been used in 30 days · \(Fmt.disk(unused.reduce(Int64(0)) { $0 + $1.sizeBytes }))")
                        .font(.callout)
                    Spacer()
                    Button("Review") { showUnused = true }
                }
                .padding(.horizontal, Spectral.pageInset).padding(.vertical, 8)
                .background(Spectral.lilac.opacity(0.08))
            }
            Divider()
            table
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Each drive the models are on: models, everything else, free, of total.
            if let volumes = app.library?.volumes, !volumes.isEmpty {
                HStack(alignment: .top, spacing: 24) {
                    ForEach(volumes, id: \.path) { v in DriveCapacity(volume: v, compact: true).frame(maxWidth: 420) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Spectral.pageInset).padding(.vertical, 10)
                .background(.bar)
                .overlay(alignment: .top) { Rectangle().fill(Spectral.hairline).frame(height: 1) }
            }
        }
    }

    private var anyFilter: Bool {
        kind != nil || engineFilter != nil || sizeFilter != nil || paramFilter != nil || quantFilter != nil || favoritesOnly || !search.isEmpty
    }

    /// One wrapping row: search, then a dropdown for each way to narrow the list.
    private var filterBar: some View {
        let counts = Dictionary(grouping: app.models, by: \.kind).mapValues(\.count)
        let engineIDs = Array(Set(app.models.flatMap(\.engines))).sorted { app.engineName($0) < app.engineName($1) }
        let quants = Array(Set(app.models.map(\.quant).filter { !$0.isEmpty })).sorted()
        return FlowRow(spacing: 8) {
            SearchField(text: $search, prompt: "Search models").frame(width: 220)
            filterMenu("Type", value: kind.map(\.label)) {
                Button("All types (\(app.models.count))") { kind = nil }
                Divider()
                ForEach(ModelKind.allCases.filter { counts[$0] != nil }, id: \.self) { k in
                    Button { kind = k } label: { Label("\(k.label) (\(counts[k] ?? 0))", systemImage: k.symbol) }
                }
            }
            filterMenu("Runs on", value: engineFilter.map(app.engineName)) {
                Button("Any engine") { engineFilter = nil }
                Divider()
                ForEach(engineIDs, id: \.self) { e in Button(app.engineName(e)) { engineFilter = e } }
            }
            filterMenu("Size", value: sizeFilter?.label) {
                Button("Any size") { sizeFilter = nil }
                Divider()
                ForEach(SizeBand.allCases) { b in Button(b.label) { sizeFilter = b } }
            }
            filterMenu("Params", value: paramFilter?.label) {
                Button("Any size") { paramFilter = nil }
                Divider()
                ForEach(ParamBand.allCases) { b in Button(b.label) { paramFilter = b } }
            }
            filterMenu("Quant", value: quantFilter) {
                Button("Any quantization") { quantFilter = nil }
                Divider()
                ForEach(quants, id: \.self) { q in Button(q) { quantFilter = q } }
            }
            Button { favoritesOnly.toggle() } label: {
                Label("Favorites", systemImage: favoritesOnly ? "star.fill" : "star")
                    .font(.callout).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(favoritesOnly ? Spectral.cobalt.opacity(0.18) : Spectral.inset))
                    .overlay(Capsule().strokeBorder(favoritesOnly ? Spectral.cobalt.opacity(0.6) : Spectral.hairline))
                    .foregroundStyle(favoritesOnly ? Spectral.ink : Spectral.inkSecondary)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            if anyFilter {
                Button("Clear") {
                    kind = nil; engineFilter = nil; sizeFilter = nil; paramFilter = nil
                    quantFilter = nil; favoritesOnly = false; search = ""
                }
                .buttonStyle(.link).font(.callout)
            }
            if (partCount > 0 || unrecognisedCount > 0), kind == nil {
                // Files that are not models of their own, in one menu styled like the other filters.
                let shown = [showParts ? "Parts" : nil, showUnrecognised ? "Unrecognised" : nil].compactMap { $0 }
                filterMenu("Also show", value: shown.isEmpty ? nil : shown.joined(separator: ", ")) {
                    if partCount > 0 {
                        Toggle("Parts (\(partCount))", isOn: $showParts)
                            .help("Vision projectors, draft models and engram tables. Ghost State loads them with the model that uses them, so they are not listed as models of their own.")
                    }
                    if unrecognisedCount > 0 {
                        Toggle("Unrecognised files (\(unrecognisedCount))", isOn: $showUnrecognised)
                            .help("Files Ghost State could not identify as a model it can run: no GGUF header, and no config.json naming a model type.")
                    }
                }
            }
            if app.loadingModels { ProgressView().controlSize(.small) }
            else if anyFilter { Text("\(filtered.count) of \(app.models.count)").font(.callout).foregroundStyle(.secondary).monospacedDigit() }
        }
    }

    private func filterMenu<Items: View>(_ title: String, value: String?, @ViewBuilder items: () -> Items) -> some View {
        let on = value != nil
        return Menu {
            items()
        } label: {
            HStack(spacing: 4) {
                Text(on ? "\(title): \(value!)" : title)
                Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(on ? Spectral.cobalt.opacity(0.18) : Spectral.inset))
            .overlay(Capsule().strokeBorder(on ? Spectral.cobalt.opacity(0.6) : Spectral.hairline))
            .foregroundStyle(on ? Spectral.ink : Spectral.inkSecondary)
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityElement(children: .ignore).accessibilityLabel(on ? "\(title): \(value!)" : title).accessibilityAddTraits(.isButton)
    }

    /// "35B-A3B" → 35, "270M" → 0.27: the first number in the label, in billions. Nil when it has none.
    static func billions(_ label: String) -> Double? {
        var digits = ""
        var rest = Substring(label)
        while let c = rest.first, c.isNumber || c == "." { digits.append(c); rest = rest.dropFirst() }
        guard let n = Double(digits) else { return nil }
        switch rest.first?.uppercased() {
        case "T": return n * 1000
        case "B": return n
        case "M": return n / 1000
        case "K": return n / 1_000_000
        default: return nil
        }
    }

    @TableColumnBuilder<ModelRow, KeyPathComparator<ModelRow>> private var nameColumns: some TableColumnContent<ModelRow, KeyPathComparator<ModelRow>> {
        TableColumn("Name", value: \.model.name) { r in
            let m = r.model
            VStack(alignment: .leading, spacing: 1) {
                Text(ModelNames.title(m)).lineLimit(1).truncationMode(.middle)
                // Always a second line, so every row is the same height: who made it, and what it is.
                Text(Array(NSOrderedSet(array: [m.publisherLabel(), ModelNames.chip(m), m.usesSummary.isEmpty ? "" : "with \(m.usesSummary)"]
                        .filter { !$0.isEmpty })).compactMap { $0 as? String }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .help(m.path)
        }
        // The name takes whatever the other columns leave: they stop growing at their max (UI-05).
        .width(min: 180, ideal: 224)
        TableColumn(Text(Image(systemName: "star"))) { r in FavoriteStar(model: r.model).environment(app) }
            .width(28)
    }

    @TableColumnBuilder<ModelRow, KeyPathComparator<ModelRow>> private var plainColumns: some TableColumnContent<ModelRow, KeyPathComparator<ModelRow>> {
        TableColumn("Size", value: \.model.sizeBytes) { r in
            Text(r.model.sizeLabel).monospacedDigit().foregroundStyle(r.model.sizeBytes == 0 ? .secondary : .primary)
        }
        .width(min: 58, ideal: 66, max: 90)
        TableColumn("Runs on") { r in
            let m = r.model
            let missing = m.enginesNotInstalled.isEmpty ? "" : "Needs " + m.enginesNotInstalled.map(app.engineName).joined(separator: " or ")
            let text = !m.engines.isEmpty ? m.engines.map(app.engineName).joined(separator: ", ") : missing.isEmpty ? m.notRunReason : missing
            Text(text)
                .foregroundStyle(m.engines.isEmpty ? .tertiary : .primary)
                .lineLimit(1)
                .help(m.enginesNotInstalled.isEmpty ? text
                      : text + (m.engines.isEmpty ? "" : "; also ") + m.enginesNotInstalled.map(app.engineName).joined(separator: ", ") + " (not installed)")
        }
        .width(min: 90, ideal: 124, max: 320)
        TableColumn("Kind", value: \.model.kind.rawValue) { r in KindBadge(kind: r.model.kind) }
            .width(min: 84, ideal: 92, max: 120)
        TableColumn("Params", value: \.model.parameters) { r in Text(r.model.parameters).monospacedDigit() }
            .width(min: 52, ideal: 60, max: 90)
    }

    private var table: some View {
        let fastest = uses.values.compactMap { $0.speed?.tokensPerSecond }.max() ?? 1
        return Table(filtered, selection: $selection, sortOrder: $sortOrder) {
            nameColumns
            // A table cell is built apart from the rest of the window: hand it the model explicitly.
            TableColumn("Speed", value: \.speed) { r in SpeedCell(row: r, fastest: fastest).environment(app) }
                .width(min: 100, ideal: 132, max: 210)
            TableColumn("Last used", value: \.lastUsed) { r in LastUsedCell(row: r) }
                .width(min: 84, ideal: 96, max: 130)
            plainColumns
        }
        // No striped empty rows under the last model.
        .alternatingRowBackgrounds(.disabled)
        // Delete: ask to move the selected model to the Trash (as its menu's Move to Trash does).
        .onDeleteCommand {
            if let id = selection, let m = app.models.first(where: { $0.id == id }), !app.isRunning(m), !m.hasNoFile { pendingTrash = m }
        }
        .contextMenu(forSelectionType: ModelRecord.ID.self) { ids in
            if let id = ids.first, let m = app.models.first(where: { $0.id == id }) {
                ForEach(m.engines, id: \.self) { e in
                    Button("Start on \(app.engineName(e))") { app.requestStart(m, on: e) }.disabled(app.isEngineBusy)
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
            if let id = ids.first, let m = app.models.first(where: { $0.id == id }), let e = app.preferredEngine(m), !app.isEngineBusy {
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

/// One line of the Models table: the model, how fast it has been and when it was last used.
struct ModelRow: Identifiable {
    let model: ModelRecord
    let use: ModelUse?
    let running: Bool
    var id: String { model.id }
    /// For sorting: running first, never used last.
    var lastUsed: Date { running ? .distantFuture : use?.last ?? .distantPast }
    var speed: Double { use?.speed?.tokensPerSecond ?? (model.kind == .text ? -1 : -2) }
}

/// The fastest speed measured for a model, and the engine it was measured on.
private struct SpeedCell: View {
    @Environment(AppModel.self) private var app
    let row: ModelRow
    let fastest: Double
    var body: some View {
        if let s = row.use?.speed, let e = row.use?.engineID {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    (Text(String(format: "%.0f", s.tokensPerSecond)).fontWeight(.semibold) + Text(" tok/s").foregroundStyle(.secondary)).monospacedDigit().fixedSize()
                    HalftoneBar(segments: [.init(fraction: s.tokensPerSecond / fastest, color: Spectral.mint)], height: 8)
                        .frame(minWidth: 0, maxWidth: 90).accessibilityHidden(true)
                }
                Text("on \(app.engineName(e))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .help(s.benchmarked ? "Its last benchmark on \(app.engineName(e)), the fastest engine it has been measured on"
                  : "The middle of the answers it gave on \(app.engineName(e)), the fastest engine it has been measured on")
        } else if row.model.kind == .text, !row.model.engines.isEmpty {
            Text("Not measured").rowInk(Spectral.inkTertiary).help("Start it and press Benchmark in Engines, or use it a few times")
        } else {
            Text("—").foregroundStyle(.tertiary).accessibilityLabel("No speed")
                .help(row.model.engines.isEmpty ? "No engine here runs it" : "Speed in tokens is for models that write text")
        }
    }
}

private struct LastUsedCell: View {
    let row: ModelRow
    var body: some View {
        if row.running {
            Text("Running").fontWeight(.semibold).rowInk(Spectral.ok)
        } else if let d = row.use?.last {
            Text(Self.when(d)).lineLimit(1).monospacedDigit().help(d.formatted(date: .complete, time: .shortened))
        } else {
            Text("Not in 30 days").lineLimit(1).rowInk(Spectral.inkTertiary)
                .help("Not started and not asked anything through Ghost State in the last 30 days, which is as far back as it remembers")
        }
    }

    /// "4 min ago", "Yesterday", "Monday" within the week, else "Dec 12".
    static func when(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current, days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 0
        if now.timeIntervalSince(d) < 60 { return "Just now" }
        if days == 0 { return d.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)) }
        if days == 1 { return "Yesterday" }
        return days < 7 ? d.formatted(.dateTime.weekday(.wide)) : d.formatted(.dateTime.month(.abbreviated).day())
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
    @State private var restartTo: Int?
    @State private var memoryLimit: Double = 0
    @State private var vision = true
    /// "" means the engine's default (none, or Splash's built-in DFlash2 draft).
    @State private var draftID = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if model.path.hasPrefix("apple://") { appleSection }
                else if model.isServed { serverSection }
                else if !model.engines.isEmpty { startSection }
                else if !model.enginesNotInstalled.isEmpty { missingEngineSection }
                else if model.enginesAfterJoining.isEmpty {
                    Label(whyNotRunnable, systemImage: "info.circle").font(.callout).foregroundStyle(Spectral.inkSecondary)
                }
                if !model.enginesAfterJoining.isEmpty { joinSection }
                details
                copies
                if !model.hasNoFile { file }   // Apple's model is part of macOS, and a server's is wherever it keeps it
            }
            .padding(16)
        }
        .solidHeader()
        .onAppear(perform: reset)
        .onChange(of: model.id) { reset() }
    }

    // MARK: sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            KindBadge(kind: model.kind)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.shortName).font(.title3.weight(.semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if model.kind == .text { FavoriteStar(model: model) }
            }
            if !model.isServed, let owner = model.owner { Text("by \(owner)").font(.callout).foregroundStyle(Spectral.inkSecondary) }
            FlowRow(spacing: 6) {
                ForEach([model.parameters, model.quant, model.isServed ? "" : model.sizeLabel].filter { !$0.isEmpty }, id: \.self) { t in
                    Text(t).font(.caption.weight(.medium).monospaced()).foregroundStyle(Spectral.inkSecondary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Spectral.inset))
                        .overlay(Capsule().strokeBorder(Spectral.hairline))
                }
            }
        }
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t).font(.caption.weight(.semibold)).foregroundStyle(Spectral.inkTertiary).textCase(.uppercase)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Details")
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 7) {
                row("Format", model.formatLabel)
                if !model.architecture.isEmpty { row("Architecture", model.architecture) }
                if let c = model.contextLength { row("Longest context", "\(Fmt.tokens(c)) tokens") }
                row("Found in", model.isServed ? model.source : model.sourceKind == .huggingface ? "Hugging Face cache" : model.sourceKind == .lmstudio ? "LM Studio" : "A folder")
                if model.kind == .text {
                    row("Last used", app.modelUses([model])[model.id]?.last.map { $0.formatted(.relative(presentation: .named)) } ?? "Not in the last 30 days")
                }
                if !model.companions.isEmpty {
                    GridRow(alignment: .firstTextBaseline) {
                        Text("Used with").foregroundStyle(Spectral.inkSecondary)
                        VStack(alignment: .leading, spacing: 3) {
                            if let e = model.companions.engram { companion((e as NSString).lastPathComponent, "puzzlepiece", "Engram table, added automatically") }
                            if let v = model.companions.visionProjector { companion((v as NSString).lastPathComponent, "eye", "Vision projector") }
                            ForEach(model.companions.draftIDs.compactMap(app.model(id:))) { d in companion(d.name, "hare", "Draft model that can speed this one up") }
                        }
                    }
                }
            }
            .font(.callout)
        }
    }

    private func companion(_ name: String, _ symbol: String, _ help: String) -> some View {
        Label(name, systemImage: symbol).lineLimit(1).truncationMode(.middle).help(help)
    }

    @ViewBuilder private var copies: some View {
        let sibs = model.siblings(in: app.models)
        if !sibs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Other copies")
                ForEach(sibs) { s in
                    HStack {
                        Text(s.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Fmt.disk(s.sizeBytes)).monospacedDigit().foregroundStyle(Spectral.inkSecondary)
                    }
                    .font(.callout)
                }
                Text("Keeping just one frees \(Fmt.disk(sibs.reduce(0) { $0 + $1.sizeBytes })).")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary)
            }
        }
    }

    private var file: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("File")
            // The whole path, wrapped: cut in the middle it hid the part that tells copies apart (UI-07).
            Text(Fmt.path(model.path))
                .font(.caption.monospaced()).foregroundStyle(Spectral.inkSecondary)
                .lineLimit(4).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled).help(model.path)
            HStack(spacing: 8) {
                Button { app.reveal(model.path) } label: { Label("Show in Finder", systemImage: "folder") }
                CopyButton(text: model.path)
                if model.source.hasPrefix("https://"), let url = URL(string: model.source) {
                    Link(destination: url) { Label("Model page", systemImage: "arrow.up.right.square") }
                }
            }
            .controlSize(.small)
            if app.isRunning(model) {
                Text("Stop the model to move it to the Trash.").font(.caption).foregroundStyle(Spectral.inkTertiary)
            } else {
                HoldToConfirmButton(title: "Hold to Move to Trash") { app.trash(model) }.frame(maxWidth: .infinity)
                Text("You can put it back from the Trash until you empty it.").font(.caption).foregroundStyle(Spectral.inkTertiary)
            }
        }
    }

    /// Nothing installed runs it, but an engine Ghost State knows would: name it and offer to install it.
    @ViewBuilder private var missingEngineSection: some View {
        let names = model.enginesNotInstalled.map(app.engineName)
        VStack(alignment: .leading, spacing: 10) {
            Label("Runs on \(names.joined(separator: " or ")), which \(names.count == 1 ? "isn't" : "aren't") installed.", systemImage: "info.circle")
                .font(.callout).foregroundStyle(Spectral.inkSecondary)
            if let engine = app.engines.first(where: { $0.id == model.enginesNotInstalled.first }) {
                InstallPanel(engine: engine)
            }
        }
    }

    private var whyNotRunnable: String {
        switch model.kind {
        case .image:
            let folder = Files.isDirectory(atPath: model.path)
            if case .incompatible(let why) = folder ? MFluxAdapter().compatibility(with: model) : SDCppAdapter().compatibility(with: model) { return why + " ComfyUI (Engines) runs most others." }
            return "Install \(folder ? "mflux" : "stable-diffusion.cpp") or ComfyUI on the Engines screen to run this model."
        case .speech, .voice: return "MLX Audio runs speech and voice models as MLX folders, and whisper.cpp runs Whisper as ggml-….bin files. Discover has both."
        case .draft: return "A draft model speeds up a bigger model; it is not run on its own."
        case .component: return "This file is used alongside a model, not on its own."
        case .threeD: return "Install its app on the Engines screen to run it."
        case .unknown: return Compatibility.unrecognised
        default: return model.customQuantReason ?? "No installed engine can run this model."
        }
    }

    /// A model on a server the person runs: nothing to load, choose or stop here.
    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("\(model.source) answers with this model. You start and stop that server, so its memory isn't counted here.", systemImage: "network")
                .font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            if app.isRunning(model) {
                Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(Spectral.ok).font(.callout.weight(.medium))
            } else if let id = model.engines.first {
                Label("Not answering", systemImage: "exclamationmark.circle").foregroundStyle(Spectral.amber).font(.callout.weight(.medium))
                Button { app.start(model, on: id) } label: { Text("Connect").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(app.isEngineBusy)
            }
        }
        .spectralCard(padding: 14, radius: Spectral.Radius.inner)
    }

    /// Apple's model has no context, draft or memory to choose: macOS runs it in its own process.
    private var appleSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Built into macOS: no download, and macOS runs it in its own process, so it isn't counted in Ghost State's memory figures.",
                  systemImage: "apple.logo")
                .font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            if let c = model.contextLength {
                Text("Holds \(Fmt.tokens(c)) tokens · doesn't call tools").help("That is the prompt and the answer together. It answers in text only.")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
            }
            if app.isRunning(model) {
                Label("Running", systemImage: "checkmark.circle.fill").foregroundStyle(Spectral.ok).font(.callout.weight(.medium))
            } else {
                Button { app.start(model, on: "apple") } label: {
                    Label("Start", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(app.isEngineBusy)
                if let note = app.engineBusyNote {
                    Text(note).font(.caption).foregroundStyle(Spectral.inkTertiary)
                }
            }
        }
        .spectralCard(padding: 14, radius: Spectral.Radius.inner)
    }

    private var startSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                settingRow("Engine") { Dropdown(model.engines.map { ($0, app.engineName($0)) }, selection: $engineID) }
                if !model.enginesNotInstalled.isEmpty {
                    settingRow("") {
                        HStack(spacing: 6) {
                            Text("Also runs on \(model.enginesNotInstalled.map(app.engineName).joined(separator: ", ")), not installed.")
                                .font(.caption).foregroundStyle(Spectral.inkTertiary)
                            Button(model.enginesNotInstalled.count == 1 ? "Install…" : "Engines…") { app.showEngine(model.enginesNotInstalled.first) }
                                .buttonStyle(.link).font(.caption)
                                .help("Opens Engines on \(app.engineName(model.enginesNotInstalled.first ?? ""))")
                        }
                    }
                }
                if model.kind != .speech && model.kind != .voice {   // audio models have no context to choose
                    settingRow("Context") {
                        Dropdown(Fmt.contextChoices(for: model)
                            .map { ($0, "\(Fmt.tokens($0)) tokens") }, selection: $context)
                    }
                }
                let drafts = usableDrafts
                if !drafts.isEmpty || app.adapter(engineID)?.hasBuiltInDraft == true {
                    settingRow("Draft") {
                        Dropdown([("", app.adapter(engineID)?.hasBuiltInDraft == true ? "Built in" : "None")]
                                    + drafts.map { ($0.id, "\(ModelNames.line($0)) · \(Fmt.disk($0.sizeBytes))") }, selection: $draftID)
                            .help("A small model of the same family drafts tokens that the big one checks: same answers, often much faster.")
                    }
                }
                if engineID == "omlx", MTPHead.isIn(model) {
                    settingRow("Draft") {
                        Dropdown([(false, "Off"), (true, "Built in")], selection: Binding(get: { app.tuning(model.id).drafting == true }, set: { v in app.setTuning(model.id) { $0.drafting = v ? true : nil } }))
                            .help("The model guesses a few words ahead with a part of its own, then checks them: same answers, often faster. Leave it off when several requests come at once. Needs the model restarted.")
                    }
                }
                if engineID == "splash" {
                    settingRow("Memory cap") {
                        HStack {
                            Slider(value: $memoryLimit, in: 0...app.totalMemoryGB, step: 1)
                            Text(memoryLimit == 0 ? "Auto" : "\(Int(memoryLimit)) GB").monospacedDigit().frame(width: 44, alignment: .trailing)
                        }
                        .help("Splash streams the weights from disk, so it can run in less memory than the model's size")
                    }
                }
                if model.companions.visionProjector != nil {
                    settingRow("Images") { Toggle("Read images (vision)", isOn: $vision).toggleStyle(.checkbox) }
                }
                if model.kind == .text { TuningRows(model: model, engineID: engineID) }
            }
            .font(.callout)

            if app.isRunning(model) {
                let running = app.engines.first { $0.run?.modelID == model.id }
                let runContext = running?.run?.options.contextTokens
                Label("Running on \(app.engineName(running?.id ?? engineID))" + (runContext.map { " · \(Fmt.tokens($0)) tokens" } ?? ""),
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Spectral.ok).font(.callout.weight(.medium))
                if model.kind != .speech && model.kind != .voice, let runContext {
                    if context != runContext {
                        restartNote("A running model keeps the context it started with. Restart it to use \(Fmt.tokens(context)) tokens.", to: context)
                    } else if runContext < toolsContext {
                        restartNote("Tools are set to \(Fmt.tokens(toolsContext)) tokens, but this is running at \(Fmt.tokens(runContext)). Long conversations will fill it and be cut off.", to: toolsContext)
                    }
                }
            } else {
                if let fit = app.fit(model, context: context, options: launchOptions, engineID: engineID) {
                    FitMeter(fit: fit, totalBytes: Int64(app.totalMemoryGB * 1_073_741_824))
                    if let need = app.shortfall(fit) { CompactQuitSuggestion(need: need, fit: fit) }
                }
                Button { app.requestStart(model, on: engineID, options: launchOptions) } label: {
                    Label("Start on \(app.engineName(engineID))", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(app.isEngineBusy || engineID.isEmpty)
                if let note = app.engineBusyNote {
                    Text(note).font(.caption).foregroundStyle(Spectral.inkTertiary)
                }
                if let effect = app.startEffect(model) {
                    Text(effect.text + ".").font(.caption).foregroundStyle(effect.stops ? Spectral.amber : Spectral.ok)
                }
            }
            if model.kind == .text {
                Rectangle().fill(Spectral.hairline).frame(height: 1)
                toolsRow
            }
        }
        .spectralCard(padding: 14, radius: Spectral.Radius.inner)
        .alert("Restart \(model.name) with \(Fmt.tokens(restartTo ?? 0)) tokens?",
               isPresented: Binding(get: { restartTo != nil }, set: { if !$0 { restartTo = nil } })) {
            Button("Restart") { if let t = restartTo { restart(at: t) }; restartTo = nil }
            Button("Cancel", role: .cancel) { restartTo = nil }
        } message: {
            Text(restartMessage(restartTo ?? 0))
        }
    }

    private func settingRow<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        GridRow {
            Text(label).foregroundStyle(Spectral.inkSecondary).gridColumnAlignment(.leading)
            content()
        }
    }

    /// What the router uses when a tool asks for this model: one line, and a button to save the
    /// settings above for tools (or go back to the defaults).
    private var toolsRow: some View {
        let savedEngine = app.router.routerEngines?[model.id], savedContext = app.router.routerModelContext?[model.id]
        let saved = savedEngine != nil || savedContext != nil
        let effectiveEngine = app.preferredEngine(model) ?? ""
        let effectiveContext = savedContext ?? app.router.routerContextTokens ?? 32768
        let matches = effectiveEngine == engineID && effectiveContext == context
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "point.3.filled.connected.trianglepath.dotted").foregroundStyle(Spectral.inkTertiary)
            VStack(alignment: .leading, spacing: 1) {
                Text("For tools").font(.caption.weight(.semibold)).foregroundStyle(Spectral.inkSecondary)
                Text("\(app.engineName(effectiveEngine)) · \(Fmt.tokens(effectiveContext)) tokens\(saved ? "" : " (defaults)")")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary)
            }
            Spacer()
            if matches {
                Label("Same as above", systemImage: "checkmark").font(.caption).foregroundStyle(Spectral.ok).labelStyle(.titleAndIcon)
            } else {
                Button("Use Above") {
                    var s = GhostSettings(); s.routerEngines = [model.id: engineID]; s.routerModelContext = [model.id: context]; app.updateRouter(s)
                }
                .controlSize(.small)
                .help("When a tool asks for this model, start it with the engine and context chosen above")
            }
            if saved {
                Button { var s = GhostSettings(); s.routerEngines = [model.id: ""]; s.routerModelContext = [model.id: 0]; app.updateRouter(s) } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.borderless).help("Back to the defaults for tools")
            }
        }
    }

    /// The context tools get for this model when they start it themselves (never more than the model holds).
    private var toolsContext: Int {
        let wanted = app.router.routerModelContext?[model.id] ?? app.router.routerContextTokens ?? 32768
        return model.contextLength.map { min(wanted, $0) } ?? wanted
    }

    /// Why a running model's context differs from what is wanted, and a button to restart it at `target`.
    private func restartNote(_ text: String, to target: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "arrow.clockwise.circle").foregroundStyle(Spectral.cobalt)
            Text(text).font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Restart with \(Fmt.tokens(target))…") { restartTo = target }
                .controlSize(.small).disabled(app.isEngineBusy)
        }
    }

    /// What restarting at `target` tokens will cost, for the confirmation: the interruption, the reload time, memory.
    private func restartMessage(_ target: Int) -> String {
        var lines = ["Ghost State stops the model and loads it again. An answer in progress is cut off, and tools wait until it is back."]
        let last = app.activity.filter { $0.kind == "start" && $0.status == .done && $0.label.hasPrefix("Start \(model.name) ") }
            .max { $0.started < $1.started }
        if let last { lines.append("The last start took about \(Fmt.duration(last.elapsed())).") }
        if let run = app.engines.first(where: { $0.run?.modelID == model.id })?.run {
            var o = run.options; o.contextTokens = target
            if let fit = app.fit(model, context: target, options: o, engineID: run.engineID), fit.verdict != .fits { lines.append(fit.message) }
        }
        return lines.joined(separator: "\n\n")
    }

    private func restart(at target: Int) {
        guard let e = app.engines.first(where: { $0.run?.modelID == model.id }), var o = e.run?.options else { return }
        o.contextTokens = target
        o.port = nil
        app.start(model, on: e.id, options: o)   // starting a running engine stops it first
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
                Text("Needs a one-file copy, \(Fmt.disk(model.sizeBytes + extra))")
                    .help("\(names) needs this model as one file, but it comes as \(model.parts.isEmpty ? "a model plus a separate engram table" : "\(model.parts.count + 1) parts"). Ghost State can join them into a copy; the original stays as it is.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Make a one-file copy") { app.join(model) }
                    .disabled(app.runningJobs.contains { $0.kind == "join" })
            }
        }
        .glassCard(cornerRadius: 14, padding: 12)
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(Spectral.inkSecondary)
            Text(v).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
        }
    }

    private func reset() {
        // Start from what tools get for this model, when that was saved.
        let savedEngine = app.router.routerEngines?[model.id].flatMap { model.engines.contains($0) ? $0 : nil }
        engineID = savedEngine ?? app.preferredEngine(model) ?? ""
        // The same default tools get (32K unless changed), so starting here and starting from a tool agree.
        let fallback = min(model.contextLength ?? Int.max, app.router.routerContextTokens ?? 32768)
        context = app.router.routerModelContext?[model.id] ?? Fmt.contextChoices(for: model).last { $0 <= fallback } ?? 4096
        // A running model shows the context it is running at.
        if let running = app.engines.first(where: { $0.run?.modelID == model.id })?.run?.options.contextTokens { context = running }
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
            // Stays: what removing a copy does to other apps. How the one to keep is chosen is in the hover.
            Text("Apps that used a removed copy need to be pointed at the kept one.")
                .help("These files are byte-for-byte the same model, kept by different apps or folders. The first in each group is the one to keep: the one in use, else Ghost State's own copy, else the oldest.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if app.duplicates.isEmpty {
                EmptyState(title: "No copies left", systemImage: "checkmark.circle", message: "Every model is stored once.")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(app.duplicates) { g in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(app.model(id: g.modelIDs[0])?.name ?? "Model") · \(Fmt.disk(g.sizeBytes)) each · frees \(Fmt.disk(g.reclaimableBytes))")
                                .font(.headline)
                            ForEach(Array(g.modelIDs.enumerated()), id: \.element) { i, id in
                                HStack(spacing: 10) {
                                    Image(systemName: i == 0 ? "star.fill" : "doc").foregroundStyle(i == 0 ? Spectral.mint : .secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.model(id: id).map { sourceName($0) } ?? "").font(.callout)
                                        Text(Fmt.path(g.paths[i]))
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
            Text("Other apps may still use them, so check before removing.")
                .help("Not started in Ghost State or asked for by a tool in the last 30 days, which is as far back as it remembers, and on disk for longer than that.")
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
                                Text(ModelNames.line(m)).lineLimit(1).truncationMode(.middle).help(m.name)
                                Text([Fmt.disk(m.sizeBytes), m.sourceKind == .lmstudio ? "LM Studio" : m.sourceKind == .huggingface ? "Hugging Face cache" : "Folder"]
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

/// Memory for a start, in one line and one bar: what it needs against what is free, coloured by
/// whether it fits. The full explanation is in the tooltip.
struct FitMeter: View {
    let fit: FitEstimate
    let totalBytes: Int64

    var body: some View {
        let color: Color = fit.verdict == .fits ? Spectral.ok : fit.verdict == .tight ? Spectral.amber : Spectral.danger
        let gib = { (b: Int64) in Fmt.memory(UInt64(max(0, b))) }
        VStack(alignment: .leading, spacing: 6) {
            let icon = Image(systemName: fit.verdict == .fits ? "checkmark.circle.fill" : fit.verdict == .tight ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
            let title = Text(verdict).font(.callout.weight(.semibold)).foregroundStyle(color)
            let needs = Text("needs \(gib(fit.totalBytes)) · \(gib(fit.budgetBytes)) free").font(.caption).monospacedDigit().foregroundStyle(Spectral.inkSecondary)
            // One line when the panel is wide enough; otherwise the figures go under the verdict
            // instead of wrapping mid-phrase.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    icon.foregroundStyle(color)
                    title.lineLimit(1)
                    Spacer(minLength: 8)
                    needs.lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline) {
                    icon.foregroundStyle(color)
                    VStack(alignment: .leading, spacing: 2) {
                        title.fixedSize(horizontal: false, vertical: true)
                        needs.lineLimit(1)
                    }
                }
            }
            // Free memory as the floor; what the model needs drawn over it.
            HalftoneBar(segments: [.init(fraction: Double(min(fit.totalBytes, fit.budgetBytes)) / Double(max(totalBytes, 1)), color: color),
                                   .init(fraction: Double(max(0, fit.totalBytes - fit.budgetBytes)) / Double(max(totalBytes, 1)), color: Spectral.danger)],
                        height: 8)
            Text(["Model \(gib(fit.weightsBytes)) in memory", fit.contextBytes > 0 ? "context \(gib(fit.contextBytes))" : nil, "working \(gib(fit.overheadBytes))"]
                    .compactMap { $0 }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(Spectral.inkTertiary)
            if let streamed = fit.streamedBytes, streamed > 0 {
                Label("Holds \(gib(fit.totalBytes)) and reads \(gib(streamed)) from disk as it runs: slower, but it runs.",
                      systemImage: "internaldrive")
                    .font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(fit.message)
        .accessibilityElement(children: .combine)
    }

    private var verdict: String {
        let short = Fmt.memory(fit.shortBytes)
        switch fit.verdict {
        case .fits: return "Fits"
        case .tight: return "Tight: other apps get squeezed"
        case .tooBig: return fit.totalBytes > fit.budgetBytes ? "Short by \(short)" : "Too big for this Mac"
        }
    }
}

/// The quit suggestion folded to one line, opening to the list of apps.
struct CompactQuitSuggestion: View {
    @Environment(AppModel.self) private var app
    let need: UInt64
    let fit: FitEstimate
    @State private var open = false

    var body: some View {
        let apps = app.quitSuggestions(need: need)
        let frees = apps.reduce(UInt64(0)) { $0 + app.reclaimable($1) }
        if !apps.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button { withAnimation(Spectral.quick) { open.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "lightbulb").foregroundStyle(Spectral.amber)
                        let n = "\(apps.count) idle app\(apps.count == 1 ? "" : "s")"
                        Text(frees >= need ? "Quit \(n) to make room"
                             : frees >= UInt64(fit.shortBytes) ? "Quitting \(n) frees \(Fmt.memory(frees)): enough to start it"
                             : "Quitting \(n) frees \(Fmt.memory(frees)) of the \(Fmt.memory(fit.shortBytes)) short")
                            .foregroundStyle(Spectral.ink)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Spectral.inkTertiary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .font(.callout)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open {
                    ForEach(apps) { a in AppRow(usage: a, compact: true) }
                    if apps.count > 1 { Button("Quit All \(apps.count)") { apps.forEach(app.quit) }.controlSize(.small) }
                }
            }
            .padding(10)
            .background(Spectral.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous))
        }
    }
}

extension ModelRecord {
    /// The name without its publisher ("mlx-community/Kokoro-82M-bf16" → "Kokoro-82M-bf16").
    var shortName: String { name.contains("/") ? String(name.split(separator: "/").last ?? Substring(name)) : name }
    /// The publisher, when the name carries one.
    var owner: String? { name.contains("/") ? String(name.split(separator: "/").first ?? "") : nil }
    var formatLabel: String {
        if path.hasPrefix("apple://") { return "Built into macOS" }
        if isServed { return "On your server" }
        switch format {
        case .gguf: return "GGUF"
        case .safetensors: return Files.isFile(atPath: path + "/config.json") || Files.isDirectory(atPath: path) ? "MLX folder (safetensors)" : "Safetensors"
        case .other: return path.hasSuffix(".bin") || Files.isFile(atPath: path + "/model.bin") ? "CTranslate2" : "Other"
        }
    }
    var sizeLabel: String { path.hasPrefix("apple://") ? "Built in" : isServed ? "—" : Fmt.disk(sizeBytes) }
    /// Why nothing runs it, in a word or two.
    var notRunReason: String {
        switch kind {
        case .draft: return "Speeds up others"
        case .component: return "Part of another"
        case .speech, .voice: return format == .safetensors ? "Needs MLX Audio" : "Format not supported"
        case .unknown: return "Not recognised"
        default: return customQuantReason != nil ? "Custom quantization" : "No engine"
        }
    }
}


/// File-size bands for the Models filter.
enum SizeBand: String, CaseIterable, Identifiable {
    case under1, to5, to20, over20
    var id: String { rawValue }
    var label: String {
        switch self {
        case .under1: return "Under 1 GB"
        case .to5: return "1–5 GB"
        case .to20: return "5–20 GB"
        case .over20: return "Over 20 GB"
        }
    }
    func contains(_ bytes: Int64) -> Bool {
        let gb = Double(bytes) / 1_000_000_000
        switch self {
        case .under1: return gb < 1
        case .to5: return gb >= 1 && gb < 5
        case .to20: return gb >= 5 && gb < 20
        case .over20: return gb >= 20
        }
    }
}

/// Parameter-count bands for the Models filter.
enum ParamBand: String, CaseIterable, Identifiable {
    case under3, to9, to30, over30
    var id: String { rawValue }
    var label: String {
        switch self {
        case .under3: return "Under 3B"
        case .to9: return "3–9B"
        case .to30: return "10–30B"
        case .over30: return "Over 30B"
        }
    }
    func contains(billions b: Double?) -> Bool {
        guard let b else { return false }
        switch self {
        case .under3: return b < 3
        case .to9: return b >= 3 && b < 10
        case .to30: return b >= 10 && b <= 30
        case .over30: return b > 30
        }
    }
}

/// How one model answers and how it is kept running: rows of the model panel's settings grid. Each is
/// saved as it is chosen, and used for the app, the command line and every tool.
struct TuningRows: View {
    @Environment(AppModel.self) private var app
    let model: ModelRecord
    let engineID: String

    var body: some View {
        let t = app.tuning(model.id)
        heading("Answers", "Used when a request doesn't set its own. A tool that sends a temperature, say, keeps it. They apply from the next request.")
        row("Temperature", "Lower is steadier, higher is more varied.") {
            Dropdown(choices(t.temperature, [0, 0.2, 0.4, 0.6, 0.7, 0.8, 1, 1.2]) { String(format: "%g", $0) }, selection: bind(\.temperature))
        }
        row("Top P", "Only the likeliest words, together this probable, are considered.") {
            Dropdown(choices(t.topP, [0.8, 0.9, 0.95, 1]) { String(format: "%g", $0) }, selection: bind(\.topP))
        }
        row("Top K", "Only this many of the likeliest words are considered.") {
            Dropdown(choices(t.topK, [0, 20, 40, 64]) { $0 == 0 ? "Off" : "\($0)" }, selection: bind(\.topK))
        }
        row("Longest answer", "An answer is cut off here.") {
            Dropdown(choices(t.maxTokens, [1024, 2048, 4096, 8192, 16384, 32768], none: "No limit") { "\(Fmt.tokens($0)) tokens" }, selection: bind(\.maxTokens))
        }
        heading("Running", nil)
        if ModelTuning.parallelEngines.contains(engineID) {
            row("At once", "How many requests are answered together. More share the context, and each is slower. Needs the model restarted.") {
                Dropdown(choices(t.parallel, [1, 2, 4, 8, 16]) { $0 == 1 ? "1 request" : "\($0) requests" }, selection: bind(\.parallel))
            }
        }
        row("When idle", "When it is stopped to free memory.") {
            Dropdown(choices(t.idleMinutes, [0, 15, 30, 60, 120], none: "As in Settings (\(app.idleMinutes.map { "\($0) min" } ?? "never"))") { $0 == 0 ? "Never stop" : "Stop after \($0) min" },
                     selection: bind(\.idleMinutes))
                .disabled(t.keepLoaded == true)
        }
        GridRow { Color.clear.frame(width: 1, height: 1); KeepLoadedButton(modelID: model.id) }
    }

    private func heading(_ title: String, _ help: String?) -> some View {
        Text(title).font(.callout.weight(.semibold)).padding(.top, 6).gridCellColumns(2).help(help ?? "")
    }
    private func row<C: View>(_ label: String, _ help: String, @ViewBuilder _ content: () -> C) -> some View {
        GridRow {
            Text(label).foregroundStyle(Spectral.inkSecondary).gridColumnAlignment(.leading)
            content().help(help)
        }
    }
    /// Default first, then the usual values, with the saved one among them when it is another.
    private func choices<V: Comparable & Hashable>(_ saved: V?, _ usual: [V], none: String = "Default", _ name: (V) -> String) -> [(V?, String)] {
        let all = Set(usual + (saved.map { [$0] } ?? [])).sorted()
        return [(nil, none)] + all.map { (Optional($0), name($0)) }
    }
    private func bind<V>(_ key: WritableKeyPath<ModelTuning, V?>) -> Binding<V?> {
        Binding(get: { app.tuning(model.id)[keyPath: key] }, set: { v in app.setTuning(model.id) { $0[keyPath: key] = v } })
    }
}
