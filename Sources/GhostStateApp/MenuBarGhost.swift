import AppKit
import GhostCore
import SwiftUI

/// The app icon's ghost at menu bar size: square cells that land on whole pixels on a Retina screen, in
/// colours that hold up on a light bar and a dark one. Violet and fading at the hem while nothing runs;
/// whole, and turning mint, while a model does. The shape differs too, not only the colour.
enum MenuBarGhost {
    private static let head = ["...XXXX...", "..XXXXXX..", ".XXXXXXXX.", "XX..XX..XX", "XX..XX..XX", "XXXXXXXXXX", "XXXXXXXXXX", "XXXXXXXXXX"]
    private static let fading = ["X.X.XX.X.X", ".X.X..X.X.", "X...XX...X"], fadingMoved = [".X.X..X.X.", "X.X.XX.X.X", "..X....X.."]
    private static let whole = ["XXXXXXXXXX", "XXXXXXXXXX", "XX.XXXX.XX"], wholeMoved = ["XXXXXXXXXX", "XXXXXXXXXX", ".XXX..XXX."]

    /// `moved`: the other of two positions of the hem, alternated while Ghost State is busy.
    static func image(running: Bool, moved: Bool = false) -> NSImage {
        let rows = head + (running ? moved ? wholeMoved : whole : moved ? fadingMoved : fading)
        let cell: CGFloat = 1.5, size = NSSize(width: 10 * cell, height: 12 * cell)
        let image = NSImage(size: size, flipped: true) { _ in
            // Drawn for the bar it is on: bright where the bar's own icons are white, deep where they are black.
            let bright = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]).map { [.darkAqua, .vibrantDark].contains($0) } ?? true
            let top = Spectral.hex(bright ? 0xB9ADFF : 0x7A66F5)
            let hem = running ? Spectral.hex(bright ? 0x3FD9AC : 0x0E9F74) : Spectral.hex(bright ? 0x9482FF : 0x5B47DD)
            for (r, row) in rows.enumerated() {
                (top.blended(withFraction: CGFloat(r) / CGFloat(rows.count - 1), of: hem) ?? hem).setFill()
                for (c, mark) in row.enumerated() where mark == "X" { NSRect(x: CGFloat(c) * cell, y: (CGFloat(r) + 0.5) * cell, width: cell, height: cell).fill() }
            }
            return true
        }
        image.cacheMode = .never   // drawn afresh when the bar turns light or dark
        image.isTemplate = false   // a template would be drawn in the bar's own black or white
        return image
    }
}

struct MenuBarIcon: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var moved = false

    var body: some View {
        let running = app.runningEngine != nil
        Image(nsImage: MenuBarGhost.image(running: running, moved: moved))
            .accessibilityLabel(running ? "Ghost State: model running" : "Ghost State")
            // Its hem sways while something is being started, downloaded or installed.
            .task(id: app.isBusy) {
                while app.isBusy, !reduceMotion, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(600))
                    moved.toggle()
                }
                moved = false
            }
    }
}
