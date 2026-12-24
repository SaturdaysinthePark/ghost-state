import GhostCore
import SwiftUI

// The Spectral "moments": small animated pieces for the times something is happening. Each one
// is drawn with Canvas, keeps still under Reduce Motion, and says what it shows to VoiceOver.

/// A progress bar of pixels: filled cells in mint, a dissolving leading edge, faint cells beyond.
struct PixelProgress: View {
    var value: Double
    var color: Color = Spectral.mint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 12, paused: reduceMotion || !Motion.shared.visible)) { ctx in
            Canvas { g, size in
                draw(g, size: size, t: ctx.date.timeIntervalSinceReferenceDate)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(value * 100)) percent")
    }

    // Kept out of `body`, with explicit types, so older compilers type-check it quickly.
    private func draw(_ g: GraphicsContext, size: CGSize, t: Double) {
        let cell: CGFloat = 3, step: CGFloat = 4
        let cols: Int = Int(size.width / step)
        let rows: Int = max(1, Int(size.height / step))
        let edge: Double = Double(cols) * min(1, max(0, value))
        let frame: Double = reduceMotion ? 0 : floor(t * 8)
        var on = Path(), off = Path()
        for c in 0..<cols {
            for r in 0..<rows {
                let rect = CGRect(x: CGFloat(c) * step, y: CGFloat(r) * step, width: cell, height: cell)
                let d: Double = Double(c) - edge
                let h: Double = sin(Double(c) * 12.9898 + Double(r) * 78.233 + frame) * 43758.5453
                let noise: Double = h - floor(h)
                let lit: Bool = d < -3 || (d < 3 && noise < 0.5 - d / 6)
                if lit { on.addRect(rect) } else { off.addRect(rect) }
            }
        }
        g.fill(off, with: .color(Spectral.inkTertiary.opacity(0.18)))
        g.fill(on, with: .color(color))
    }
}

