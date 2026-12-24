import CryptoKit
import Foundation

/// The kinds of Hugging Face download Ghost State can run. Each engine says which it runs
/// (`EngineAdapter.hubFormats`); Discover's "Runs on" column and filter come from that, so a new
/// engine appears there without Discover being changed.
public enum HubFormat: String, Codable, Sendable, CaseIterable {
    case gguf, mlx, muse, mflux, whisper
    public var title: String { switch self { case .gguf: "GGUF"; case .mlx: "MLX"; case .muse: "Muse"; case .mflux: "mflux"; case .whisper: "Whisper" } }
}

/// A model repository on Hugging Face, as search returns it.
public struct HubModel: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var downloads: Int?
    public var likes: Int?
    public var pipelineTag: String?
    public var tags: [String]?
    public var gated: Bool?
    public var lastModified: Date?
    /// When the repository was first published.
    public var createdAt: Date?
    public var trendingScore: Double?
    /// The library the repository is for ("transformers", "mlx", "ml-flito"…).
    public var libraryName: String?
    /// The size of its one download, when Hugging Face's list says it; nil when it has several sizes, or none is given.
    public var listedBytes: Int64?
    /// Parameters counted from a GGUF file, not read from the name.
    public var parameterCount: Int64?
    /// The kind of model inside, as the files name it ("qwen35", "llama", "puli").
    public var modelType: String?

    enum CodingKeys: String, CodingKey { case id, downloads, likes, pipelineTag = "pipeline_tag", tags, gated, lastModified, trendingScore, libraryName = "library_name", createdAt, listedBytes, parameterCount, modelType }

    private enum OwnKeys: String, CodingKey { case pipelineTag, libraryName }

    /// The parts of Hugging Face's answer those last three come from.
    private struct Listed: Decodable {
        struct Weights: Decodable { var total: Int64?; var totalFileSize: Int64?; var architecture: String? }
        struct Config: Decodable { var model_type: String? }
        struct Sibling: Decodable { var rfilename: String }
        var gguf: Weights?, safetensors: Weights?, config: Config?, siblings: [Sibling]?
        enum CodingKeys: String, CodingKey { case gguf, safetensors, config, siblings }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            gguf = try? c.decodeIfPresent(Weights.self, forKey: .gguf); safetensors = try? c.decodeIfPresent(Weights.self, forKey: .safetensors)
            config = try? c.decodeIfPresent(Config.self, forKey: .config); siblings = try? c.decodeIfPresent([Sibling].self, forKey: .siblings)
        }
    }

    private mutating func read(_ l: Listed) {
        switch hubFormat {
        case .gguf:
            // Of a repository's GGUF files the list describes one, sometimes the draft model beside the real one.
            guard let g = l.gguf, g.architecture != "dflash" else { return }
            modelType = g.architecture; parameterCount = g.total
            let ggufs = (l.siblings ?? []).map(\.rfilename).filter { $0.lowercased().hasSuffix(".gguf") }
            if ggufs.count == 1 { listedBytes = g.totalFileSize }
        case .mlx:
            modelType = l.config?.model_type; listedBytes = l.safetensors?.totalFileSize
        default: break
        }
    }

    /// What Ghost State can do with this repository.
    public enum Runnable: Equatable, Sendable {
        /// GGUF files: downloadable here, runs on llama.cpp and friends.
        case gguf
        /// An MLX language model: runs on the MLX engine, but Ghost State downloads only GGUF so far.
        case mlx
        /// A Muse model in ExecuTorch format: runs on Meta's Muse Inference engine (the Mac variants only).
        case muse
        /// An image model saved by mflux, one Ghost State knows the settings of.
        case mflux
        /// Whisper models as whisper.cpp's single files, several sizes to a repository.
        case whisper
        /// Nothing here runs it; the reason in plain words.
        case no(String)
    }

    public var runnable: Runnable {
        let t = Set((tags ?? []).map { $0.lowercased() })
        if id.lowercased().hasSuffix("/whisper.cpp") || (id.lowercased().contains("whisper") && id.lowercased().contains("ggml")) { return .whisper }
        if libraryName == "mflux" || t.contains("mflux") {
            return ImageModelSet.of(folder: id) != nil ? .mflux
                : .no("This is an image model for mflux that Ghost State doesn't know the settings of yet. On mflux it runs \(ImageModelSet.names(on: "mflux")).")
        }
        if t.contains("gguf") || libraryName == "gguf" {
            // An image model's GGUF file is one of three it needs: offered only when Ghost State knows the others.
            guard isImage, ImageModelSet.of(repo: id) == nil else { return .gguf }
            return .no("This is an image model Ghost State doesn't know how to run yet. In this format it runs \(ImageModelSet.names(on: "sdcpp")).")
        }
        if t.contains("executorch") && t.contains("muse-inference") { return .muse }
        let task = pipelineTag ?? ""
        let textTasks = ["text-generation", "image-text-to-text", "text2text-generation", "conversational"]
        // MLX only when the repository is for MLX itself: other tools also tag their files "mlx"
        // (trellis, rapid-mlx, mlx-serve…) in formats the MLX engine cannot load.
        let audioTasks = ["text-to-speech", "automatic-speech-recognition"]
        if (libraryName == "mlx" || libraryName == "mlx-audio" || (libraryName == "omlx" && t.contains("mlx")) || (libraryName == nil && t.contains("mlx")))
            && (textTasks.contains(task) || audioTasks.contains(task) || task.isEmpty) { return .mlx }
        // Some publishers (LM Studio's community) name the library their MLX copies came from: the name says MLX.
        if libraryName == "transformers", t.contains("mlx"), id.lowercased().contains("mlx"), textTasks.contains(task) || task.isEmpty { return .mlx }
        // A model's original release, in the format GPU servers load (Transformers safetensors).
        if (libraryName == "transformers" || t.contains("transformers")) && t.contains("safetensors")
            && (textTasks.contains(task) || task.isEmpty) {
            return .no("This is the original full-precision release, in the Transformers format GPU servers use. Macs run GGUF or MLX versions of it, usually published as separate repositories.")
        }
        let what = Self.taskName(task)
        let lib = libraryName.map { " for the \($0) library" } ?? ""
        if task.isEmpty { return .no("This repository has no GGUF or MLX model\(lib).") }
        return .no("This is \(what)\(lib).")
    }

    /// A model as its makers published it, for GPU servers: Macs run copies of it.
    public var isOriginal: Bool {
        guard case .no = runnable else { return false }
        // Trained further from another model it is still an original; made smaller or added on, it is not.
        let t = tags ?? []
        return !t.contains { $0.hasPrefix("base_model:quantized:") || $0.hasPrefix("base_model:adapter:") }
            && (["transformers", "diffusers"].contains(libraryName ?? "") || t.contains("transformers") || t.contains("diffusers"))
    }

    /// The kind of download this repository is, when Ghost State has an engine for it.
    public var hubFormat: HubFormat? {
        switch runnable {
        case .gguf: return .gguf
        case .mlx: return .mlx
        case .muse: return .muse
        case .mflux: return .mflux
        case .whisper: return .whisper
        case .no: return nil
        }
    }

    /// Read-aloud and transcription repositories (run by the speech engine, not the language-model ones).
    public var isAudio: Bool {
        ["text-to-speech", "automatic-speech-recognition"].contains(pipelineTag ?? "") || AudioKinds.isVoice(id) || AudioKinds.isSpeech(id)
    }

    /// Repositories of models that make or change pictures. (One that answers questions about them is "image-text-to-text".)
    public var isImage: Bool {
        ["text-to-image", "image-to-image", "text-to-video", "image-to-video", "unconditional-image-generation"].contains(pipelineTag ?? "") || libraryName == "mflux"
            || (pipelineTag == nil && ImageModelSet.isImageModel(file: (id as NSString).lastPathComponent))
    }

    /// What Ghost State runs, shown under any "can't run" reason.
    public static let whatRuns = "Ghost State runs language models as GGUF (llama.cpp, Splash, LM Studio, Ollama) or MLX, speech models with whisper.cpp or as MLX (MLX Audio), voices as MLX, and image models through stable-diffusion.cpp and mflux (the Images screen lists them) or ComfyUI."

    /// The repository's model name without its format or size suffix, to find other versions of it:
    /// "Muse-Glimmer-1.5-30B-GGUF" and "…-30B-INT4" → "Muse-Glimmer-1.5-30B".
    public var baseName: String {
        var n = String(id.split(separator: "/").last ?? Substring(id))
        let suffixes = ["-gguf", "-mlx", "-int4", "-int8", "-nvfp4", "-fp8", "-bf16", "-fp16", "-awq", "-gptq", "-4bit", "-8bit", "-6bit", "-5bit", "-3bit", "-instruct-gguf"]
        var changed = true
        while changed {
            changed = false
            for s in suffixes where n.lowercased().hasSuffix(s) { n = String(n.dropLast(s.count)); changed = true }
        }
        return n
    }

    /// "image-to-3d" → "an image-to-3D model".
    static func taskName(_ tag: String) -> String {
        let words = tag.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: " 3d", with: " 3D")
        let first = words.first.map { "aeiou".contains($0) ? "an" : "a" } ?? "a"
        return "\(first) \(words) model"
    }

    /// The repository a pasted link or "owner/name" points to: huggingface.co/owner/name (any page
    /// of it), hf.co/owner/name, or owner/name itself. Datasets and Spaces are not models: nil.
    public static func repo(fromInput raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.contains(" ") else { return nil }
        for prefix in ["https://", "http://", "www."] where s.lowercased().hasPrefix(prefix) { s.removeFirst(prefix.count) }
        let lower = s.lowercased()
        var path: Substring
        if lower.hasPrefix("huggingface.co/") { path = s.dropFirst("huggingface.co/".count) }
        else if lower.hasPrefix("hf.co/") { path = s.dropFirst("hf.co/".count) }
        else if s.split(separator: "/").count == 2, !s.contains(".co") { path = Substring(s) }
        else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2, !["datasets", "spaces", "docs", "blog", "models", "papers"].contains(parts[0].lowercased()) else { return nil }
        let repo = parts[0] + "/" + (parts[1].split(separator: "?").first.map(String.init) ?? parts[1])
        let ok = repo.split(separator: "/").allSatisfy { p in !p.isEmpty && p.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) } }
        return ok ? repo : nil
    }

    /// What can be told from the name and tags (size, capabilities, publisher).
    public var facts: HubFacts { HubFacts(model: self) }

    public init(id: String, downloads: Int? = nil, likes: Int? = nil, pipelineTag: String? = nil, tags: [String]? = nil, gated: Bool? = nil) {
        self.id = id; self.downloads = downloads; self.likes = likes; self.pipelineTag = pipelineTag; self.tags = tags; self.gated = gated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        downloads = try c.decodeIfPresent(Int.self, forKey: .downloads)
        likes = try c.decodeIfPresent(Int.self, forKey: .likes)
        // Ghost State's own JSON turns "pipeline_tag" into "pipelineTag" before the keys are looked up.
        let own = try decoder.container(keyedBy: OwnKeys.self)
        pipelineTag = try c.decodeIfPresent(String.self, forKey: .pipelineTag) ?? own.decodeIfPresent(String.self, forKey: .pipelineTag)
        tags = try c.decodeIfPresent([String].self, forKey: .tags)
        func date(_ key: CodingKeys) -> Date? {
            if let s = try? c.decodeIfPresent(String.self, forKey: key) {
                let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
            }
            return try? c.decodeIfPresent(Date.self, forKey: key)
        }
        lastModified = date(.lastModified)
        createdAt = date(.createdAt)
        trendingScore = try? c.decodeIfPresent(Double.self, forKey: .trendingScore)
        libraryName = (try? c.decodeIfPresent(String.self, forKey: .libraryName)) ?? (try? own.decodeIfPresent(String.self, forKey: .libraryName))
        listedBytes = try? c.decodeIfPresent(Int64.self, forKey: .listedBytes)
        parameterCount = try? c.decodeIfPresent(Int64.self, forKey: .parameterCount)
        modelType = try? c.decodeIfPresent(String.self, forKey: .modelType)
        if listedBytes == nil, parameterCount == nil, modelType == nil, let listed = try? Listed(from: decoder) { read(listed) }
        // "gated" is false, or a string such as "auto" / "manual".
        if let b = try? c.decodeIfPresent(Bool.self, forKey: .gated) { gated = b }
        else { gated = (try? c.decodeIfPresent(String.self, forKey: .gated)) != nil }
    }
}

