import AppKit
import SwiftUI

/// Spectral: Ghost State's design language. Dark first (deep graphite, halftone dots, glow, a little
/// glass), with a light variant ("Spectral Day") that follows the Mac's appearance. Every colour,
/// radius and motion value the screens use comes from here.
enum Spectral {
    /// Where a page's content starts from the left: lines up with the page title.
    static let pageInset: CGFloat = 20
    /// The widest a page of cards and text grows (Overview, Connect, Activity). It stays against the
    /// left edge, under the page title; tables (Models, Discover) use the whole window instead (UI-02).
    static let readableWidth: CGFloat = 1200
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
    static let series: [Color] = [cobalt, mint, lilac, amber, cyan, rose,
                                  dynamic(light: hex(0xD9572B), dark: hex(0xFF8A5C)), dynamic(light: hex(0x6B8A12), dark: hex(0xB4D44A)),
                                  dynamic(light: hex(0x85573A), dark: hex(0xC99A78)), dynamic(light: hex(0x5B6675), dark: hex(0xA3AFBF))]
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
    /// For a pane that scrolls up to the window's top edge: a strip in the page's own colour behind the
    /// title and toolbar buttons, so scrolled content disappears under it instead of showing through
    /// the text. The toolbar has no background of its own, and at rest the strip looks like the page.
    func solidHeader() -> some View {
        overlay(alignment: .top) {
            Color.clear.frame(height: 0)
                .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea(.container, edges: .top))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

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
    /// What a chip says in place of its item, and a figure after it.
    var name: (String) -> String = { $0 }
    var figure: (String) -> String = { _ in "" }

    var body: some View {
        FlowRow(spacing: 6) {
            ForEach(items, id: \.self) { item in
                let on = !hidden.contains(item)
                Button {
                    withAnimation(Spectral.quick) { if on { hidden.insert(item) } else { hidden.remove(item) } }
                } label: {
                    HStack(spacing: 6) {
                        HalftoneSwatch(color: colorFor(item)).opacity(on ? 1 : 0.3)
                        Text(name(item)).lineLimit(1)
                        if !figure(item).isEmpty { Text(figure(item)).fontWeight(.semibold).monospacedDigit() }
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

/// A 3×3 dot swatch: how a series looks in a halftone chart. Sparse: every other dot.
struct HalftoneSwatch: View {
    let color: Color
    var sparse = false
    var body: some View {
        Canvas { ctx, _ in
            for x in 0..<3 { for y in 0..<3 where !sparse || (x + y) % 2 == 0 {
                ctx.fill(Path(CGRect(x: Double(x) * 4, y: Double(y) * 4, width: 2.6, height: 2.6)), with: .color(color))
            } }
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

// MARK: icon actions

/// One look for every start, stop, pause, resume and cancel: a round icon button that fills with its
/// colour on hover. The title is its tooltip and what VoiceOver reads.
struct IconAction: View {
    let title: String
    let systemImage: String
    var tint: Color = Spectral.cobalt
    var size: CGFloat = 28
    let action: () -> Void

    init(_ title: String, systemImage: String, tint: Color = Spectral.cobalt, size: CGFloat = 28, action: @escaping () -> Void) {
        self.title = title; self.systemImage = systemImage; self.tint = tint; self.size = size; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: size * 0.4, weight: .bold))
        }
        .buttonStyle(IconActionStyle(tint: tint, size: size))
        .help(title)
        .accessibilityLabel(title)
    }
}

struct IconActionStyle: ButtonStyle {
    var tint: Color
    var size: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        IconActionBody(configuration: configuration, tint: tint, size: size)
    }
}

private struct IconActionBody: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color
    let size: CGFloat
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let on = hovering && enabled
        configuration.label
            .foregroundStyle(on ? Color.white : tint)
            .frame(width: size, height: size)
            .background(Circle().fill(on ? tint : tint.opacity(0.14)))
            .overlay(Circle().strokeBorder(tint.opacity(on ? 0 : 0.25)))
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .animation(Spectral.quick, value: on)
            .animation(Spectral.quick, value: configuration.isPressed)
    }
}

// MARK: choices and halftone marks

/// A small set of exclusive choices (a time range, say) as capsules on an inset track; the chosen one
/// is filled with ink. Replaces the system segmented control so it matches the rest of Spectral.
struct SegmentChips<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let on = option.0 == selection
                Button { withAnimation(Spectral.quick) { selection = option.0 } } label: {
                    Text(option.1).font(.callout.weight(on ? .semibold : .regular)).lineLimit(1)
                        .padding(.horizontal, 11).padding(.vertical, 4)
                        .foregroundStyle(on ? Spectral.surface : Spectral.inkSecondary)
                        .background {
                            if on { Capsule().fill(Spectral.ink).matchedGeometryEffect(id: "chip", in: ns) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Spectral.inset))
        .overlay(Capsule().strokeBorder(Spectral.hairline))
        .fixedSize()
    }
}

/// Exclusive choices that wrap onto more lines when there are many (tools, say).
struct ChoiceChips: View {
    let options: [(String, String)]
    @Binding var selection: String
    var body: some View {
        FlowRow(spacing: 6) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let on = option.0 == selection
                Button { withAnimation(Spectral.quick) { selection = option.0 } } label: {
                    Text(option.1).font(.callout.weight(on ? .semibold : .regular)).lineLimit(1)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .foregroundStyle(on ? Spectral.surface : Spectral.inkSecondary)
                        .background(Capsule().fill(on ? Spectral.ink : Spectral.inset))
                        .overlay(Capsule().strokeBorder(on ? .clear : Spectral.hairline))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
    }
}

/// A bar made of dots: each segment a run of coloured dot columns over a faint dot floor, which is
/// what is left (free memory, say). Where two parts meet they dither into each other over a few
/// columns instead of meeting at a hard edge. A sparse segment draws every other dot: the same thing
/// as its neighbour, thinner (compressed memory next to app memory, say).
struct HalftoneBar: View {
    struct Segment: Hashable {
        var fraction: Double; var color: Color; var sparse = false
        init(fraction: Double, color: Color, sparse: Bool = false) { self.fraction = fraction; self.color = color; self.sparse = sparse }
    }
    let segments: [Segment]
    var height: CGFloat = 14

    var body: some View {
        Canvas { ctx, size in HalftoneBar.draw(ctx, size: size, segments: segments) }
            .frame(height: height)
            .animation(Spectral.settle, value: segments)
    }

    static func draw(_ ctx: GraphicsContext, size: CGSize, segments: [Segment]) {
        let step: CGFloat = 4, dot: CGFloat = 2.6
        let rows = max(1, Int((size.height + step - dot) / step))
        let columns = Int(size.width / step)
        var floor = Path()
        for c in 0..<columns { for r in 0..<rows { floor.addRect(CGRect(x: CGFloat(c) * step, y: CGFloat(r) * step, width: dot, height: dot)) } }
        ctx.fill(floor, with: .color(Spectral.inkTertiary.opacity(0.22)))
        guard columns > 0 else { return }
        // Which segment owns each column (-1: the floor).
        var owner = Array(repeating: -1, count: columns)
        var start = 0
        for (i, s) in segments.enumerated() {
            let count = Int((Double(columns) * min(1, max(0, s.fraction))).rounded())
            guard count > 0 else { continue }
            let end = min(columns, start + count)
            for c in start..<end { owner[c] = i }
            let x0 = CGFloat(start) * step - 1, w = CGFloat(end - start) * step - 1
            ctx.fill(Path(roundedRect: CGRect(x: x0, y: -1, width: w, height: CGFloat(rows) * step), cornerRadius: 3), with: .color(s.color.opacity(0.12)))
            start = end
        }
        // Each dot's owner, dithered across a few columns either side of every boundary.
        let bayer: [[Double]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
        let band = 4
        var cell = Array(repeating: owner, count: rows)
        for e in 1..<columns where owner[e] != owner[e - 1] {
            let a = owner[e - 1], b = owner[e]
            for c in max(0, e - band / 2)..<min(columns, e + band / 2) {
                let t = (Double(c - (e - band / 2)) + 0.5) / Double(band)
                for r in 0..<rows { cell[r][c] = bayer[r % 4][c % 4] / 16 >= t ? a : b }
            }
        }
        var paths = Array(repeating: Path(), count: segments.count)
        for r in 0..<rows {
            for c in 0..<columns {
                let o = cell[r][c]
                guard o >= 0 else { continue }
                if segments[o].sparse, (c + r) % 2 == 1 { continue }
                paths[o].addRect(CGRect(x: CGFloat(c) * step, y: CGFloat(r) * step, width: dot, height: dot))
            }
        }
        for (i, s) in segments.enumerated() { ctx.fill(paths[i], with: .color(s.color)) }
    }
}

/// Recent values as halftone columns under one glowing stepped line (the Tokens chart in miniature).
struct HalftoneSpark: View {
    let values: [Double]
    let maxValue: Double
    var color: Color = Spectral.mint

    var body: some View {
        Canvas { ctx, size in HalftoneSpark.draw(ctx, size: size, values: values, maxValue: maxValue, color: color) }
            .accessibilityHidden(true)
    }

    static func draw(_ ctx: GraphicsContext, size: CGSize, values: [Double], maxValue: Double, color: Color) {
        guard values.count > 1, maxValue > 0 else { return }
        let step: CGFloat = 4, dot: CGFloat = 2.2
        let columns = max(1, Int(size.width / step))
        var dots = Path(), line = Path()
        for c in 0..<columns {
            let i = min(values.count - 1, Int(Double(c) / Double(columns) * Double(values.count)))
            let h = size.height * CGFloat(min(1, max(0, values[i] / maxValue)))
            let x = CGFloat(c) * step, top = size.height - h
            var y = size.height - step
            while y >= top - 0.5 { dots.addRect(CGRect(x: x, y: y, width: dot, height: dot)); y -= step }
            if c == 0 { line.move(to: CGPoint(x: x, y: top)) } else { line.addLine(to: CGPoint(x: x, y: top)) }
            line.addLine(to: CGPoint(x: x + step, y: top))
        }
        ctx.fill(dots, with: .color(color.opacity(0.55)))
        var glow = ctx
        glow.addFilter(.shadow(color: color.opacity(0.7), radius: 4))
        glow.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
    }
}

/// A legend entry: dot swatch, name, value.
struct LegendItem: View {
    let name: String
    let value: String
    let color: Color
    var sparse = false
    /// What the figure means, shown on hover: the screen itself keeps to names and figures.
    var info: String? = nil
    /// Fills its column, with the figure at the right edge, so a grid of them lines up.
    var spread = false
    @State private var hovering = false
    var body: some View {
        HStack(spacing: 6) {
            HalftoneSwatch(color: color, sparse: sparse)
            Text(name).foregroundStyle(Spectral.inkSecondary).lineLimit(1)
            if spread { Spacer(minLength: 4) }
            if !value.isEmpty { Text(value).monospacedDigit().foregroundStyle(Spectral.ink).fixedSize() }
        }
        .font(.caption)
        // A faint highlight says there is more to read here, without moving anything.
        .background { if hovering, info != nil { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Spectral.inset).padding(.horizontal, -5).padding(.vertical, -3) } }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(info ?? "")
        .accessibilityElement(children: .combine)
    }
}

// MARK: dropdowns

/// A pop-up choice: one plain button showing the current choice (so its whole surface takes the
/// click), opening the Mac's own pop-up menu right over it, with the current choice ticked. The
/// system pop-up and a SwiftUI Menu with a custom label only answer on their text and arrow in
/// some layouts, and a SwiftUI popover can attach to the wrong row in a grid.
struct Dropdown<T: Hashable>: View {
    struct Option {
        var value: T; var title: String; var dividerAfter = false
        /// An SF Symbol and its colour shown before the title in the menu (a model's fit, for example).
        var symbol: String? = nil
        var tint: NSColor? = nil
    }
    let options: [Option]
    @Binding var selection: T
    var placeholder = "Choose…"
    var compact = false
    @State private var hovering = false
    @State private var anchor = MenuAnchor()

    init(_ options: [Option], selection: Binding<T>, placeholder: String = "Choose…", compact: Bool = false) {
        self.options = options; _selection = selection; self.placeholder = placeholder; self.compact = compact
    }
    /// Plain (value, title) pairs.
    init(_ pairs: [(T, String)], selection: Binding<T>, placeholder: String = "Choose…", compact: Bool = false) {
        self.init(pairs.map { Option(value: $0.0, title: $0.1) }, selection: selection, placeholder: placeholder, compact: compact)
    }

    var body: some View {
        let current = options.first { $0.value == selection }?.title
        Button { showMenu() } label: {
            HStack(spacing: 8) {
                Text(current ?? placeholder).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(current == nil ? Spectral.inkTertiary : Spectral.ink)
                if !compact { Spacer(minLength: 4) }
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Spectral.inkSecondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(maxWidth: compact ? nil : .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous)
                .fill(hovering ? Spectral.hairline : Spectral.inset))
            .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous).strokeBorder(Spectral.hairline))
            .contentShape(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous))
            .background(MenuAnchorView(anchor: anchor))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .fixedSize(horizontal: compact, vertical: true)
        .accessibilityValue(current ?? placeholder)
        .accessibilityAddTraits(.isButton)
    }

    private func showMenu() {
        guard let view = anchor.view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let handler = MenuHandler()
        var chosen: NSMenuItem?
        for (i, o) in options.enumerated() {
            let item = NSMenuItem(title: o.title, action: #selector(MenuHandler.pick(_:)), keyEquivalent: "")
            item.target = handler
            item.tag = i
            item.state = o.value == selection ? .on : .off
            if let name = o.symbol, let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
                let config = NSImage.SymbolConfiguration(hierarchicalColor: o.tint ?? .secondaryLabelColor)
                item.image = image.withSymbolConfiguration(config)
            }
            if o.value == selection { chosen = item }
            menu.addItem(item)
            if o.dividerAfter { menu.addItem(.separator()) }
        }
        menu.minimumWidth = view.bounds.width
        // Like the system pop-up: the current choice sits over the button.
        menu.popUp(positioning: chosen, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height - 3 : 3), in: view)
        if let i = handler.picked, options.indices.contains(i) { selection = options[i].value }
    }
}

/// Where a dropdown's menu opens: the button's own AppKit view.
final class MenuAnchor { weak var view: NSView? }

private struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor
    func makeNSView(context: Context) -> NSView { let v = PassThroughView(); anchor.view = v; return v }
    func updateNSView(_ nsView: NSView, context: Context) { anchor.view = nsView }
}

