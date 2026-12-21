import Foundation

/// An image model Ghost State knows how to run: the model that draws, the text encoder that reads the
/// prompt, and the decoder that turns the result into pixels, with the settings its makers recommend.
/// They are published in different repositories, so which files belong together is written down here.
public struct ImageModelSet: Sendable, Hashable, Identifiable {
    /// What a file does for the model. The raw value names it in ModelCompanions.imageParts.
    public enum Role: String, Sendable, Hashable, CaseIterable {
        case textEncoder = "text_encoder", decoder
        public var label: String { self == .textEncoder ? "Text encoder" : "Image decoder" }
    }
    public struct File: Sendable, Hashable {
        public var repo: String
        public var path: String
        public var bytes: Int64
        public var name: String { (path as NSString).lastPathComponent }
    }
    /// A file that goes with the model: the one Ghost State downloads, and what else will do.
    public struct Part: Sendable, Hashable {
        public var role: Role
        public var file: File
        /// Matches the names (lowercase) of copies that work as well.
        var accepts: String
        func matches(_ name: String) -> Bool { name.lowercased().range(of: accepts, options: .regularExpression) != nil }
    }

    public var id: String
    public var name: String
    public var summary: String
    public var license: String
    /// The model that draws, smallest first.
    public var models: [File]
    public var parts: [Part]
    /// Matches the drawing model's file name (lowercase).
    var accepts: String
    public var steps: Int
    public var guidance: Double
    /// Width and height must be multiples of this.
    public var sizeStep: Int
    /// Whether it can change a picture it is given.
    public var edits: Bool

    private static let encoder = Part(role: .textEncoder, file: File(repo: "unsloth/Qwen3-4B-GGUF", path: "Qwen3-4B-Q4_K_M.gguf", bytes: 2_497_281_312),
                                      accepts: #"^(qwen3-4b(-instruct-2507)?-(ud-)?(i?q[3-8][a-z0-9_]*|bf16|f16)\.gguf|qwen_3_4b[a-z0-9_]*\.safetensors)$"#)

    public static let all: [ImageModelSet] = [
        ImageModelSet(id: "flux2-klein-4b", name: "FLUX.2 klein 4B", summary: "Fast: 4 steps a picture. Also changes pictures you give it.", license: "Apache 2.0",
                      models: [File(repo: "leejet/FLUX.2-klein-4B-GGUF", path: "flux-2-klein-4b-Q4_0.gguf", bytes: 2_460_000_000),
                               File(repo: "leejet/FLUX.2-klein-4B-GGUF", path: "flux-2-klein-4b-Q8_0.gguf", bytes: 4_300_000_000)],
                      parts: [encoder, Part(role: .decoder, file: File(repo: "black-forest-labs/FLUX.2-small-decoder", path: "full_encoder_small_decoder.safetensors", bytes: 250_000_000),
                                            accepts: #"^(full_encoder_small_decoder|flux2-vae|flux2_ae)\.safetensors$"#)],
                      accepts: #"^flux[-_.]?2[-_]klein[-_]4b[-_.].*(gguf|safetensors)$"#, steps: 4, guidance: 1, sizeStep: 16, edits: true),
        ImageModelSet(id: "z-image-turbo", name: "Z-Image Turbo", summary: "Realistic pictures and readable text in them, in 9 steps.", license: "Apache 2.0",
                      models: [File(repo: "leejet/Z-Image-Turbo-GGUF", path: "z_image_turbo-Q4_K.gguf", bytes: 3_860_000_000),
                               File(repo: "leejet/Z-Image-Turbo-GGUF", path: "z_image_turbo-Q8_0.gguf", bytes: 6_580_000_000)],
                      parts: [encoder, Part(role: .decoder, file: File(repo: "Comfy-Org/Z-Image-Turbo", path: "split_files/vae/ae.safetensors", bytes: 335_000_000),
                                            accepts: #"^(ae|flux1?[-_]vae)\.(safetensors|sft)$"#)],
                      accepts: #"^z[-_]image[-_]turbo[-_.].*(gguf|safetensors)$"#, steps: 9, guidance: 1, sizeStep: 16, edits: false),
    ]

    /// The set a model's file belongs to.
    public static func of(file: String) -> ImageModelSet? {
        let name = (file as NSString).lastPathComponent.lowercased()
        return all.first { name.range(of: $0.accepts, options: .regularExpression) != nil }
    }

    /// Whether a file's name says it is an image model, known here or not.
    static func isImageModel(file: String) -> Bool {
        file.lowercased().range(of: #"^(flux[-_.]?[1-9.]|z[-_]image|qwen[-_]image|ideogram|sd[-_]?xl|sd_xl|sd[-_]?[1-3][-_.]|stable[-_]diffusion|chroma)"#, options: .regularExpression) != nil
    }

    /// Finds each image model's other files in the folders models are kept in.
    static func attach(_ models: inout [ModelRecord], folders: [String]) {
        guard models.contains(where: { $0.kind == .image && of(file: $0.path) != nil }) else { return }
        let files = folders.filter { Files.isDirectory(atPath: $0) }.flatMap { Files.walkFiles($0) }
        for i in models.indices where models[i].kind == .image {
            guard let set = of(file: models[i].path) else { continue }
            models[i].companions.imageParts = set.find(in: files)
        }
    }

    /// The set's other files among `files`: the one Ghost State downloads first, else one that will do.
    func find(in files: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for part in parts {
            let fits = files.filter { part.matches(($0 as NSString).lastPathComponent) }.sorted()
            out[part.role.rawValue] = fits.first { $0.hasSuffix("/" + part.file.path) } ?? fits.first
        }
        return out
    }

    /// The files of this model that are not in `folders` yet: `model` (one of `models`), unless some version
    /// of the drawing model is there, and each part nothing fits.
    public func filesToGet(_ model: File, in folders: [String]) -> [File] {
        let files = folders.filter { Files.isDirectory(atPath: $0) }.flatMap { Files.walkFiles($0) }
        let found = find(in: files)
        return (files.contains { ImageModelSet.of(file: $0)?.id == id } ? [] : [model]) + parts.filter { found[$0.role.rawValue] == nil }.map(\.file)
    }

    /// The parts `model` still needs on this Mac.
    public func missing(for model: ModelRecord) -> [Part] { parts.filter { model.companions.imageParts[$0.role.rawValue] == nil } }

    /// A size this model can draw, nearest to the one asked for: multiples of its step, 256 to 2048.
    public func size(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        func fit(_ n: Int) -> Int { max(256, min(2048, Int((Double(max(1, min(n, 8192))) / Double(sizeStep)).rounded()) * sizeStep)) }
        return (fit(width), fit(height))
    }
}
