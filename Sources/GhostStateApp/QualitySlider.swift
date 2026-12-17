import SwiftUI

/// Faster ↔ Smarter: picks one of a model's quantizations on a pixel track. Dots thicken toward
/// "Smarter" up to the thumb (a small glowing ghost); each stop is a real download, and the
/// recommended one is marked. Works with the keyboard and VoiceOver (adjustable).
struct QualitySlider: View {
    let stops: [String]
    @Binding var selection: Int
    var recommended: Int?
    /// Colour of each stop's tick: whether it fits.
    var tint: (Int) -> Color = { _ in Spectral.inkTertiary }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragging = false
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Faster"); Spacer(); Text("Smarter")
            }
            .font(.callout).foregroundStyle(Spectral.inkSecondary)
            GeometryReader { geo in
                // Twinkles only while the pointer is on it or it is being dragged; otherwise one still frame.
                TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion || !(hovering || dragging) || !Motion.shared.lively)) { ctx in
                    Canvas { g, size in draw(g, size: size, t: ctx.date.timeIntervalSinceReferenceDate) }
                }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in dragging = true; pick(x: v.location.x, width: geo.size.width) }
                    .onEnded { _ in dragging = false })
            }
            .frame(height: 52)
            .animation(Spectral.quick, value: selection)
        }
        .accessibilityElement()
        .accessibilityLabel("Quantization, from faster to smarter")
        .accessibilityValue(stops.indices.contains(selection) ? stops[selection] + (selection == recommended ? ", recommended" : "") : "")
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: selection = min(stops.count - 1, selection + 1)
            case .decrement: selection = max(0, selection - 1)
            @unknown default: break
            }
        }
        .focusable()
        .onKeyPress(.leftArrow) { selection = max(0, selection - 1); return .handled }
        .onKeyPress(.rightArrow) { selection = min(stops.count - 1, selection + 1); return .handled }
    }

    private func x(_ i: Int, width: CGFloat) -> CGFloat {
        stops.count < 2 ? width / 2 : 16 + CGFloat(i) / CGFloat(stops.count - 1) * (width - 32)
    }

    private func pick(x px: CGFloat, width: CGFloat) {
        guard stops.count > 1 else { return }
        let i = Int(((px - 16) / (width - 32) * CGFloat(stops.count - 1)).rounded())
        let clamped = min(stops.count - 1, max(0, i))
        if clamped != selection { selection = clamped }
    }

    private func draw(_ g: GraphicsContext, size: CGSize, t: Double) {
        let cy: CGFloat = 20, tx = x(selection, width: size.width)
        // Track: a rounded field of 2.6 px dots, denser toward the thumb, faint beyond it.
        let track = Path(roundedRect: CGRect(x: 0, y: cy - 13, width: size.width, height: 26), cornerRadius: 9)
        g.fill(track, with: .color(Spectral.inset))
        var lit = Path(), dim = Path()
        var px: CGFloat = 2
        while px < size.width {
            var py = cy - 11
            while py < cy + 11 {
                let h = sin(px * 12.9898 + py * 78.233) * 43758.5453
                let r = h - h.rounded(.down)
                let near = max(0, 1 - abs(px - tx) / 70)
                if px < tx {
                    let density = 0.25 + 0.65 * Double(px / max(tx, 1))
                    let twinkle = reduceMotion ? 1 : 0.6 + 0.4 * sin(t * 3 + r * 20)
                    if r < density + near * 0.4, twinkle > 0.35 { lit.addRect(CGRect(x: px, y: py, width: 2.6, height: 2.6)) }
                } else if r < 0.08 {
                    dim.addRect(CGRect(x: px, y: py, width: 2.6, height: 2.6))
                }
                py += 4
            }
            px += 4
        }
        var clipped = g
        clipped.clip(to: track)
        clipped.fill(dim, with: .color(Spectral.inkTertiary.opacity(0.35)))
        clipped.fill(lit, with: .linearGradient(Gradient(colors: [Spectral.cobalt, Spectral.lilac]),
                                                startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
        // Stops: a tick under each quantization, coloured by fit; the recommended one taller, in mint.
        for i in stops.indices {
            let sx = x(i, width: size.width)
            let rec = i == recommended
            g.fill(Path(CGRect(x: sx - 0.75, y: cy + 16, width: 1.5, height: rec ? 8 : 5)), with: .color(rec ? Spectral.mint : tint(i)))
        }
        // The ghost thumb: a glowing orb with two eyes.
        var glow = g
        glow.addFilter(.blur(radius: dragging ? 9 : 6))
        glow.fill(Path(ellipseIn: CGRect(x: tx - 16, y: cy - 16, width: 32, height: 32)), with: .color(Spectral.lilac.opacity(0.55)))
        g.fill(Path(ellipseIn: CGRect(x: tx - 12, y: cy - 12, width: 24, height: 24)),
               with: .radialGradient(Gradient(colors: [.white, Color(red: 0.62, green: 0.71, blue: 1)]),
                                     center: CGPoint(x: tx - 3, y: cy - 4), startRadius: 1, endRadius: 14))
        let blink = reduceMotion ? 1 : (sin(t * 0.9) > 0.985 ? 0.2 : 1)
        for ex in [tx - 3.5, tx + 3.5] {
            g.fill(Path(ellipseIn: CGRect(x: ex - 1.5, y: cy - 2.5, width: 3, height: 3 * blink)), with: .color(Color(red: 0.08, green: 0.08, blue: 0.16)))
        }
    }
}
