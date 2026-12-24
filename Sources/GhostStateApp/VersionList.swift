import SwiftUI
import GhostCore

/// A repository's versions as one list to choose from: the best for this Mac first, each with its quality in
/// plain words, its download and whether it fits in memory. A long list scrolls in place, so what follows stays put.
struct VersionList: View {
    let choices: [HubChoice]
    let repo: String
    let recommended: Int?
    /// The engines that run a version, by name; shown where the versions need different ones.
    let engines: (HubChoice) -> String
    @Binding var selection: Int

    private var order: [Int] { (recommended.map { [$0] } ?? []) + choices.indices.filter { $0 != recommended } }
    private var namesEngines: Bool { Set(choices.filter { $0.unsupported == nil }.map(\.onlyEngine)).count > 1 }
    static let sizeWidth: CGFloat = 60, memoryWidth: CGFloat = 70, scrollsPast = 7, scrollHeight: CGFloat = 300

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 8) {
                Text("Version").padding(.leading, 22)
                Spacer(minLength: 0)
                Text("Download").frame(width: Self.sizeWidth, alignment: .trailing)
                Text("Memory").frame(width: Self.memoryWidth, alignment: .leading)
            }
            .font(.caption).foregroundStyle(Spectral.inkTertiary).padding(.horizontal, 8).accessibilityHidden(true)
            if choices.count > Self.scrollsPast {
                ScrollView { rows }.frame(height: Self.scrollHeight)
                Divider()
            } else { rows }
        }
    }

    private var rows: some View {
        VStack(spacing: 2) { ForEach(order, id: \.self) { row($0) } }
    }

    private func row(_ i: Int) -> some View {
        let c = choices[i], on = i == selection, best = i == recommended && choices.count > 1
        let name = c.variant.shortLabel(repo: repo), memory = Self.memory(c)
        let runs = namesEngines ? engines(c) : ""
        let notes = [c.onlyEngine != nil ? "Its maker's own format" : QuantTier.label(c.variant.label), runs].filter { !$0.isEmpty }
        return Button { selection = i } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Spectral.cobalt : Spectral.inkTertiary).frame(width: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(c.unsupported == nil ? Spectral.ink : Spectral.inkSecondary)
                    ForEach(notes, id: \.self) { Text($0).font(.caption).foregroundStyle(Spectral.inkSecondary).lineLimit(1) }
                    if c.downloaded { Label("Downloaded", systemImage: "checkmark.circle.fill").labelStyle(.titleAndIcon).font(.caption.weight(.semibold)).foregroundStyle(Spectral.ok) }
                    if best { Text("Best for this Mac").font(.caption.weight(.semibold)).foregroundStyle(Spectral.ok) }
                }
                Spacer(minLength: 0)
                Text(Fmt.disk(c.variant.totalBytes)).font(.callout).monospacedDigit().lineLimit(1).frame(width: Self.sizeWidth, alignment: .trailing)
                Text(memory.text).lineLimit(1).font(.caption.weight(.semibold)).foregroundStyle(memory.color).frame(width: Self.memoryWidth, alignment: .leading)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(on ? Spectral.cobalt.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay { if on { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Spectral.cobalt.opacity(0.8), lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(c.variant.name + (c.variant.files.count > 1 ? " · \(c.variant.files.count) files" : ""))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([name] + notes + [best ? "best for this Mac" : "", c.downloaded ? "downloaded" : "", Fmt.disk(c.variant.totalBytes), memory.text]).filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private static func memory(_ c: HubChoice) -> (text: String, color: Color) {
        if c.unsupported != nil { return ("Won't run", Spectral.danger) }
        switch c.fit.verdict { case .fits: return ("Fits now", Spectral.ok); case .tight: return ("Close apps", Spectral.amber); case .tooBig: return ("Too big", Spectral.danger) }
    }
}
