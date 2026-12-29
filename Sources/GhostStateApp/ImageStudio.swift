import AppKit
import GhostCore
import Observation

/// What the Images screen is asking for, drawing and showing.
@MainActor @Observable
final class ImageStudio {
    enum Shape: String, CaseIterable, Hashable {
        case original, square, wide, tall, custom
        var title: String { self == .original ? "Same as picture" : rawValue.capitalized }
        /// The sizes offered, as width and height.
        var sizes: [(Int, Int)] {
            switch self {
            case .square: [(512, 512), (768, 768), (1024, 1024), (1536, 1536), (2048, 2048)]
            case .wide: [(768, 512), (1216, 832), (1536, 1024), (1920, 1088)]
            case .tall: [(512, 768), (832, 1216), (1024, 1536), (1088, 1920)]
            case .original, .custom: []
            }
        }
        var usual: String { switch self { case .wide: "1216x832"; case .tall: "832x1216"; default: "1024x1024" } }
    }

    var prompt = ""
    /// The picture to change (as given), if any.
    var source: Data?
    var shape = Shape.square { didSet { if shape != oldValue { size = shape.usual } } }
    var size = "1024x1024"
    var customWidth = 1024
    var customHeight = 1024
    var model = ""
    var count = 1
    /// 0: the model's own.
    var steps = 0
    /// Empty: a new one each time.
    var seed = ""

    /// The pictures kept on this Mac, newest first, and what they take on disk.
    private(set) var pictures: [MadePicture] = []
    private(set) var bytes: Int64 = 0
    /// The picture on show, and the others made with it.
    var shown: MadePicture?
    private(set) var batch: [MadePicture] = []

    private(set) var drawing = false
    private(set) var stage = ""
    private(set) var step: Int?
    private(set) var stepsTotal: Int?
    /// Which of the pictures asked for is being drawn (1 is the first), and how many there are.
    private(set) var current = 1
    private(set) var asking = 1
    private(set) var preview: NSImage?
    private(set) var began = Date()
    var problem: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    let store = PictureStore()

    func reload() {
        pictures = store.all()
        bytes = pictures.reduce(0) { $0 + Files.size(atPath: store.url($1).path) }
        // By id: a date read back from its file is rounded, so the records differ.
        shown = shown.flatMap { s in pictures.first { $0.id == s.id } }
        batch = batch.compactMap { b in pictures.first { $0.id == b.id } }
        if shown == nil, !drawing { shown = pictures.first }
    }

    var dimensions: (Int, Int)? {
        switch shape {
        case .original: return nil
        case .custom: return (customWidth, customHeight)
        default:
            let n = size.split(separator: "x").compactMap { Int($0) }
            return n.count == 2 ? (n[0], n[1]) : (1024, 1024)
        }
    }

    /// The request, as any other app would send it.
    var body: [String: JSONValue] {
        RouterImages.body(model: model, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), count: count, width: dimensions?.0, height: dimensions?.1,
                          steps: steps == 0 ? nil : steps, seed: Int(seed), picture: source)
    }

    func use(_ data: Data?) {
        guard let data, NSImage(data: data) != nil else { problem = "That isn't a picture Ghost State can read."; return }
        source = data; shape = .original; problem = nil
    }
    func dropSource() { source = nil; if shape == .original { shape = .square } }

    func draw(set: ImageModelSet, port: Int) {
        guard !drawing else { return }
        let body = self.body, asked = prompt.trimmingCharacters(in: .whitespacesAndNewlines), model = self.model, changed = source != nil, asking = max(1, count)
        self.asking = asking; current = 0
        let steps = self.steps == 0 ? set.steps : self.steps
        drawing = true; stage = ""; step = nil; stepsTotal = nil; preview = nil; problem = nil; began = Date(); batch = []
        task = Task {
            var made: [MadePicture] = []
            do {
                for try await event in RouterImages.stream(body, port: port) {
                    switch event {
                    case .progress(let stage, let step, let total):
                        // Each picture is a run of steps of its own.
                        if stage == "sampling", self.stage != "sampling" || (step ?? 0) < (self.step ?? 0) { current = min(asking, current + 1) }
                        self.stage = stage; self.step = step; stepsTotal = total
                    case .preview(let data): preview = NSImage(data: data)
                    case .picture(let data, let seed):
                        let rep = NSBitmapImageRep(data: data)
                        made.append(try store.save(data, MadePicture(prompt: asked, model: model, width: rep?.pixelsWide ?? 0, height: rep?.pixelsHigh ?? 0, steps: steps,
                                                                     seed: seed, seconds: Date().timeIntervalSince(began) / Double(asking), changed: changed)))
                    }
                }
                if made.isEmpty, !Task.isCancelled { problem = "No picture came back." }
            } catch is CancellationError {
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            drawing = false; preview = nil; task = nil
            if let first = made.first { shown = first }
            batch = made.count > 1 ? made : []
            reload()
        }
    }
    func stop() { task?.cancel() }

    /// Fills the form with a picture's own settings and seed: change a few words and the rest stays much the same.
    func reuse(_ p: MadePicture) {
        prompt = p.prompt; seed = String(p.seed); model = p.model; steps = p.steps
        if p.changed { return }   // its size came from the picture it changed
        let name = "\(p.width)x\(p.height)"
        if let s = Shape.allCases.first(where: { $0.sizes.contains { "\($0.0)x\($0.1)" == name } }) { shape = s; size = name }
        else { shape = .custom; customWidth = p.width; customHeight = p.height }
    }

    func trash(_ p: MadePicture) {
        do { try store.trash(p) } catch { problem = error.localizedDescription }
        reload()
    }

    /// Small copies for the grid: full-size pictures would take megabytes each.
    @ObservationIgnored private let small = NSCache<NSString, NSImage>()
    func thumbnail(_ p: MadePicture) -> NSImage? {
        if let i = small.object(forKey: p.file as NSString) { return i }
        guard let source = CGImageSourceCreateWithURL(store.url(p) as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary) else { return nil }
        let made = NSImage(cgImage: image, size: .zero)
        small.setObject(made, forKey: p.file as NSString)
        return made
    }
}