public struct HubFile: Codable, Sendable, Hashable {
    public var path: String
    public var size: Int64
    /// SHA-256 of a large (LFS) file, used to check the download.
    public var sha256: String?
    public init(path: String, size: Int64, sha256: String? = nil) { self.path = path; self.size = size; self.sha256 = sha256 }
}

/// One downloadable choice in a repository: a quantization (all its shards), with a vision
/// projector added when the repo has one.
public struct HubVariant: Codable, Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var quant: String
    public var files: [HubFile]
    /// "mlx" for an MLX model folder (the whole repository is one download); nil for GGUF.
    public var format: String?
    /// For a copy whose file names are also elsewhere in the repository: the folder it downloads
    /// into, inside the model's folder, so it never lands on the other copy. Nil: the model's folder.
    public var folder: String?
    /// How the choice reads in Discover: its quantization, plus the folder when the same file name
    /// is also elsewhere in the repository ("Q4_K_M · recompute-20261205").
    public var label: String {
        let base = quant.isEmpty ? (name as NSString).lastPathComponent : quant
        guard let top = folder?.split(separator: "/").first else { return base }
        return base + " · " + top
    }
    /// `label` without the model's own name in front, for a list under that name: "TQ1_G", not "Loyal-Puli-1.5-30B-TQ1_G".
    public func shortLabel(repo: String) -> String {
        var base = (repo as NSString).lastPathComponent
        for end in ["-GGUF", "-gguf"] where base.hasSuffix(end) { base = String(base.dropLast(end.count)) }
        guard label.lowercased().hasPrefix(base.lowercased() + "-"), label.count > base.count + 1 else { return label }
        return String(label.dropFirst(base.count + 1))
    }
    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    /// Where this choice's files go: the model's folder, or the copy's own folder inside it.
    public func directory(in modelFolder: String) -> String {
        guard let folder else { return modelFolder }
        let parts = folder.split(separator: "/").map(String.init).filter { (p: String) -> Bool in !["", ".", ".."].contains(p) }
        return parts.isEmpty ? modelFolder : modelFolder + "/" + parts.joined(separator: "/")
    }
    public init(name: String, quant: String, files: [HubFile], format: String? = nil, folder: String? = nil) {
        self.name = name; self.quant = quant; self.files = files; self.format = format; self.folder = folder
    }
}

