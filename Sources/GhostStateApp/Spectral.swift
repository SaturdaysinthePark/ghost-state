import AppKit
import SwiftUI

/// Spectral: Ghost State's design language. Dark first (deep graphite, halftone dots, glow, a little
/// glass), with a light variant ("Spectral Day") that follows the Mac's appearance. Every colour,
/// radius and motion value the screens use comes from here.
enum Spectral {
    // MARK: colour

    /// A colour with a light and a dark value, resolved by the view's appearance.
    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil ? dark : light
        })
    }
    static func hex(_ v: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: alpha)
    }

    /// Page background: graphite at night, paper by day.
    static let canvas = dynamic(light: hex(0xF6F6F3), dark: hex(0x0B0C0F))
    /// Card surface.
    static let surface = dynamic(light: hex(0xFFFFFF), dark: hex(0x17181C))
    /// Inset surface inside a card.
    static let inset = dynamic(light: hex(0x000000, 0.035), dark: hex(0xFFFFFF, 0.035))
    static let hairline = dynamic(light: hex(0x000000, 0.08), dark: hex(0xFFFFFF, 0.08))
    static let ink = dynamic(light: hex(0x14151A), dark: hex(0xF2F3F5))
    static let inkSecondary = dynamic(light: hex(0x5C5F66), dark: hex(0xA4A6AC))
    static let inkTertiary = dynamic(light: hex(0x8A8D94), dark: hex(0x6C6F76))

    /// Accents. Darker by day so text and thin marks keep 4.5:1 contrast on paper.
    static let cobalt = dynamic(light: hex(0x3550E0), dark: hex(0x5B7CFF))
    static let mint = dynamic(light: hex(0x0E9F74), dark: hex(0x6EF0C8))
    static let lilac = dynamic(light: hex(0x7D4FD8), dark: hex(0xC9A7FF))
    static let amber = dynamic(light: hex(0xB4710A), dark: hex(0xF5B547))
    static let cyan = dynamic(light: hex(0x0A84A8), dark: hex(0x4FD1E8))
    static let rose = dynamic(light: hex(0xC0306A), dark: hex(0xFF7AB0))
    static let danger = dynamic(light: hex(0xD12F35), dark: hex(0xF2555A))
    static let ok = dynamic(light: hex(0x1E8E4E), dark: hex(0x3FCF8E))

    /// Series colours, in order, for models and tools in charts.
    static let series: [Color] = [cobalt, mint, lilac, amber, cyan, rose]
    static func series(_ i: Int) -> Color { series[((i % series.count) + series.count) % series.count] }

    // MARK: shape and type

    enum Radius { static let card: CGFloat = 22; static let inner: CGFloat = 14; static let control: CGFloat = 10 }
    enum Space { static let xs: CGFloat = 4; static let s: CGFloat = 8; static let m: CGFloat = 12; static let l: CGFloat = 16; static let xl: CGFloat = 24 }

    /// Big numbers: SF Mono, semibold, slightly tight. Easy to read, still instrument-like.
    static func number(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .monospaced) }

    // MARK: motion

    static let quick = Animation.snappy(duration: 0.22)
    static let settle = Animation.smooth(duration: 0.45)
}

// MARK: - surfaces

extension View {
    /// A Spectral card: solid surface, a hairline, and a soft top highlight (the "little glassy").
    func spectralCard(padding: CGFloat = Spectral.Space.l, radius: CGFloat = Spectral.Radius.card) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Spectral.surface)
                    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(LinearGradient(colors: [.white.opacity(0.05), .clear], startPoint: .top, endPoint: .center)))
            }
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Spectral.hairline))
    }
}

/// The app's appearance setting: follow the Mac, or force light or dark.
struct AppearanceModifier: ViewModifier {
    @AppStorage("appearance") private var appearance = "system"
    func body(content: Content) -> some View {
        content.preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
    }
}

/// A row of toggle chips (models, tools), each with its series colour.
struct FilterChips: View {
    let items: [String]
    @Binding var hidden: Set<String>
    var colorFor: (String) -> Color

    var body: some View {
        FlowRow(spacing: 6) {
            ForEach(items, id: \.self) { item in
                let on = !hidden.contains(item)
                Button {
                    withAnimation(Spectral.quick) { if on { hidden.insert(item) } else { hidden.remove(item) } }
                } label: {
                    HStack(spacing: 6) {
                        HalftoneSwatch(color: colorFor(item)).opacity(on ? 1 : 0.3)
                        Text(item).lineLimit(1)
                    }
                    .font(.callout)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(on ? Spectral.inset : .clear))
                    .overlay(Capsule().strokeBorder(Spectral.hairline))
                    .foregroundStyle(on ? Spectral.ink : Spectral.inkTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityHint(on ? "Shown. Click to hide." : "Hidden. Click to show.")
            }
        }
    }
}

/// A 3×3 dot swatch: how a series looks in a halftone chart.
struct HalftoneSwatch: View {
    let color: Color
    var body: some View {
        Canvas { ctx, _ in
            for x in 0..<3 { for y in 0..<3 { ctx.fill(Path(CGRect(x: Double(x) * 4, y: Double(y) * 4, width: 2.6, height: 2.6)), with: .color(color)) } }
        }
        .frame(width: 11, height: 11)
        .accessibilityHidden(true)
    }
}

/// Lays children out in rows, wrapping as needed.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { y += row + spacing; x = 0; row = 0 }
            x += size.width + spacing; row = max(row, size.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing; row = max(row, size.height)
        }
    }
}

/// One stat in a row of stats: a label over a big number.
struct StatColumn: View {
    let label: String
    let value: String
    var unit: String? = nil
    var color: Color = Spectral.ink
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.callout).foregroundStyle(Spectral.inkSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(Spectral.number(26)).foregroundStyle(color).contentTransition(.numericText())
                if let unit { Text(unit).font(.callout).foregroundStyle(Spectral.inkSecondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
