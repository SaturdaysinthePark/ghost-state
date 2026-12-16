// Draws the Ghost State app icon and writes an .iconset folder.
// Usage: swift scripts/make-icon.swift OUTPUT.iconset   (then: iconutil -c icns OUTPUT.iconset)
import AppKit

let out = CommandLine.arguments.dropFirst().first ?? "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024

    // macOS icon grid: 824×824 rounded square centred in 1024.
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 24 * s
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.set()
    NSGradient(colors: [NSColor(red: 0.10, green: 0.08, blue: 0.28, alpha: 1),
                        NSColor(red: 0.20, green: 0.16, blue: 0.55, alpha: 1),
                        NSColor(red: 0.05, green: 0.55, blue: 0.70, alpha: 1)])!
        .draw(in: tilePath, angle: -60)
    NSGraphicsContext.current?.restoreGraphicsState()

    // Soft glow behind the ghost.
    NSGraphicsContext.current?.saveGraphicsState()
    tilePath.addClip()
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.28), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSBezierPath(ovalIn: NSRect(x: 230 * s, y: 250 * s, width: 564 * s, height: 564 * s)), relativeCenterPosition: .zero)
    NSGraphicsContext.current?.restoreGraphicsState()

    // The ghost: a dome on top, straight sides, three scallops at the bottom.
    let ghost = NSBezierPath()
    let left = 322 * s, right = 702 * s, top = 790 * s, bottom = 270 * s
    let r = (right - left) / 2
    ghost.move(to: NSPoint(x: left, y: bottom))
    ghost.line(to: NSPoint(x: left, y: top - r))
    ghost.appendArc(withCenter: NSPoint(x: left + r, y: top - r), radius: r, startAngle: 180, endAngle: 0, clockwise: true)
    ghost.line(to: NSPoint(x: right, y: bottom))
    let w = (right - left) / 3
    for i in 0..<3 {
        let x0 = right - CGFloat(i) * w
        ghost.curve(to: NSPoint(x: x0 - w, y: bottom),
                    controlPoint1: NSPoint(x: x0 - w * 0.25, y: bottom + 70 * s),
                    controlPoint2: NSPoint(x: x0 - w * 0.75, y: bottom + 70 * s))
    }
    ghost.close()
    NSGraphicsContext.current?.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = NSColor(red: 0.6, green: 0.9, blue: 1, alpha: 0.8)
    glow.shadowBlurRadius = 40 * s
    glow.set()
    NSGradient(colors: [NSColor.white, NSColor(red: 0.85, green: 0.92, blue: 1, alpha: 0.92)])!.draw(in: ghost, angle: -90)
    NSGraphicsContext.current?.restoreGraphicsState()

    // Eyes.
    NSColor(red: 0.12, green: 0.10, blue: 0.32, alpha: 1).setFill()
    for x in [440.0, 584.0] {
        NSBezierPath(ovalIn: NSRect(x: (CGFloat(x) - 34) * s, y: 520 * s, width: 68 * s, height: 92 * s)).fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let data = draw(size: CGFloat(px)).representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
print("wrote \(out)")
