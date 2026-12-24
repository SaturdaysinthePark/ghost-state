import GhostCore
import SwiftUI

/// One search result as a table row: the plain values each column sorts by.
struct DiscoverRow: Identifiable {
    struct EngineBadge: Hashable { var id: String; var name: String; var installed: Bool }

    let model: HubModel
    /// What the download takes: its real size once looked up, else a guess; 0 when not known.
    let bytes: Int64
    /// The real sizes, once looked up.
    let size: HubSize?
    let engines: [EngineBadge]
    let fits: Bool?
    /// Fits in the memory free now (green), as opposed to once apps are closed (amber).
    let fitsNow: Bool
    /// Already downloaded (a model in the library came from this repository).
    let inLibrary: Bool
    /// When this person liked it on Hugging Face.
    let liked: Date?
    /// Published for GPU servers: Macs run copies of it.
    let original: Bool
    var id: String { model.id }
    var name: String { model.id.split(separator: "/").last.map(String.init) ?? model.id }
    var publisher: String { model.facts.publisher }
    var format: HubFormat? { model.hubFormat }
    var formatRank: Int { format.flatMap { HubFormat.allCases.firstIndex(of: $0) } ?? HubFormat.allCases.count }
    var billions: Double { model.facts.billions ?? 0 }
    var downloads: Int { model.downloads ?? 0 }
    var likes: Int { model.likes ?? 0 }
    var published: Date { model.createdAt ?? .distantPast }
    let family: String
    /// What the date column shows: when it was updated, or liked.
    let when: Date
    var updated: Date { model.lastModified ?? .distantPast }
    var sizeHelp: String {
        if let s = size, s.count > 1 {
            return "\(s.name), the version \(s.fits ? "suggested for this Mac" : "that is smallest"). Its \(s.count) versions run from \(ByteFormat.disk(s.smallest)) to \(ByteFormat.disk(s.largest))."
        }
        return size != nil || model.listedBytes != nil ? "The size of its download" : "About what the usual download takes, worked out from the parameter count. Its real size hasn't been read yet."
    }
    /// Fits first, unknown next, too big last.
    var fitRank: Int { fits == true ? (fitsNow ? 0 : 1) : fits == nil ? 2 : 3 }
    /// Engines that run it, the ones installed first when sorting.
    var engineRank: Int { engines.count * 2 + (engines.contains { $0.installed } ? 1 : 0) }
}

/// Discover's results as a table: every column sorts, and "Runs on" says which engines take the download
/// (from each engine's own declaration), dimmed when that engine is not installed yet.
struct DiscoverTable: View {
    @Environment(AppModel.self) private var app
    let models: [HubModel]
    @Binding var selection: String?
    let memoryBytes: UInt64
    /// What Hugging Face is asked for: the Sort menu and the headings for dates, downloads and likes both set it.
    /// Nil: the order the models came in, or for likes, the newest like first.
    @Binding var sort: HubSort?
    /// Listing likes: the date column says when each was liked.
    let showsLikes: Bool
    @State private var sortOrder: [KeyPathComparator<DiscoverRow>]

    init(models: [HubModel], selection: Binding<String?>, memoryBytes: UInt64, sort: Binding<HubSort?>, showsLikes: Bool = false) {
        self.models = models; _selection = selection; self.memoryBytes = memoryBytes; _sort = sort; self.showsLikes = showsLikes
        _sortOrder = State(initialValue: Self.order(for: sort.wrappedValue, likes: showsLikes))
    }

    private var rows: [DiscoverRow] {
        models.map { m in
            let engines = app.adapters.filter { app.runs($0, m) }.map { a in
                DiscoverRow.EngineBadge(id: a.id, name: a.displayName, installed: app.engines.first { $0.id == a.id }?.installed == true)
            }
            // Whether it fits means nothing where nothing here runs it.
            let fits = engines.isEmpty && !m.isOriginal ? nil : app.likelyFits(m, memoryBytes: memoryBytes)
            return DiscoverRow(model: m, bytes: app.downloadBytes(m) ?? 0, size: app.knownSizes[m.id], engines: engines, fits: fits, fitsNow: fits == true && app.fitsNow(m),
                               inLibrary: have.contains(m.id.lowercased()), liked: app.liked.dates[m.id], original: m.isOriginal, family: ModelFamily.of(m),
                               when: (showsLikes ? app.liked.dates[m.id] : m.lastModified) ?? .distantPast)
        }
    }

