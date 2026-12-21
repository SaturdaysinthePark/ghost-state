// Draws a Ghost State app icon and writes an .iconset folder.
// Usage: swift scripts/make-icon.swift OUTPUT.iconset [violet|dark]   (then: iconutil -c icns OUTPUT.iconset)
//
// A ghost made of the square dots the app's charts use: solid at the head, thinning out by ordered
// dither toward the hem. Few, large dots on a grid lined up with the ghost, so it reads in the Dock
// and its two sides match. Two looks, chosen in Settings: violet (the default) and dark.
// At 32 px and below dots turn to mush, so the ghost is drawn solid there.
import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())
let out = arguments.first ?? "AppIcon.iconset"
let style = arguments.dropFirst().first ?? "violet"
guard ["violet", "dark"].contains(style) else { fatalError("unknown style \(style): violet or dark") }
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

typealias RGB = (CGFloat, CGFloat, CGFloat)
func rgb(_ v: UInt32) -> RGB { (CGFloat((v >> 16) & 255) / 255, CGFloat((v >> 8) & 255) / 255, CGFloat(v & 255) / 255) }
func cg(_ c: RGB, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: a) }
func mix(_ a: RGB, _ b: RGB, _ t: CGFloat) -> RGB { (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t) }
func gradient(_ a: RGB, _ b: RGB) -> CGGradient { CGGradient(colorsSpace: nil, colors: [cg(a), cg(b)] as CFArray, locations: [0, 1])! }

let dark = style == "dark"
let tileTop = dark ? rgb(0x34325A) : rgb(0x6E7BFF), tileBottom = dark ? rgb(0x15161F) : rgb(0x5A2FC4)
let head = dark ? rgb(0xD9CCFF) : rgb(0xFFFFFF), hem = dark ? rgb(0x8FF5D6) : rgb(0xC9FBEA)

let bayer: [[CGFloat]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
/// A steady pseudo-random number per dot: which ones are brighter.
func hash(_ x: Int, _ y: Int) -> CGFloat {
    let h = sin(Double(x) * 12.9898 + Double(y) * 78.233) * 43758.5453
    return CGFloat(h - floor(h))
}

func draw(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    // A 1024 box, y down.
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: -CGFloat(pixels) / 1024)

    // macOS icon grid: an 824 rounded square centred in 1024.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
    let k = CGFloat(pixels) / 1024   // shadows ignore the transform
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(tile); ctx.setFillColor(cg(tileBottom)); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(tile); ctx.clip()
    ctx.drawLinearGradient(gradient(tileTop, tileBottom), start: CGPoint(x: 300, y: 100), end: CGPoint(x: 724, y: 924),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

    let width: CGFloat = 490, radius = width / 2, left = 512 - radius
    if pixels <= 32 {
        // Solid: a dome, straight sides, three scallops, two eyes.
        let top: CGFloat = 215, bottom: CGFloat = 800, w = width / 3
        let ghost = CGMutablePath()
        ghost.move(to: CGPoint(x: left, y: bottom))
        ghost.addLine(to: CGPoint(x: left, y: top + radius))
        ghost.addArc(center: CGPoint(x: 512, y: top + radius), radius: radius, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
        ghost.addLine(to: CGPoint(x: left + width, y: bottom))
        for i in 0..<3 {
            let x = left + width - CGFloat(i) * w
            ghost.addCurve(to: CGPoint(x: x - w, y: bottom), control1: CGPoint(x: x - w * 0.25, y: bottom - 95),
                           control2: CGPoint(x: x - w * 0.75, y: bottom - 95))
        }
        ghost.closeSubpath()
        for x: CGFloat in [512 - 98, 512 + 98] { ghost.addEllipse(in: CGRect(x: x - 48, y: 385, width: 96, height: 140)) }
        ctx.addPath(ghost); ctx.clip(using: .evenOdd)
        ctx.drawLinearGradient(gradient(head, hem), start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom), options: [])
        return rep
    }

    let columns = 14, rows = 16, drift = 2
    let step = width / CGFloat(columns), dot = step * 0.8
    let top = 512 - CGFloat(rows + drift - 1) * step / 2
    let solidRows = 9
    func isEye(_ c: Int, _ r: Int) -> Bool { (5..<8).contains(r) && ((3..<5).contains(c) || (9..<11).contains(c)) }
    for r in 0..<(rows + drift) {
        for c in 0..<columns where !isEye(c, r) {
            let x = left + (CGFloat(c) + 0.5) * step, y = top + (CGFloat(r) + 0.5) * step
            if y < top + radius, hypot(x - 512, y - (top + radius)) > radius { continue }   // outside the dome
            if r >= solidRows {
                let t = CGFloat(r - solidRows) / CGFloat(rows + drift - solidRows)
                if bayer[r % 4][c % 4] / 16 >= 1 - t * 0.92 { continue }
            }
            let color = mix(head, hem, CGFloat(r) / CGFloat(rows))
            ctx.setFillColor(cg(hash(c, r) > 0.7 ? mix(color, (1, 1, 1), 0.6) : color))
            ctx.fill(CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot))
        }
    }
    return rep
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let data = draw(pixels: px).representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
print("wrote \(out)")
