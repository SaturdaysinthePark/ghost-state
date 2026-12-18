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

    var body: some View {
        let total = max(volume.totalBytes, 1)
        let models = volume.modelBytes
        let other = max(0, volume.totalBytes - volume.freeBytes - models)
        let after = volume.freeBytes - adding
        let tooBig = adding > 0 && after < 1 << 30
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "internaldrive").foregroundStyle(Spectral.inkTertiary)
                Text(volume.name).foregroundStyle(Spectral.ink).lineLimit(1)
                Spacer()
                Text(adding > 0 ? "\(Fmt.bytes(max(0, after))) free after" : "\(Fmt.bytes(volume.freeBytes)) free")
                    .font(compact ? .caption.weight(.medium) : Spectral.number(15)).monospacedDigit()
                    .foregroundStyle(tooBig ? Spectral.danger : Spectral.ink)
                Text("of \(Fmt.bytes(volume.totalBytes))").font(.caption).foregroundStyle(Spectral.inkTertiary).monospacedDigit()
            }
            .font(compact ? .caption : .callout)
            HalftoneBar(segments: [.init(fraction: Double(models) / Double(total), color: Spectral.cobalt),
                                   .init(fraction: Double(min(adding, max(0, volume.freeBytes))) / Double(total), color: Spectral.mint),
                                   .init(fraction: Double(other) / Double(total), color: Spectral.inkTertiary)],
                        height: compact ? 6 : 8)
            if compact {
                Text("Models \(Fmt.bytes(models)) · everything else \(Fmt.bytes(other))")
                    .font(.caption2).foregroundStyle(Spectral.inkTertiary).monospacedDigit()
            } else {
                FlowRow(spacing: 14) {
                    LegendItem(name: "Models", value: Fmt.bytes(models), color: Spectral.cobalt)
                    if adding > 0 { LegendItem(name: "This download", value: Fmt.bytes(adding), color: Spectral.mint) }
                    LegendItem(name: "Everything else", value: Fmt.bytes(other), color: Spectral.inkTertiary)
                    LegendItem(name: "Free", value: Fmt.bytes(max(0, adding > 0 ? after : volume.freeBytes)), color: Spectral.hairline)
                }
            }
            if tooBig {
                Text(after < 0 ? "Not enough space: \(Fmt.bytes(-after)) more is needed." : "This leaves less than 1 GB free on \(volume.name).")
                    .font(.caption).foregroundStyle(Spectral.danger)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(volume.name): \(Fmt.bytes(volume.freeBytes)) free of \(Fmt.bytes(volume.totalBytes)). Models \(Fmt.bytes(models)), everything else \(Fmt.bytes(other))"
                            + (adding > 0 ? ". This download \(Fmt.bytes(adding)) leaves \(Fmt.bytes(max(0, after))) free." : "."))
    }
}
