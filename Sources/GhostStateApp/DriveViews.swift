import GhostCore
import SwiftUI

extension AppModel {
    /// The drive `path` is on, with the models Ghost State found there (fresh free space).
    func drive(for path: String) -> VolumeUsage? {
        guard var v = Library.volume(of: path) else { return nil }
        v.modelBytes = library?.volumes.first { $0.path == v.path }?.modelBytes ?? 0
        return v
    }
    /// The drive downloads go to.
    var downloadDrive: VolumeUsage? { drive(for: GhostPaths.modelsDirectory) }
}

/// A drive at a glance: models, everything else, and free space, out of its total. With `adding`,
/// a download about to land there shows as its own part, and free space after it.
struct DriveCapacity: View {
    let volume: VolumeUsage
    var adding: Int64 = 0
    var compact = false

    private var drive: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "internaldrive").foregroundStyle(Spectral.inkTertiary)
            Text(volume.name).foregroundStyle(Spectral.ink).lineLimit(1)
        }
    }
    private var size: some View {
        Text("of \(Fmt.disk(volume.totalBytes))").font(.caption).foregroundStyle(Spectral.inkTertiary).monospacedDigit().lineLimit(1).fixedSize()
    }
    private func left(_ after: Int64, _ adding: Int64, _ tooBig: Bool) -> some View {
        Text(adding > 0 ? "\(Fmt.disk(max(0, after))) free after" : "\(Fmt.disk(volume.freeBytes)) free")
            .font(compact ? .caption.weight(.medium) : Spectral.number(15)).monospacedDigit()
            .foregroundStyle(tooBig ? Spectral.danger : Spectral.ink).lineLimit(1).fixedSize()
    }

    var body: some View {
        let total = max(volume.totalBytes, 1)
        let models = volume.modelBytes
        let other = max(0, volume.totalBytes - volume.freeBytes - models)
        let after = volume.freeBytes - adding
        let tooBig = adding > 0 && after < 1 << 30
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            // On one line where there is room, else the space left under the drive's name.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) { drive; Spacer(); left(after, adding, tooBig); size }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) { drive; Spacer(); size }
                    left(after, adding, tooBig)
                }
            }
            .font(compact ? .caption : .callout)
            HalftoneBar(segments: [.init(fraction: Double(models) / Double(total), color: Spectral.cobalt),
                                   .init(fraction: Double(min(adding, max(0, volume.freeBytes))) / Double(total), color: Spectral.mint),
                                   .init(fraction: Double(other) / Double(total), color: Spectral.inkTertiary)],
                        height: compact ? 6 : 8)
            if compact {
                Text("Models \(Fmt.disk(models)) · everything else \(Fmt.disk(other))")
                    .font(.caption2).foregroundStyle(Spectral.inkTertiary).monospacedDigit()
            } else {
                FlowRow(spacing: 14) {
                    LegendItem(name: "Models", value: Fmt.disk(models), color: Spectral.cobalt)
                    if adding > 0 { LegendItem(name: "This download", value: Fmt.disk(adding), color: Spectral.mint) }
                    LegendItem(name: "Everything else", value: Fmt.disk(other), color: Spectral.inkTertiary)
                    LegendItem(name: "Free", value: Fmt.disk(max(0, adding > 0 ? after : volume.freeBytes)), color: Spectral.hairline)
                }
            }
            if tooBig {
                Text(after < 0 ? "Not enough space: \(Fmt.disk(-after)) more is needed." : "This leaves less than 1 GB free on \(volume.name).")
                    .font(.caption).foregroundStyle(Spectral.danger)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(volume.name): \(Fmt.disk(volume.freeBytes)) free of \(Fmt.disk(volume.totalBytes)). Models \(Fmt.disk(models)), everything else \(Fmt.disk(other))"
                            + (adding > 0 ? ". This download \(Fmt.disk(adding)) leaves \(Fmt.disk(max(0, after))) free." : "."))
    }
}