    /// Repositories the library already holds a model from.
    private var have: Set<String> {
        Set(app.models.compactMap { m -> String? in
            guard let r = m.source.range(of: "huggingface.co/") else { return nil }
            return String(m.source[r.upperBound...]).lowercased()
        })
    }

    var body: some View {
        Table(sortOrder.isEmpty ? rows : rows.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
            whatItIs
            howItDoes
        }
        // Dates, counts and sizes start with the newest and biggest: a first click on a heading is ascending otherwise.
        .onChange(of: sortOrder) { old, new in
            guard let first = new.first else { return }
            if first.order == .forward, first.keyPath != old.first?.keyPath, Self.biggestFirst.contains(first.keyPath) {
                sortOrder[0].order = .reverse
            } else if first.order == .reverse, let asked = HubSort.allCases.first(where: { Self.order(for: $0, likes: showsLikes).first?.keyPath == first.keyPath }), asked != sort {
                sort = asked   // the newest of all of Hugging Face, not of the rows already here
            }
        }
        .onChange(of: sort) {
            let order = Self.order(for: sort, likes: showsLikes)
            if order != sortOrder { sortOrder = order }
        }
    }

    /// The model itself. In two halves because the compiler gives up on twelve columns at once.
    @TableColumnBuilder<DiscoverRow, KeyPathComparator<DiscoverRow>>
    private var whatItIs: some TableColumnContent<DiscoverRow, KeyPathComparator<DiscoverRow>> {
        TableColumn("Name", value: \.name) { r in
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(r.name).lineLimit(1).truncationMode(.middle)
                        .rowInk(r.format == nil && !showsLikes ? Spectral.inkTertiary : Spectral.ink)
                    if r.inLibrary {
                        Image(systemName: "checkmark.seal.fill").rowInk(Spectral.ok).imageScale(.small)
                            .help("You already have a version of this")
                    }
                    if let d = r.liked {
                        Image(systemName: "heart.fill").rowInk(Spectral.rose).imageScale(.small)
                            .help("You liked it on Hugging Face on " + d.formatted(date: .long, time: .omitted)).accessibilityLabel("Liked")
                    }
                }
                Text(r.publisher).font(.caption2).rowInk(Spectral.inkTertiary).lineLimit(1)
            }
        }
        .width(min: 150, ideal: 166)
        TableColumn("Family", value: \.family) { r in Text(r.family).lineLimit(1).help(r.family) }
            .width(min: 70, ideal: 112)
        TableColumn(showsLikes ? "Liked" : "Updated", value: \.when) { r in date(r.when == .distantPast ? nil : r.when) }
            .width(min: 58, ideal: 74)
        TableColumn("Download", value: \.bytes) { r in
            if r.bytes > 0 {
                Text((r.size == nil && r.model.listedBytes == nil ? "≈ " : "") + ByteFormat.disk(r.bytes)).monospacedDigit().lineLimit(1)
                    .help(r.sizeHelp)
            } else {
                Text("–").rowInk(Spectral.inkTertiary)
            }
        }
        .width(min: 62, ideal: 80)
        TableColumn("Fits", value: \.fitRank) { r in
            switch r.fits {
            case .some(true) where r.fitsNow:
                Image(systemName: "checkmark.circle.fill").rowInk(Spectral.ok).help("Fits in the memory free now")
            case .some(true):
                Image(systemName: "checkmark.circle").rowInk(Spectral.amber).help("Fits this Mac if you close apps")
            case .some(false): Text("Too big").font(.caption).rowInk(Spectral.danger).help("More than this Mac can hold")
            case .none: Text("–").rowInk(Spectral.inkTertiary).help(r.bytes > 0 ? "Nothing here runs it" : "Size unknown")
            }
        }
        .width(min: 38, ideal: 52, max: 64)
        TableColumn("Params", value: \.billions) { r in
            if let b = r.model.facts.billions {
                Text(ResultRow.params(b, active: r.model.facts.activeBillions)).monospacedDigit().lineLimit(1)
            } else {
                Text("–").rowInk(Spectral.inkTertiary)
            }
        }
        .width(min: 56, ideal: 96)
    }

    /// How popular it is, and what runs it.
    @TableColumnBuilder<DiscoverRow, KeyPathComparator<DiscoverRow>>
    private var howItDoes: some TableColumnContent<DiscoverRow, KeyPathComparator<DiscoverRow>> {
        TableColumn("Downloads", value: \.downloads) { r in
            Text(r.model.downloads.map(DiscoverView.count) ?? "–").monospacedDigit()
        }
        .width(min: 58, ideal: 72)
        TableColumn("Likes", value: \.likes) { r in
            Text(r.model.likes.map(String.init) ?? "–").monospacedDigit()
        }
        .width(min: 40, ideal: 48)
        TableColumn("Published", value: \.published) { r in date(r.model.createdAt) }
            .width(min: 58, ideal: 74)
        TableColumn("Runs on", value: \.engineRank) { r in enginesCell(r) }
            .width(min: 110, ideal: 170)
        TableColumn("Format", value: \.formatRank) { r in
            if let f = r.format {
                Text(f.title).font(.caption.weight(.semibold)).rowInk(f == .gguf ? Spectral.mint : Spectral.cobalt)
            } else if r.original {
                Text("Original").font(.caption).rowInk(Spectral.inkSecondary).help("As its makers published it. Open it for copies that run on a Mac.")
            } else {
                Text("–").rowInk(Spectral.inkTertiary)
            }
        }
        .width(min: 48, ideal: 54, max: 64)
        TableColumn("Can do") { r in
            HStack(spacing: 4) {
                ForEach(r.model.facts.capabilities.filter { $0 != .tools }, id: \.self) { c in
                    Image(systemName: c.symbol).help(c.title)
                }
            }
            .rowInk(Spectral.inkSecondary)
        }
        .width(min: 44, ideal: 56, max: 90)
    }

    private static let biggestFirst: Set<PartialKeyPath<DiscoverRow>> = [\.when, \.updated, \.published, \.downloads, \.likes, \.bytes, \.billions, \.engineRank]

    /// The column the Sort menu's choice stands for. Trending has none: those stay in Hugging Face's order.
    private static func order(for sort: HubSort?, likes: Bool) -> [KeyPathComparator<DiscoverRow>] {
        switch sort {
        case .downloads: [KeyPathComparator(\.downloads, order: .reverse)]
        case .likes: [KeyPathComparator(\.likes, order: .reverse)]
        case .updated: [KeyPathComparator(likes ? \.updated : \.when, order: .reverse)]
        case .created: [KeyPathComparator(\.published, order: .reverse)]
        case .trending: []
        case nil: likes ? [KeyPathComparator(\.when, order: .reverse)] : []
        }
    }

    @ViewBuilder private func date(_ d: Date?) -> some View {
        if let d {
            Text(d.formatted(d > Date().addingTimeInterval(-300 * 86_400) ? .dateTime.day().month(.abbreviated) : .dateTime.month(.abbreviated).year()))
                .monospacedDigit().lineLimit(1).help(d.formatted(date: .long, time: .shortened))
        } else {
            Text("–").rowInk(Spectral.inkTertiary)
        }
    }

    /// The engines that run it: installed ones in full, others dimmed (they install from the Engines screen).
    @ViewBuilder private func enginesCell(_ r: DiscoverRow) -> some View {
        if r.engines.isEmpty {
            Text(r.original ? "Copies of it may run" : "Nothing here runs it").font(.caption).rowInk(Spectral.inkTertiary)
        } else {
            HStack(spacing: 6) {
                ForEach(r.engines.prefix(3), id: \.id) { e in
                    Text(e.name).font(.caption).lineLimit(1)
                        .rowInk(e.installed ? Spectral.ink : Spectral.inkTertiary)
                        .help(e.installed ? "\(e.name) is installed" : "\(e.name) is not installed yet: install it from Engines")
                }
                if r.engines.count > 3 { Text("+\(r.engines.count - 3)").font(.caption).rowInk(Spectral.inkTertiary) }
            }
        }
    }
}

/// A colour in a table row that turns white on the selected row's blue, where ours can't be read.
private struct RowInk: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence
    let color: Color
    func body(content: Content) -> some View { content.foregroundStyle(prominence == .increased ? Color.white : color) }
}
private extension View {
    func rowInk(_ color: Color) -> some View { modifier(RowInk(color: color)) }
}