public enum HubError: Error, LocalizedError, Equatable {
    case http(Int, String)
    case needsAccess(String)
    case checksumMismatch(String)
    case incomplete(String)
    case notEnoughSpace(needed: Int64, free: Int64)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .http(let s, let what):
            switch s {
            case 404: return "Hugging Face has no \(what) (it may have been renamed or removed)."
            case 429: return "Hugging Face is limiting requests for a moment. Wait a minute and try again."
            case 500...599: return "Hugging Face is having trouble (HTTP \(s)). Try again shortly."
            case 0: return "Could not reach Hugging Face. Check the internet connection."
            default: return "Hugging Face answered HTTP \(s) for \(what)."
            }
        case .needsAccess(let repo):
            return "\(repo) is gated: accept its terms on its Hugging Face page, and sign in under Settings › Hugging Face (or with `hf auth login`)."
        case .checksumMismatch(let f): return "\(f) did not match its published checksum; the download was discarded. Try again."
        case .incomplete(let f): return "\(f) stopped part way; downloading it again picks up where it left off."
        case .notEnoughSpace(let need, let free):
            return "The download needs \(ByteFormat.disk(need)) of free disk space; \(ByteFormat.disk(free)) is free."
        case .cancelled: return "Cancelled."
        }
    }
}

public enum Hub {
    public static let defaultBase = URL(string: "https://huggingface.co")!