/// Takes no clicks: they go to the button above it.
private final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class MenuHandler: NSObject {
    var picked: Int?
    @objc func pick(_ sender: NSMenuItem) { picked = sender.tag }
}

/// A dropdown with its label on the left, as in a form.
struct LabeledDropdown<T: Hashable>: View {
    let title: String
    let options: [Dropdown<T>.Option]
    @Binding var selection: T
    var compact = false
    init(_ title: String, _ options: [(T, String)], selection: Binding<T>, compact: Bool = false) {
        self.compact = compact; self.title = title; self.options = options.map { .init(value: $0.0, title: $0.1) }; _selection = selection
    }
    var body: some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(Spectral.inkSecondary).fixedSize()
            Dropdown(options, selection: $selection, compact: compact)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }
}

// MARK: search field

/// The page's own search box (Models, Activity), styled like Discover's: inside the page rather
/// than the window's toolbar, where the sidebar's edge ran through it.
struct SearchField: View {
    @Binding var text: String
    var prompt = "Search"
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Spectral.inkTertiary)
            TextField(prompt, text: $text).textFieldStyle(.plain).focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Spectral.inkTertiary).help("Clear the search")
            }
        }
        .font(.callout)
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous)
            .strokeBorder(focused ? Spectral.cobalt.opacity(0.6) : Spectral.hairline))
        .onExitCommand { text = ""; focused = false }
        // ⌘F: into the search box.
        .background(Button("") { focused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true))
    }
}

