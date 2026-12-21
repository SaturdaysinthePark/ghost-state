import Foundation

/// A picture made on the Images screen: what was asked for, beside the file itself.
public struct MadePicture: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var prompt: String
    /// The model's name as the router knows it, to ask for it again.
    public var model: String
    public var width: Int
    public var height: Int
    public var steps: Int
    public var seed: Int
    /// How long it took, loading the model included.
    public var seconds: Double
    public var created: Date
    /// Whether it was made by changing another picture.
    public var changed: Bool
    /// The picture's file name in the pictures folder.
    public var file: String

    public init(id: String = UUID().uuidString, prompt: String, model: String, width: Int, height: Int, steps: Int, seed: Int,
                seconds: Double, created: Date = Date(), changed: Bool = false, file: String = "") {
        self.id = id; self.prompt = prompt; self.model = model; self.width = width; self.height = height; self.steps = steps
        self.seed = seed; self.seconds = seconds; self.created = created; self.changed = changed; self.file = file
    }
}

/// Where the Images screen keeps its pictures: ordinary PNG files with readable names, each with a small
/// JSON file beside it holding the prompt and settings. Taking either away in Finder is fine.
public struct PictureStore: Sendable {
    public let folder: URL
    public init(folder: URL = GhostPaths.defaultStateDirectory.appendingPathComponent("pictures", isDirectory: true)) { self.folder = folder }

    public func url(_ p: MadePicture) -> URL { folder.appendingPathComponent(p.file) }
    private func details(_ p: MadePicture) -> URL { folder.appendingPathComponent((p.file as NSString).deletingPathExtension + ".json") }

    /// Newest first; a picture whose file is gone is left out.
    public func all() -> [MadePicture] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { u in
                guard var p = (try? Data(contentsOf: u)).flatMap({ try? GhostJSON.decoder().decode(MadePicture.self, from: $0) }) else { return nil }
                p.file = u.deletingPathExtension().lastPathComponent + ".png"   // never a path from inside the file
                return Files.isFile(atPath: url(p).path) ? p : nil
            }
            .sorted { $0.created > $1.created }
    }

    public func save(_ png: Data, _ picture: MadePicture) throws -> MadePicture {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var p = picture
        let stem = Self.stem(p)
        var name = stem, n = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + ".png").path) { name = "\(stem) \(n)"; n += 1 }
        p.file = name + ".png"
        try png.write(to: url(p), options: .atomic)
        try GhostJSON.encoder().encode(p).write(to: details(p), options: .atomic)
        return p
    }

    /// Moves the picture and its details to the Trash.
    public func trash(_ p: MadePicture) throws {
        try FileManager.default.trashItem(at: url(p), resultingItemURL: nil)
        try? FileManager.default.removeItem(at: details(p))
    }

    /// "2026-12-21 14.05 A fox reading a newspaper": sorts by time in Finder and says what it is.
    static func stem(_ p: MadePicture) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm"
        let words = p.prompt.map { $0.isLetter || $0.isNumber || $0 == "-" ? String($0) : " " }.joined().split(separator: " ")
        var title = ""
        for w in words { if title.count + w.count > 40 { break }; title += (title.isEmpty ? "" : " ") + w }
        return f.string(from: p.created) + (title.isEmpty ? "" : " " + title)
    }
}

/// The Images screen's way to the router: the same address and API any other app uses.
public enum RouterImages {
    public static let clientName = "Ghost State Images"

    public enum Event: Sendable, Equatable {
        /// What it is doing: a stage's own name, and the step while it draws.
        case progress(stage: String, step: Int?, steps: Int?)
        /// An early view (PNG, small).
        case preview(Data)
        case picture(Data, seed: Int)
    }

    public static func body(model: String, prompt: String, count: Int, width: Int?, height: Int?, steps: Int?, seed: Int?, picture: Data?) -> [String: JSONValue] {
        var b: [String: JSONValue] = ["model": .string(model), "prompt": .string(prompt)]
        if count > 1 { b["n"] = .number(Double(count)) }
        if let w = width, let h = height { b["size"] = .string("\(w)x\(h)") }
        if let steps { b["steps"] = .number(Double(steps)) }
        if let seed { b["seed"] = .number(Double(seed)) }
        if let picture { b["image"] = .string(picture.base64EncodedString()) }
        return b
    }

    public static func stream(_ body: [String: JSONValue], port: Int = ModelRouter.defaultPort) -> AsyncThrowingStream<Event, Error> {
        var b = body
        b["stream"] = true; b["partial_images"] = 1; b["progress"] = true
        let request = JSONValue.object(b)
        let url = URL(string: ConnectGuide.baseURL(port: port) + "/v1/images/" + (body["image"] == nil ? "generations" : "edits"))!
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var status = 200, refusal = ""
                    for try await line in HTTPClient.streamLines(url, json: request, timeout: 3600, headers: ["X-GhostState-Client": clientName]) {
                        if line.hasPrefix("status: ") { status = Int(line.dropFirst(8)) ?? 0; continue }
                        if status != 200 { refusal += line; continue }
                        guard line.hasPrefix("data: "), let j = try? JSONDecoder().decode(JSONValue.self, from: Data(line.dropFirst(6).utf8)) else { continue }
                        let image = j["b64_json"]?.stringValue.flatMap { Data(base64Encoded: $0) }
                        switch j["type"]?.stringValue {
                        case "image_generation.progress":
                            continuation.yield(.progress(stage: j["stage"]?.stringValue ?? "", step: j["step"]?.numberValue.map { Int($0) }, steps: j["steps"]?.numberValue.map { Int($0) }))
                        case "image_generation.partial_image": if let image { continuation.yield(.preview(image)) }
                        case "image_generation.completed": if let image { continuation.yield(.picture(image, seed: Int(j["seed"]?.numberValue ?? 0))) }
                        case "error": throw EngineError.requestFailed(j["error"]?["message"]?.stringValue ?? "The picture could not be made.")
                        default: break
                        }
                    }
                    if status != 200 {
                        let j = try? JSONDecoder().decode(JSONValue.self, from: Data(refusal.utf8))
                        throw EngineError.requestFailed(j?["error"]?["message"]?.stringValue ?? "The router answered with HTTP \(status).")
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The same request as a line for Terminal, saving the picture where it is run. A changed picture is
    /// read from a file named in the line, so it stays short enough to paste.
    public static func curl(_ body: [String: JSONValue], pictureFile: String? = nil, port: Int) -> String {
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let base = ConnectGuide.baseURL(port: port) + "/v1/images/"
        let save = " | plutil -extract data.0.b64_json raw -o - - | base64 -d > picture.png"
        guard let file = pictureFile else {
            let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let json = String(decoding: (try? e.encode(JSONValue.object(body))) ?? Data(), as: UTF8.self)
            return "curl -s \(base)generations -H 'Content-Type: application/json' -d \(quoted(json))" + save
        }
        let fields = body.filter { $0.key != "image" }.sorted { $0.key < $1.key }.map { k, v in
            " --form-string " + quoted("\(k)=" + (v.stringValue ?? v.numberValue.map { String(Int($0)) } ?? ""))
        }
        return "curl -s \(base)edits -F " + quoted("image=@\"\(file)\"") + fields.joined() + save
    }
}