/// Hold to confirm: a button that fills with red pixels while held (1.5 s), drains when let go,
/// and acts when full. For moving models to the Trash. Click-and-hold or press and hold Return.
struct HoldToConfirmButton: View {
    let title: String
    var systemImage: String = "trash"
    var duration: Double = 1.5
    let action: () -> Void
    @State private var progress: Double = 0
    @State private var holding = false
    @State private var timer: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            PixelProgress(value: progress, color: Spectral.danger.opacity(0.85))
                .opacity(progress > 0 ? 1 : 0)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                Text(progress > 0 ? String(format: "Hold… %.1f s", max(0, duration * (1 - progress))) : title)
                    .monospacedDigit()
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(progress > 0 ? Spectral.ink : Spectral.danger)
        }
        .frame(minWidth: 170, minHeight: 30)
        .padding(.horizontal, 10)
        .background(Spectral.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Spectral.danger.opacity(0.45)))
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: duration, maximumDistance: 30) {
            finish()
        } onPressingChanged: { pressing in
            pressing ? begin() : release()
        }
        .help("Press and hold to move to the Trash")
        // Keyboard: hold Space while it has focus, as you would hold the mouse button.
        .focusable()
        .onKeyPress(.space, phases: [.down, .up]) { press in
            press.phase == .down ? begin() : release()
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityHint("Moves the files to the Trash")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }   // VoiceOver: one activation is enough
    }

    private func begin() {
        holding = true
        timer?.cancel()
        let start = Date().addingTimeInterval(-progress * duration)
        timer = Task { @MainActor in
            while holding, !Task.isCancelled {
                progress = min(1, Date().timeIntervalSince(start) / duration)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func release() {
        holding = false
        timer?.cancel()
        guard progress < 1 else { return }
        if reduceMotion { progress = 0; return }
        timer = Task { @MainActor in
            while progress > 0, !Task.isCancelled {
                progress = max(0, progress - 0.06)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func finish() {
        holding = false
        timer?.cancel()
        progress = 1
        action()
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(400)); progress = 0 }
    }
}

/// Something that moves all the time, drawn by a plain view on its own timer. As a SwiftUI `Canvas`, every frame had
/// the whole page it sits on laid out again, which cost far more than the drawing. It takes no clicks.
struct MovingDrawing: NSViewRepresentable {
    /// Frames a second; 0 holds still.
    var rate: Double
    /// Draws at a time in seconds, from the top left.
    let draw: (CGContext, CGSize, Double) -> Void

    final class Surface: NSView {
        var drawing: ((CGContext, CGSize, Double) -> Void)?
        var rate = 0.0 { didSet { if rate != oldValue { restart() } } }
        private var timer: Timer?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            guard let g = NSGraphicsContext.current?.cgContext else { return }
            drawing?(g, bounds.size, Date().timeIntervalSinceReferenceDate)
        }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); restart() }

        private func restart() {
            timer?.invalidate()
            timer = nil
            guard rate > 0, window != nil else { return }
            let t = Timer(timeInterval: 1 / rate, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            }
            t.tolerance = 0.1 / rate
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    func makeNSView(context: Context) -> Surface {
        let v = Surface()
        v.wantsLayer = true
        v.layerContentsRedrawPolicy = .onSetNeedsDisplay
        return v
    }
    func updateNSView(_ v: Surface, context: Context) {
        v.drawing = draw
        v.rate = rate
        v.needsDisplay = true
    }
    static func dismantleNSView(_ v: Surface, coordinator: ()) { v.rate = 0 }
}

private extension CGContext {
    func fill(_ path: Path, _ color: Color) {
        addPath(path.cgPath)
        setFillColor(NSColor(color).cgColor)
        fillPath()
    }
}

struct ParticleBorder: ViewModifier {
    var radius: CGFloat = Spectral.Radius.card
    var colors: [Color] = [Spectral.mint, Spectral.cobalt, Spectral.lilac, Spectral.cyan]
    var active: Bool = true
    /// Off, the points are there but hold still: a model that is loaded but idle has nothing to show moving.
    var moving: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            if active {
                MovingDrawing(rate: reduceMotion || !moving || !Motion.shared.lively ? 0 : 15) { g, size, t in
                    draw(g, size: size, t: reduceMotion ? 0 : t)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

extension ParticleBorder {
    func draw(_ g: CGContext, size: CGSize, t: Double) {
        let ring = PerimeterCache.points(size: size, radius: radius)
        let n: Int = max(1, ring.count / 4)
        guard ring.count > 1 else { return }
        // Gathered into one path for each colour and brightness: filling some 800 dots one by one, with a blur over
        // them, took most of the time Overview used.
        let levels = 5
        var dots = Array(repeating: Path(), count: colors.count * levels), glow = Array(repeating: Path(), count: colors.count)
        for k in 0..<n {
            let f: Double = (Double(k) / Double(n) + t * 0.025).truncatingRemainder(dividingBy: 1)
            let p: CGPoint = ring[min(ring.count - 1, Int(f * Double(ring.count)))]
            let wave: Double = 0.5 + 0.5 * sin(Double(k) * 0.35 - t * 2.2)
            let c = (k * colors.count * 3 / n) % colors.count
            let r: CGFloat = 0.8 + 0.7 * CGFloat(wave)
            dots[c * levels + min(levels - 1, Int(wave * Double(levels)))].addRect(CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            if wave > 0.8 { glow[c].addEllipse(in: CGRect(x: p.x - 3.2, y: p.y - 3.2, width: 6.4, height: 6.4)) }
        }
        for c in colors.indices {
            g.fill(glow[c], (colors[c].opacity(0.16)))
            for l in 0..<levels { g.fill(dots[c * levels + l], (colors[c].opacity(0.3 + 0.7 * (Double(l) + 0.5) / Double(levels)))) }
        }
    }
}

/// Points spaced evenly along a rounded rectangle's outline, worked out once per size. (Finding
/// each point by trimming the path every frame cost more the bigger the card.)
enum PerimeterCache {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: [CGPoint]] = [:]

    static func points(size: CGSize, radius: CGFloat) -> [CGPoint] {
        let key = "\(Int(size.width))x\(Int(size.height))r\(Int(radius))"
        if let hit = lock.withLock({ cache[key] }) { return hit }
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
        let path = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
        let count = max(8, Int(2 * (rect.width + rect.height) / 1.75))   // a point every ~1.75 pt
        var out: [CGPoint] = []
        out.reserveCapacity(count)
        // Walk the flattened outline once, dropping a point at each equal step of length.
        var segs: [(CGPoint, CGPoint)] = []
        var start = CGPoint.zero, last = CGPoint.zero
        path.forEach { e in
            switch e {
            case .move(let p): start = p; last = p
            case .line(let p): segs.append((last, p)); last = p
            case .quadCurve(let p, let c):
                var prev = last
                for i in 1...8 { let s = CGFloat(i) / 8; let q = quad(last, c, p, s); segs.append((prev, q)); prev = q }
                last = p
            case .curve(let p, let c1, let c2):
                let a = last
                var prev = a
                for i in 1...12 { let s = CGFloat(i) / 12; let q = cubic(a, c1, c2, p, s); segs.append((prev, q)); prev = q }
                last = p
            case .closeSubpath: segs.append((last, start)); last = start
            }
        }
        let total = segs.reduce(CGFloat(0)) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        guard total > 0 else { return [] }
        let step = total / CGFloat(count)
        var want: CGFloat = 0, walked: CGFloat = 0
        for (a, b) in segs {
            let len = hypot(b.x - a.x, b.y - a.y)
            while want <= walked + len, out.count < count, len > 0 {
                let s = (want - walked) / len
                out.append(CGPoint(x: a.x + (b.x - a.x) * s, y: a.y + (b.y - a.y) * s))
                want += step
            }
            walked += len
        }
        lock.withLock {
            if cache.count > 64 { cache.removeAll() }
            cache[key] = out
        }
        return out
    }

    private static func quad(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
    }
    private static func cubic(_ a: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let x = u * u * u * a.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * b.x
        let y = u * u * u * a.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * b.y
        return CGPoint(x: x, y: y)
    }
}

extension View {
    func particleBorder(radius: CGFloat = Spectral.Radius.card, active: Bool = true, moving: Bool = true) -> some View {
        modifier(ParticleBorder(radius: radius, active: active, moving: moving))
    }
}

/// The ghost: a sphere of points that shows what the model is doing. Idle, it breathes; starting,
/// points gather; generating, it turns faster and sheds a little vapour.
struct GhostOrb: View {
    enum Mode: Equatable { case idle, loading(Double), generating, stopped }
    var mode: Mode
    var accent: Color = Spectral.lilac
    var size: CGFloat = 120
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Fewer points on a small ghost, where 520 of them run together anyway.
    private static let points = sphere(520), few = sphere(150)
    private static func sphere(_ n: Int) -> [(Double, Double, Double)] {
        let g = Double.pi * (3 - 5.0.squareRoot())
        return (0..<n).map { i in
            let y = 1 - (Double(i) / Double(n - 1)) * 2, r = (1 - y * y).squareRoot(), th = g * Double(i)
            return (cos(th) * r, y, sin(th) * r)
        }
    }

    var body: some View {
        // Generating: smooth while it can be seen. Idle: a slow breath, only while Ghost State is in front.
        MovingDrawing(rate: orbPaused ? 0 : mode == .idle || size < 40 ? 10 : 24) { g, sz, t in
            draw(g, sz, t: reduceMotion ? 0 : t)
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    private var orbPaused: Bool {
        if reduceMotion || mode == .stopped { return true }
        if size < 40, mode == .idle { return true }   // the toolbar's: too small to see it breathe, and each frame has the toolbar laid out again
        let motion = Motion.shared
        return mode == .idle ? !motion.lively : !motion.visible
    }

    private var label: String {
        switch mode {
        case .idle: "Model loaded, idle"
        case .loading(let p): "Starting, \(Int(p * 100)) percent"
        case .generating: "Generating"
        case .stopped: "No model running"
        }
    }

    private func draw(_ g: CGContext, _ sz: CGSize, t: Double) {
        let cx = sz.width / 2, cy = sz.height / 2, R = min(sz.width, sz.height) * 0.36
        let speed: Double = mode == .generating ? 0.9 : 0.25
        let a = t * speed, tilt = 0.35
        let breathe = 1 + (mode == .idle ? 0.025 * sin(t * 1.4) : 0)
        var gather: Double = 1
        if case .loading(let p) = mode { gather = 0.25 + 0.75 * max(0, min(1, p)) }
        // Core glow.
        let glow = accent.opacity(mode == .stopped ? 0.08 : mode == .generating ? 0.45 : 0.28)
        let stops = [glow, glow.opacity(0.6), glow.opacity(0)].map { NSColor($0).cgColor } as CFArray
        if let fade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops, locations: [0, 0.5, 1]) {
            g.drawRadialGradient(fade, startCenter: CGPoint(x: cx, y: cy), startRadius: 0, endCenter: CGPoint(x: cx, y: cy), endRadius: R, options: [])
        }
        var near = Path(), far = Path()
        let sa = sin(a), ca = cos(a), st = sin(tilt), ct = cos(tilt)
        for (i, p) in (size < 40 ? Self.few : Self.points).enumerated() {
            // Rotate about Y, then tilt about X.
            let x1 = p.0 * ca + p.2 * sa, z1 = -p.0 * sa + p.2 * ca
            let y2 = p.1 * ct - z1 * st, z2 = p.1 * st + z1 * ct
            var scatter = 1.0
            if gather < 1 {
                let h = sin(Double(i) * 12.9898) * 43758.5453
                scatter = 1 + (1 - gather) * (0.6 + 1.2 * (h - floor(h)))
            }
            let px = cx + x1 * R * breathe * scatter, py = cy + y2 * R * breathe * scatter
            let depth = (z2 + 1) / 2
            let r = 0.5 + depth * 1.3 * (R / 50)
            let rect = CGRect(x: px - r / 2, y: py - r / 2, width: r, height: r)
            if depth > 0.45 { near.addEllipse(in: rect) } else { far.addEllipse(in: rect) }
        }
        let dim = mode == .stopped ? 0.35 : 1
        g.fill(far, (Spectral.ink.opacity(0.22 * dim)))
        g.fill(near, (accent.opacity(0.95 * dim)))
        // Vapour while generating: a few points drifting up off the top.
        if mode == .generating {
            for k in 0..<10 {
                let life = (t * 0.45 + Double(k) / 10).truncatingRemainder(dividingBy: 1)
                let h = sin(Double(k) * 91.7) * 43758.5453
                let off = (h - floor(h) - 0.5) * R * 1.2
                let px = cx + off + sin(t + Double(k)) * 3, py = cy - R * 0.95 - life * R * 0.9
                let r = 1.6 * (1 - life) + 0.3
                g.fill(Path(ellipseIn: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)), (accent.opacity((1 - life) * (1 - life) * 0.8)))
            }
        }
    }
}

/// Starting a model in stages: finished stages stack behind the current one, which shows a pixel
/// progress bar and the engine's latest log line.
struct StagedLoader: View {
    struct Stage: Identifiable, Equatable { var id: String { title }; var title: String; var done: Bool }
    var stages: [Stage]
    var progress: Double
    var detail: String
    var elapsed: Double

    var body: some View {
        let current = stages.first { !$0.done } ?? stages.last
        let finished = stages.filter(\.done)
        ZStack(alignment: .top) {
            ForEach(Array(finished.suffix(2).enumerated()), id: \.element.id) { i, s in
                let depth = CGFloat(min(2, finished.suffix(2).count) - i)
                HStack {
                    Image(systemName: "checkmark").foregroundStyle(Spectral.mint)
                    Text(s.title).foregroundStyle(Spectral.inkSecondary)
                    Spacer()
                }
                .font(.callout)
                .padding(.horizontal, 14).frame(height: 40)
                .background(Spectral.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Spectral.hairline))
                .scaleEffect(1 - depth * 0.04)
                .offset(y: -depth * 8)
                .opacity(1 - Double(depth) * 0.3)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(current?.title ?? "Starting").font(.callout.weight(.semibold))
                    Spacer()
                    Text(String(format: "%.1f s", elapsed)).font(.callout.monospacedDigit()).foregroundStyle(Spectral.inkSecondary)
                }
                PixelProgress(value: progress).frame(height: 11)
                Text(detail.isEmpty ? " " : detail).font(.caption.monospaced()).foregroundStyle(Spectral.inkTertiary).lineLimit(1).truncationMode(.middle)
            }
            .padding(14)
            .background(Spectral.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Spectral.hairline))
            .padding(.top, finished.isEmpty ? 0 : 16)
        }
        .animation(Spectral.settle, value: stages)
        .accessibilityElement(children: .combine)
    }
}
