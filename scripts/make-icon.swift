// Draws the Ghost State app icon and writes an .iconset folder.
// Usage: swift scripts/make-icon.swift OUTPUT.iconset   (then: iconutil -c icns OUTPUT.iconset)
//
// The ghost is drawn in the app's own dot language (Spectral): square dots on a fixed grid, a few
// brighter than the rest, coloured cobalt to lilac to mint. The head is solid; from the middle down
// it thins out by ordered dither, and a few dots drift off below the hem. A glow edges the dome.
// At 32 px and below the dots turn to mush, so the ghost is drawn solid there.
import AppKit

let out = CommandLine.arguments.dropFirst().first ?? "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func rgb(_ v: UInt32) -> (CGFloat, CGFloat, CGFloat) {
    (CGFloat((v >> 16) & 255) / 255, CGFloat((v >> 8) & 255) / 255, CGFloat(v & 255) / 255)
}
let cobalt = rgb(0x5B7CFF), lilac = rgb(0xC9A7FF), mint = rgb(0x6EF0C8)
func cg(_ c: (CGFloat, CGFloat, CGFloat), _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: a) }
func mix(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat), _ t: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
    (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
}
/// Cobalt → lilac → mint.
func ramp(_ t: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
    let t = max(0, min(1, t))
    return t < 0.5 ? mix(cobalt, lilac, t * 2) : mix(lilac, mint, (t - 0.5) * 2)
}
let bayer: [[CGFloat]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
func hash(_ x: Int, _ y: Int) -> CGFloat {
    let h = sin(Double(x) * 12.9898 + Double(y) * 78.233) * 43758.5453
    return CGFloat(h - floor(h))
}

// Geometry in a 1024 box, y down. Today's ghost outline, scaled to sit in the macOS icon grid.
let zoom: CGFloat = 1.05
func gx(_ v: CGFloat) -> CGFloat { 512 + (v - 512) * zoom }
func gy(_ v: CGFloat) -> CGFloat { 500 + (v - 494) * zoom }

func ghostPath(_ k: CGFloat) -> CGPath {
    let l = gx(322) * k, r = gx(702) * k, top = gy(234) * k, bottom = gy(754) * k
    let radius = (r - l) / 2, w = (r - l) / 3, dip = 70 * zoom * k
    let p = CGMutablePath()
    p.move(to: CGPoint(x: l, y: bottom))
    p.addLine(to: CGPoint(x: l, y: top + radius))
    p.addArc(center: CGPoint(x: l + radius, y: top + radius), radius: radius, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
    p.addLine(to: CGPoint(x: r, y: bottom))
    for i in 0..<3 {
        let x0 = r - CGFloat(i) * w
        p.addCurve(to: CGPoint(x: x0 - w, y: bottom),
                   control1: CGPoint(x: x0 - w * 0.25, y: bottom - dip), control2: CGPoint(x: x0 - w * 0.75, y: bottom - dip))
    }
    p.closeSubpath()
    return p
}
func eyesPath(_ k: CGFloat) -> CGPath {
    let p = CGMutablePath()
    for x: CGFloat in [440, 584] {
        p.addEllipse(in: CGRect(x: (gx(x) - 34 * zoom) * k, y: (gy(458) - 46 * zoom) * k, width: 68 * zoom * k, height: 92 * zoom * k))
    }
    return p
}

func draw(size: CGFloat) -> NSBitmapImageRep {
    let px = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let nsctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsctx
    let ctx = nsctx.cgContext
    // Work in y-down coordinates, like the sketches.
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)
    let k = size / 1024

    // macOS icon grid: an 824 rounded square centred in 1024, deep graphite like the app.
    let tile = CGPath(roundedRect: CGRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k),
                      cornerWidth: 185 * k, cornerHeight: 185 * k, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10 * k), blur: 24 * k, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(tile); ctx.setFillColor(cg(rgb(0x0B0C0F))); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    let bg = CGGradient(colorsSpace: nil, colors: [cg(rgb(0x34325A)), cg(rgb(0x15161F))] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: 100 * k), end: CGPoint(x: 0, y: 924 * k), options: [])
    // A faint lilac haze behind the head.
    let haze = CGGradient(colorsSpace: nil, colors: [cg(lilac, 0.20), cg(lilac, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(haze, startCenter: CGPoint(x: 512 * k, y: 430 * k), startRadius: 0,
                           endCenter: CGPoint(x: 512 * k, y: 430 * k), endRadius: 360 * k, options: [])

    let ghost = ghostPath(k), eyes = eyesPath(k)
    let top = gy(234) * k, hem = gy(754) * k

    if size <= 32 {
        // Solid ghost: dots do not survive this small.
        ctx.saveGState()
        let body = CGMutablePath(); body.addPath(ghost); body.addPath(eyes)
        ctx.addPath(body); ctx.clip(using: .evenOdd)
        let fill = CGGradient(colorsSpace: nil, colors: [cg(cobalt), cg(lilac), cg(mint)] as CFArray, locations: [0, 0.5, 1])!
        ctx.drawLinearGradient(fill, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: hem), options: [])
        ctx.restoreGState()
    } else {
        let cells: CGFloat = size >= 256 ? 34 : size >= 128 ? 20 : 12
        let step = size / cells, dot = step * 0.72
        let solidTo: CGFloat = 0.45, hemDensity: CGFloat = 0.25, drift: CGFloat = 110 * k, driftDensity: CGFloat = 0.25
        var j = 0
        while CGFloat(j) * step < size {
            var i = 0
            while CGFloat(i) * step < size {
                let c = CGPoint(x: CGFloat(i) * step + step / 2, y: CGFloat(j) * step + step / 2)
                defer { i += 1 }
                if eyes.contains(c) { continue }
                let y01 = (c.y - top) / (hem - top)
                var density: CGFloat = 0
                if ghost.contains(c) {
                    density = y01 < solidTo ? 1.1 : 1.1 - (y01 - solidTo) / (1.02 - solidTo) * (1.1 - hemDensity)
                } else if c.y > hem - step, c.y < hem + drift, c.x > gx(330) * k, c.x < gx(694) * k {
                    density = driftDensity * (1 - (c.y - hem) / drift)
                }
                if density <= 0 || bayer[j % 4][i % 4] / 16 >= density { continue }
                let bright = hash(i, j) > 0.72
                // Bright dots lean toward white; the rest stay nearly opaque, so the ghost reads in the Dock.
                let tint = ramp((c.x + c.y) / (2 * size))
                ctx.setFillColor(bright ? cg(mix(tint, (1, 1, 1), 0.45)) : cg(mix(tint, (1, 1, 1), 0.08), 0.88))
                ctx.fill(CGRect(x: c.x - dot / 2, y: c.y - dot / 2, width: dot, height: dot))
            }
            j += 1
        }
        // Glow around the dome only.
        if cells > 14 {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: size, height: top + (hem - top) * 0.55))
            ctx.setShadow(offset: .zero, blur: size * 0.04, color: cg(mint, 0.9))
            ctx.setLineWidth(max(1, size * 0.008))
            ctx.addPath(ghost); ctx.replacePathWithStrokedPath(); ctx.clip()
            let edge = CGGradient(colorsSpace: nil, colors: [cg(cobalt), cg(mint)] as CFArray, locations: [0, 1])!
            ctx.drawLinearGradient(edge, start: .zero, end: CGPoint(x: size, y: size), options: [])
            ctx.restoreGState()
        }
    }
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let data = draw(size: CGFloat(px)).representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
print("wrote \(out)")