    static func get(_ url: URL, token: String? = nil) async throws -> Data {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.setValue("GhostState/\(ghostStateVersion)", forHTTPHeaderField: "User-Agent")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw HubError.http(status, url.path) }
        return data
    }

    private static let probeCache = ProbeCache()
    private final class ProbeCache: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: [Int]] = [:]
        func get(_ k: String) -> [Int]? { lock.lock(); defer { lock.unlock() }; return items[k] }
        func set(_ k: String, _ v: [Int]) { lock.lock(); defer { lock.unlock() }; items[k] = v }
    }

    /// Reads the start of a GGUF file on Hugging Face (its header, a few MB, not the model) and
    /// returns the tensor types no standard engine reads. Nil when it could not be told (offline,
    /// gated, header longer than the part read): a file is only ever refused on what was seen.
    public static func probeTensorTypes(repo: String, file: HubFile, base: URL = defaultBase, token: String? = nil,
                                        bytes: Int = 24 << 20) async -> [Int]? {
        let key = "\(base.absoluteString)|\(repo)|\(file.path)|\(file.size)"
        if let hit = probeCache.get(key) { return hit }
        let escaped = file.path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
        guard let url = URL(string: "\(base.absoluteString)/\(repo)/resolve/main/\(escaped)") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("GhostState/\(ghostStateVersion)", forHTTPHeaderField: "User-Agent")
        req.setValue("bytes=0-\(bytes - 1)", forHTTPHeaderField: "Range")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let status = (resp as? HTTPURLResponse)?.statusCode, status == 200 || status == 206 else { return nil }
        let tmp = NSTemporaryDirectory() + "ghoststate-probe-\(UUID().uuidString).gguf"
        guard FileManager.default.createFile(atPath: tmp, contents: data.prefix(bytes)) else { return nil }
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        guard let types = GGUFHeader.customTensorTypes(path: tmp, limit: bytes) else { return nil }
        probeCache.set(key, types)
        return types
    }

    /// GGUF model repositories matching `query`, most downloaded first.
    /// An empty query lists all GGUF repositories in that order (used for Discover's starting rows).
    /// `library`: "gguf" (default) or "mlx"; with `anyFormat`, every repository (to show what exists
    /// even when nothing here can run it).
    public static func search(_ query: String, sort: HubSort = .downloads, limit: Int = 25, anyFormat: Bool = false,
                              library: String = "gguf", task: String? = nil, base: URL = defaultBase) async throws -> [HubModel] {
        var c = URLComponents(url: base.appendingPathComponent("api/models"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "sort", value: sort.apiValue), .init(name: "direction", value: "-1"), .init(name: "limit", value: String(limit))]
        if !anyFormat { c.queryItems!.insert(.init(name: "filter", value: library == "mlx" ? "mlx" : library == "muse" ? "muse-inference" : library == "mflux" ? "mflux" : "gguf"), at: 0) }
        // MLX's tag also covers image, speech and other models: keep to ones that write text.
        // `task` picks another kind (text-to-speech, automatic-speech-recognition).
        if !anyFormat, library == "mlx" { c.queryItems!.append(.init(name: "pipeline_tag", value: task ?? "text-generation")) }
        if !query.isEmpty { c.queryItems!.insert(.init(name: "search", value: query), at: 0) }
        for field in ["downloads", "likes", "pipeline_tag", "tags", "gated", "lastModified", "trendingScore", "library_name", "createdAt"] + sizeFields {
            c.queryItems!.append(.init(name: "expand[]", value: field))
        }
        return try JSONDecoder().decode([HubModel].self, from: try await get(c.url!))
    }

    /// What the sizes and the kind of model are read from (HubModel.Listed).
    static let sizeFields = ["gguf", "safetensors", "config", "siblings"]

    /// One repository's facts, whatever its format (for a pasted link).
    public static func model(repo: String, base: URL = defaultBase) async throws -> HubModel {
        try JSONDecoder().decode(HubModel.self, from: try await get(base.appendingPathComponent("api/models/\(repo)")))
    }

    private struct TreeEntry: Decodable {
        struct LFS: Decodable { var oid: String?; var size: Int64? }
        var type: String
        var path: String
        var size: Int64?
        var lfs: LFS?
    }

    /// Every file in a repository (main branch), with sizes and checksums.
    public static func files(repo: String, base: URL = defaultBase, token: String? = nil) async throws -> [HubFile] {
        let url = base.appendingPathComponent("api/models/\(repo)/tree/main")
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "recursive", value: "true")]
        let entries = try JSONDecoder().decode([TreeEntry].self, from: try await get(c.url!, token: token))
        return entries.filter { $0.type == "file" }.map {
            HubFile(path: $0.path, size: $0.lfs?.size ?? $0.size ?? 0, sha256: $0.lfs?.oid)
        }
    }

    /// GGUF choices in a file list: one per quantization (shards together), each with the
    /// repository's vision projector when there is one. Smallest first.
    public static func variants(from files: [HubFile], repo: String? = nil) -> [HubVariant] {
        let ggufs = files.filter { $0.path.hasSuffix(".gguf") }
        if ggufs.isEmpty, files.contains(where: { $0.path.hasSuffix(".pte") }) { return museVariants(from: files) }
        // Whisper models: one file per size and quality.
        let whisper = files.filter { f in
            let n = (f.path as NSString).lastPathComponent.lowercased()
            return n.hasPrefix("ggml-") && n.hasSuffix(".bin") && !n.contains("silero")
        }
        if ggufs.isEmpty, !whisper.isEmpty {
            return whisper.map { HubVariant(name: WhisperCppAdapter.modelName(file: $0.path), quant: Quant.guess($0.path), files: [$0], format: "whisper") }
                .sorted { ($0.totalBytes, $0.name) < ($1.totalBytes, $1.name) }
        }
        // An image model mflux saved: every part in its own folder, all needed.
        if ggufs.isEmpty, files.contains(where: { $0.path == "transformer/0.safetensors" }) {
            let name = repo.map { String($0.split(separator: "/").last ?? Substring($0)) } ?? "mflux"
            let keep = files.filter { f in
                let lower = f.path.lowercased()
                return !lower.hasPrefix("assets/") && lower != ".gitattributes" && ![".png", ".jpg", ".jpeg", ".gif", ".webp"].contains(where: lower.hasSuffix)
            }
            let quant = Quant.guess(name)
            return [HubVariant(name: name, quant: quant.isEmpty ? "mflux" : quant, files: keep.sorted { $0.path < $1.path }, format: "mflux")]
        }
        // An MLX model is a folder: config, tokenizer and safetensors weights, downloaded together.
        if ggufs.isEmpty, files.contains(where: { $0.path == "config.json" }), files.contains(where: { $0.path.hasSuffix(".safetensors") }) {
            let name = repo.map { String($0.split(separator: "/").last ?? Substring($0)) } ?? "MLX"
            let names = Set(files.map(\.path))
            let keep = files.filter { f in
                let lower = f.path.lowercased()
                // Top-level files, plus folders a model needs (Kokoro's voices/), not samples or pictures.
                if f.path.contains("/"), lower.hasPrefix("samples/") || lower.hasPrefix("assets/") || lower.hasPrefix("images/") { return false }
                // A PyTorch copy of a file that is also there as safetensors.
                if lower.hasSuffix(".pt"), names.contains(String(f.path.dropLast(3)) + ".safetensors") { return false }
                return lower != ".gitattributes"
                    && ![".png", ".jpg", ".jpeg", ".gif", ".webp", ".mp4", ".wav", ".mp3", ".flac"].contains(where: lower.hasSuffix)
            }
            let quant = Quant.guess(name)
            return [HubVariant(name: name, quant: quant.isEmpty ? "MLX" : quant, files: keep.sorted { $0.path < $1.path }, format: "mlx")]
        }
        let mmproj = ggufs.filter { ($0.path as NSString).lastPathComponent.lowercased().hasPrefix("mmproj") }
            .min { $0.size < $1.size }   // the smallest projector (usually F16 over F32)
        // A draft model bundled for speculative decoding (DFlash, EAGLE) speeds the model up; it is
        // not a choice of its own, so it comes along with every choice (the smallest, if several).
        let draft = ggufs.filter { isDraft($0.path) }.min { $0.size < $1.size }
        // One choice per file name per folder: a quantization repeated in another folder (a re-upload,
        // a newer recompute) is a separate choice, never added to this one.
        struct Key: Hashable { var folder: String; var name: String }
        var groups: [Key: [HubFile]] = [:]
        for f in ggufs where !(f.path as NSString).lastPathComponent.lowercased().hasPrefix("mmproj")
            && !isAdapter(f.path) && !isDraft(f.path) && !isHelper(f.path) {
            let name = Shards.parse(f.path).map { ($0.name as NSString).lastPathComponent }
                ?? Registry.stripExtension((f.path as NSString).lastPathComponent)
            groups[Key(folder: (f.path as NSString).deletingLastPathComponent, name: name), default: []].append(f)
        }
        // A GGUF a hundredth the size of the repository's largest is a part, not a quality: a
        // steering or ablation file (Pack-of-Pups' 321 KB pups-uncensor.gguf beside 17 GB).
        let largest = groups.values.map { $0.reduce(Int64(0)) { $0 + $1.size } }.max() ?? 0
        groups = groups.filter { $0.value.reduce(Int64(0)) { $0 + $1.size } * 100 >= largest }
        // The plain name goes to the top-level copy, or to the only copy; others carry their folder.
        let folders = Dictionary(grouping: groups.keys, by: \.name)
        return groups.map { key, files in
            let own = (folders[key.name]?.count ?? 0) > 1 && !key.folder.isEmpty ? key.folder : nil
            return HubVariant(name: own.map { $0 + "/" + key.name } ?? key.name, quant: Quant.guess(key.name),
                              files: files.sorted { $0.path < $1.path } + (mmproj.map { [$0] } ?? []) + (draft.map { [$0] } ?? []),
                              folder: own)
        }
        .sorted { ($0.totalBytes, $0.name) < ($1.totalBytes, $1.name) }
    }

    /// Runs `body` again after a network drop (lost connection, timeout, offline for a moment),
    /// waiting 2, 4, 8, 16 s; other errors, and cancelling, end it at once.
    public static func retryingDrops(tries: Int = 5, isCancelled: @Sendable () -> Bool, _ body: () async throws -> Void) async throws {
        var attempt = 0
        while true {
            do { try await body(); return }
            catch let e as URLError where Self.transient.contains(e.code) && attempt + 1 < tries && !isCancelled() {
                attempt += 1
                try? await Task.sleep(nanoseconds: UInt64(1 << attempt) * 1_000_000_000)
            }
        }
    }
    static let transient: Set<URLError.Code> = [.networkConnectionLost, .timedOut, .notConnectedToInternet,
                                                 .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost, .secureConnectionFailed]

    /// A draft model for speculative decoding, by its file name.
    public static func isDraft(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return name.contains("dflash") || name.contains("dspark") || name.contains("eagle") || name.range(of: #"(^|[-_])draft($|[-_.])"#, options: .regularExpression) != nil
    }

    /// Parts of a model that are not a model: multi-token prediction heads (`mtp-*.gguf`, an `MTP/`
    /// folder). No engine here loads them, so they are neither a choice nor part of one.
    static func isHelper(_ path: String) -> Bool {
        let parts = path.lowercased().split(separator: "/")
        return parts.last?.hasPrefix("mtp-") == true || parts.dropLast().contains("mtp")
    }

    /// LoRA adapters and control vectors are not models on their own: they are left out of the choices.
    static func isAdapter(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return name.contains("lora") || name.contains("adapter") || name.contains("control-vector") || name.contains("control_vector")
    }

    /// The Hugging Face token, if the user has signed in (`hf auth login`) or set HF_TOKEN.
    /// Only sent for gated repositories.
    public static func storedToken(environment: [String: String] = ProcessInfo.processInfo.environment,
                                   home: String = NSHomeDirectory()) -> String? {
        if let t = environment["HF_TOKEN"], !t.isEmpty { return t }
        let hfHome = environment["HF_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.cache/huggingface"
        let t = (try? String(contentsOfFile: hfHome + "/token", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return t?.isEmpty == false ? t : nil
    }

    /// Where a repository's files are kept: ~/.ghoststate/models/OWNER/REPO/.
    public static func destination(repo: String, root: String = GhostPaths.modelsDirectory) -> String {
        root + "/" + repo.split(separator: "/").map(String.init).joined(separator: "/")
    }

    /// A Muse ExecuTorch repository has one folder per variant ("metal-int4-text-vision/model.pte" and friends). Only
    /// the Metal ones run on a Mac; each is a download of its own folder, which keeps its place inside the model's
    /// folder (Muse Inference is pointed at that folder). The vision variant carries the image part inside the model.
    static func museVariants(from files: [HubFile]) -> [HubVariant] {
        let folders = Set(files.filter { $0.path.hasSuffix(".pte") }.compactMap { f -> String? in
            let parts = f.path.split(separator: "/")
            return parts.count == 2 && parts[0].hasPrefix("metal-") ? String(parts[0]) : nil
        })
        return folders.sorted().map { folder in
            let mine = files.filter { $0.path.hasPrefix(folder + "/") }.sorted { $0.path < $1.path }
            let vision = folder.localizedCaseInsensitiveContains("vision")
            let bits = folder.contains("int4") ? "INT4" : folder.replacingOccurrences(of: "metal-", with: "").uppercased()
            return HubVariant(name: folder, quant: bits + (vision ? " · reads images" : " · text only"), files: mine, format: "muse")
        }
    }

    /// Where a repository file goes inside the model's folder. GGUF files go flat (a quantization's
    /// folder means nothing once downloaded); other models keep their folders (Kokoro's voices/).
    /// Never outside the folder.
    public static func localPath(_ repoPath: String) -> String {
        let parts = repoPath.split(separator: "/").map(String.init).filter { (p: String) -> Bool in !["", ".", ".."].contains(p) }
        guard let last = parts.last else { return "file" }
        return repoPath.lowercased().hasSuffix(".gguf") ? last : parts.joined(separator: "/")
    }

    /// Downloads `files` from `repo` into `directory`, resuming partial downloads and checking each
    /// large file against its published SHA-256. `progress` gets bytes done and total.
    public static func download(repo: String, files: [HubFile], to directory: String, base: URL = defaultBase,
                                token: String? = storedToken(),
                                progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in },
                                isCancelled: @escaping @Sendable () -> Bool = { false }) async throws -> [String] {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let total = files.reduce(0) { $0 + $1.size }
        let partialBytes = files.reduce(Int64(0)) { $0 + Files.size(atPath: directory + "/" + localPath($1.path) + ".partial") }
        if let free = try? URL(fileURLWithPath: directory).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < total - partialBytes + (1 << 30) {
            throw HubError.notEnoughSpace(needed: total - partialBytes + (1 << 30), free: free)
        }
        var done: Int64 = 0
        var paths: [String] = []
        for file in files {
            let dest = directory + "/" + localPath(file.path)
            try FileManager.default.createDirectory(atPath: (dest as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if Files.isFile(atPath: dest), Files.size(atPath: dest) == file.size {
                done += file.size; progress(done, total); paths.append(dest); continue   // already here
            }
            let url = base.appendingPathComponent("\(repo)/resolve/main/\(file.path)")
            let before = done
            do {
                // A dropped connection on a long download carries on from the partial file (up to 5 tries).
                try await retryingDrops(isCancelled: isCancelled) {
                    try await FileDownload.run(url: url, to: dest, expectedSize: file.size, sha256: file.sha256, token: nil,
                                               progress: { progress(before + $0, total) }, isCancelled: isCancelled)
                }
            } catch HubError.http(let status, _) where (status == 401 || status == 403) {
                guard let token else { throw HubError.needsAccess(repo) }
                do {
                    try await FileDownload.run(url: url, to: dest, expectedSize: file.size, sha256: file.sha256, token: token,
                                               progress: { progress(before + $0, total) }, isCancelled: isCancelled)
                } catch HubError.http(let s, _) where s == 401 || s == 403 {
                    throw HubError.needsAccess(repo)
                }
            }
            done += file.size
            paths.append(dest)
        }
        return paths
    }
}

/// One file, streamed to `<dest>.partial` and renamed when complete and verified.
final class FileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let dest: String
    private let partial: String
    private let expectedSize: Int64
    private let sha256: String?
    private let progress: @Sendable (Int64) -> Void
    private let isCancelled: @Sendable () -> Bool
    private var handle: FileHandle?
    private var hasher = SHA256()
    private var received: Int64 = 0
    private var status = 0
    private var continuation: CheckedContinuation<Void, Error>?
    private var lastReport = Date.distantPast

    private init(dest: String, expectedSize: Int64, sha256: String?, progress: @escaping @Sendable (Int64) -> Void,
                 isCancelled: @escaping @Sendable () -> Bool) {
        self.dest = dest; self.partial = dest + ".partial"; self.expectedSize = expectedSize; self.sha256 = sha256
        self.progress = progress; self.isCancelled = isCancelled
    }

    static func run(url: URL, to dest: String, expectedSize: Int64, sha256: String?, token: String?,
                    progress: @escaping @Sendable (Int64) -> Void, isCancelled: @escaping @Sendable () -> Bool) async throws {
        let d = FileDownload(dest: dest, expectedSize: expectedSize, sha256: sha256, progress: progress, isCancelled: isCancelled)
        try await d.start(url: url, token: token)
    }

    private func start(url: URL, token: String?) async throws {
        // Resume: hash what is already there, then ask for the rest.
        var offset: Int64 = 0
        if Files.isFile(atPath: partial) {
            offset = Files.size(atPath: partial)
            if offset > expectedSize && expectedSize > 0 { try? FileManager.default.removeItem(atPath: partial); offset = 0 }
            else if let h = FileHandle(forReadingAtPath: partial) {
                while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
                try? h.close()
            }
        } else {
            FileManager.default.createFile(atPath: partial, contents: nil)
        }
        received = offset
        if expectedSize > 0 && offset == expectedSize { try finish(); return }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        req.setValue("GhostState/\(ghostStateVersion)", forHTTPHeaderField: "User-Agent")
        if offset > 0 { req.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 7 * 86_400
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            self.continuation = c
            session.dataTask(with: req).resume()
        }
        try finish()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 206 else { completionHandler(.cancel); return }
        if status == 200 && received > 0 {
            // The server ignored the range: start over.
            try? FileManager.default.removeItem(atPath: partial)
            FileManager.default.createFile(atPath: partial, contents: nil)
            hasher = SHA256(); received = 0
        }
        handle = FileHandle(forWritingAtPath: partial)
        _ = try? handle?.seekToEnd()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if isCancelled() { dataTask.cancel(); return }
        do { try handle?.write(contentsOf: data) } catch { dataTask.cancel(); return }
        hasher.update(data: data)
        received += Int64(data.count)
        if Date().timeIntervalSince(lastReport) > 0.25 { lastReport = Date(); progress(received) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        let c = continuation; continuation = nil
        if isCancelled() { c?.resume(throwing: HubError.cancelled); return }
        if status != 200 && status != 206 { c?.resume(throwing: HubError.http(status, task.originalRequest?.url?.lastPathComponent ?? "")); return }
        if let error { c?.resume(throwing: error); return }
        progress(received)
        c?.resume()
    }

    private func finish() throws {
        if expectedSize > 0, Files.size(atPath: partial) != expectedSize {
            throw HubError.incomplete((dest as NSString).lastPathComponent)
        }
        if let want = sha256 {
            let got = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard got == want.lowercased() else {
                try? FileManager.default.removeItem(atPath: partial)
                throw HubError.checksumMismatch((dest as NSString).lastPathComponent)
            }
        }
        try? FileManager.default.removeItem(atPath: dest)
        try FileManager.default.moveItem(atPath: partial, toPath: dest)
    }
}
