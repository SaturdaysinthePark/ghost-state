import GhostCore
import SwiftUI

/// One search result as a table row: the plain values each column sorts by.
struct DiscoverRow: Identifiable {
    struct EngineBadge: Hashable { var id: String; var name: String; var installed: Bool }

    let model: HubModel
    let engines: [EngineBadge]
    let fits: Bool?
    /// Fits in the memory free now (green), as opposed to once apps are closed (amber).
    let fitsNow: Bool
    /// Already downloaded (a model in the library came from this repository).
    let inLibrary: Bool
    var id: String { model.id }
    var name: String { model.id.split(separator: "/").last.map(String.init) ?? model.id }
    var publisher: String { model.facts.publisher }
    var format: HubFormat? { model.hubFormat }
    var formatRank: Int { format.flatMap { HubFormat.allCases.firstIndex(of: $0) } ?? HubFormat.allCases.count }
    var billions: Double { model.facts.billions ?? 0 }
    /// About what the usual download takes (Q4_K_M, from the parameter count); 0 when the size is not known.
    var bytes: Int64 { model.facts.typicalBytes ?? 0 }
    var downloads: Int { model.downloads ?? 0 }
    var likes: Int { model.likes ?? 0 }
    var updated: Date { model.lastModified ?? .distantPast }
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
    @State private var sortOrder = [KeyPathComparator(\DiscoverRow.downloads, order: .reverse)]

    private var rows: [DiscoverRow] {
        models.map { m in
            let engines = app.adapters.filter { $0.runsHubRepo(m) }.map { a in
                DiscoverRow.EngineBadge(id: a.id, name: a.displayName, installed: app.engines.first { $0.id == a.id }?.installed == true)
            }
            let fits = app.likelyFits(m, memoryBytes: memoryBytes)
            return DiscoverRow(model: m, engines: engines, fits: fits, fitsNow: fits == true && app.fitsNow(m),
                               inLibrary: have.contains(m.id.lowercased()))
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
        Table(rows.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { r in
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Text(r.name).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(r.format == nil ? Spectral.inkTertiary : Spectral.ink)
                        if r.inLibrary {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(Spectral.ok).imageScale(.small)
                                .help("You already have a version of this")
                        }
                    }
                    Text(r.publisher).font(.caption2).foregroundStyle(Spectral.inkTertiary).lineLimit(1)
                }
            }
            .width(min: 170, ideal: 250)
            TableColumn("Format", value: \.formatRank) { r in
                if let f = r.format {
                    Text(f.title).font(.caption.weight(.semibold)).foregroundStyle(f == .gguf ? Spectral.mint : Spectral.cobalt)
                } else {
                    Text("–").foregroundStyle(Spectral.inkTertiary)
                }
            }
            .width(min: 48, ideal: 54, max: 64)
            TableColumn("Params", value: \.billions) { r in
                if let b = r.model.facts.billions {
                    Text(ResultRow.params(b, active: r.model.facts.activeBillions)).monospacedDigit().lineLimit(1)
                } else {
                    Text("–").foregroundStyle(Spectral.inkTertiary)
                }
            }
            .width(min: 56, ideal: 96)
            TableColumn("Download", value: \.bytes) { r in
                if r.bytes > 0 {
                    Text("≈ " + ByteFormat.disk(r.bytes)).monospacedDigit().lineLimit(1)
                        .help("About what the usual download takes (Q4_K_M, worked out from the parameter count). Open the model to see each version's exact size.")
                } else {
                    Text("–").foregroundStyle(Spectral.inkTertiary)
                }
            }
            .width(min: 62, ideal: 80)
            TableColumn("Fits", value: \.fitRank) { r in
                switch r.fits {
                case .some(true) where r.fitsNow:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Spectral.ok).help("Fits in the memory free now")
                case .some(true):
                    Image(systemName: "checkmark.circle").foregroundStyle(Spectral.amber).help("Fits this Mac if you close apps")
                case .some(false): Text("Too big").font(.caption).foregroundStyle(Spectral.danger).help("More than this Mac can hold")
                case .none: Text("–").foregroundStyle(Spectral.inkTertiary).help("Size unknown")
                }
            }
            .width(min: 38, ideal: 52, max: 64)
            TableColumn("Runs on", value: \.engineRank) { r in enginesCell(r) }
                .width(min: 110, ideal: 170)
            TableColumn("Can do") { r in
                HStack(spacing: 4) {
                    ForEach(r.model.facts.capabilities.filter { $0 != .tools }, id: \.self) { c in
                        Image(systemName: c.symbol).help(c.title)
                    }
                }
                .foregroundStyle(Spectral.inkSecondary)
            }
            .width(min: 44, ideal: 56, max: 90)
            TableColumn("Downloads", value: \.downloads) { r in
                Text(r.model.downloads.map(DiscoverView.count) ?? "–").monospacedDigit()
            }
            .width(min: 58, ideal: 72)
            TableColumn("Likes", value: \.likes) { r in
                Text(r.model.likes.map(String.init) ?? "–").monospacedDigit()
            }
            .width(min: 40, ideal: 48)
            TableColumn("Updated", value: \.updated) { r in
                if let d = r.model.lastModified {
                    Text(d.formatted(.relative(presentation: .named))).lineLimit(1)
                } else {
                    Text("–").foregroundStyle(Spectral.inkTertiary)
                }
            }
            .width(min: 66, ideal: 96)
        }
    }

    /// The engines that run it: installed ones in full, others dimmed (they install from the Engines screen).
    @ViewBuilder private func enginesCell(_ r: DiscoverRow) -> some View {
        if r.engines.isEmpty {
            Text("Nothing here runs it").font(.caption).foregroundStyle(Spectral.inkTertiary)
        } else {
            HStack(spacing: 6) {
                ForEach(r.engines.prefix(3), id: \.id) { e in
                    Text(e.name).font(.caption).lineLimit(1)
                        .foregroundStyle(e.installed ? Spectral.ink : Spectral.inkTertiary)
                        .help(e.installed ? "\(e.name) is installed" : "\(e.name) is not installed yet: install it from Engines")
                }
                if r.engines.count > 3 { Text("+\(r.engines.count - 3)").font(.caption).foregroundStyle(Spectral.inkTertiary) }
            }
        }
    }
}
