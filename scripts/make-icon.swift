// Draws a Ghost State app icon and writes an .iconset folder.
// Usage: swift scripts/make-icon.swift OUTPUT.iconset [violet|dark]   (then: iconutil -c icns OUTPUT.iconset)
//
// A ghost with a smooth, solid head that breaks into the square dots the app's charts use at its hem,
// the same on both sides. Two looks, chosen in Settings: violet (the default) and dark.
// At 32 px and below the dots turn to mush, so the hem is three plain scallops there.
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

/// The hem, a row at a time, and how much of its cell each row's dots fill.
let hemRows: [(cells: String, fill: CGFloat)] = [("XXX.XXXX.XXX", 1), ("X.XXX..XXX.X", 1), ("XX.X.XX.X.XX", 0.92), (".X..X..X..X.", 0.78), ("X..X....X..X", 0.62)]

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

    let columns = 12, bodyWidth: CGFloat = 504, step = bodyWidth / CGFloat(columns), dome = bodyWidth / 2
    let edge = 512 - dome, top: CGFloat = 198, eyes = top + dome, hemTop = top + 10 * step
    let body = CGMutablePath()
    body.move(to: CGPoint(x: edge, y: hemTop))
    body.addLine(to: CGPoint(x: edge, y: top + dome))
    body.addArc(center: CGPoint(x: 512, y: top + dome), radius: dome, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
    body.addLine(to: CGPoint(x: edge + bodyWidth, y: hemTop))
    body.closeSubpath()
    // Dots in one colour with the head, so the shade runs on through them. The first rows touch what is
    // above and beside them, overlapping a little so no hairline shows between.
    let dots = CGMutablePath()
    for (r, row) in hemRows.enumerated() {
        let size = step * row.fill, overlap: CGFloat = row.fill == 1 ? 3 : 0
        for (c, cell) in row.cells.enumerated() where cell == "X" {
            let x = edge + (CGFloat(c) + 0.5) * step - size / 2, y = hemTop + (CGFloat(r) + 0.5) * step - size / 2
            let left = c > 0 ? overlap : 0
            dots.addRect(CGRect(x: x - left, y: y - overlap, width: size + left, height: size + overlap))
        }
    }
    let holes = CGMutablePath()
    for x in [512 - 2.4 * step, 512 + 2.4 * step] {
        holes.addRoundedRect(in: CGRect(x: x - step * 0.95, y: eyes - step * 1.5, width: step * 1.9, height: step * 3),
                             cornerWidth: step * 0.85, cornerHeight: step * 0.85)
    }
    let shade = CGGradient(colorsSpace: nil, colors: [cg(head), cg(mix(head, hem, 0.12)), cg(hem)] as CFArray, locations: [0, 0.35, 1])!
    ctx.addPath(body.union(dots).subtracting(holes)); ctx.clip()
    ctx.drawLinearGradient(shade, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: top + 15 * step), options: [])
    return rep
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let data = draw(pixels: px).representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
print("wrote \(out)")