// MARK: menu button

/// One line of a `MenuButton`'s menu.
enum MenuEntry {
    case header(String)
    case item(String, checked: Bool = false, action: () -> Void)
    case submenu(String, [MenuEntry])
    case divider
}

/// A button, styled like `Dropdown`, that opens a Mac menu of sections, ticked options and
/// sub-menus (Discover's Filters). Each choice closes the menu, like any Mac menu.
struct MenuButton: View {
    let title: String
    var systemImage: String?
    /// A small count beside the title (filters that are on).
    var badge = 0
    let entries: () -> [MenuEntry]
    @State private var hovering = false
    @State private var anchor = MenuAnchor()

    var body: some View {
        Button { show() } label: {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage).imageScale(.small) }
                Text(title)
                if badge > 0 {
                    Text("\(badge)").font(.caption2.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(Spectral.cobalt))
                }
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Spectral.inkSecondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous)
                .fill(hovering ? Spectral.hairline : Spectral.inset))
            .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous).strokeBorder(Spectral.hairline))
            .contentShape(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous))
            .background(MenuAnchorView(anchor: anchor))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .fixedSize()
        .accessibilityLabel(badge > 0 ? "\(title), \(badge) on" : title)
    }

    private func show() {
        guard let view = anchor.view else { return }
        let handler = MenuActions()
        let menu = Self.build(entries(), handler: handler)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4), in: view)
        handler.run()
    }

    private static func build(_ entries: [MenuEntry], handler: MenuActions) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for e in entries {
            switch e {
            case .header(let t): menu.addItem(NSMenuItem.sectionHeader(title: t))
            case .divider: menu.addItem(.separator())
            case .item(let t, let checked, let action):
                let item = NSMenuItem(title: t, action: #selector(MenuActions.pick(_:)), keyEquivalent: "")
                item.target = handler
                item.tag = handler.add(action)
                item.state = checked ? .on : .off
                menu.addItem(item)
            case .submenu(let t, let children):
                let item = NSMenuItem(title: t, action: nil, keyEquivalent: "")
                item.submenu = build(children, handler: handler)
                menu.addItem(item)
            }
        }
        return menu
    }
}

/// Keeps a menu's actions until the menu closes, then runs the one chosen.
private final class MenuActions: NSObject {
    private var actions: [() -> Void] = []
    private var picked: Int?
    func add(_ a: @escaping () -> Void) -> Int { actions.append(a); return actions.count - 1 }
    @objc func pick(_ sender: NSMenuItem) { picked = sender.tag }
    func run() { if let i = picked, actions.indices.contains(i) { actions[i]() } }
}
