import CryptoKit
import Foundation

public enum ModelFormat: String, Codable, Sendable, CaseIterable {
    case gguf, safetensors, other
}

public enum ModelSourceKind: String, Codable, Sendable {
    case local, lmstudio, huggingface, ollama, comfyui
}

/// One model found on disk: a single GGUF file, or a Hugging Face repo snapshot folder.
public struct ModelRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var path: String
    public var sizeBytes: Int64
    public var format: ModelFormat
    public var quant: String
    public var source: String
    public var sourceKind: ModelSourceKind
    public var engines: [String]
    public var notes: String
    /// What the model does (text, image, speech…), read from its files.
    public var kind: ModelKind
    /// Architecture named by the files, such as "qwen4moe".
    public var architecture: String
    public var contextLength: Int?
    /// Parameter label such as "35B-A3B", or empty.
    public var parameters: String
    /// Copies of the same model in different formats or quantizations share a group.
    public var group: String
    public var vocabSize: Int?
    /// Memory per token of context, from the model's attention layout.
    public var contextMemory: ContextMemory?
    /// Part of `sizeBytes` that is read sparsely (per-layer embedding tables) and mostly stays on disk.
    public var sparseBytes: Int64?
    /// An MLX model's table of word pieces (Qwen4), a third of its size, which some engines leave on the SSD (EngineMemory.asHeld).
    public var tableBytes: Int64?
    /// Whether Splash itself said it runs this MLX model. Asked once, by the helper: finding out runs a program, and
    /// the app must never wait for one while it draws.
    public var splashRuns: Bool?
    /// GGUF tensor types that no standard engine reads (a fork's own quantization); empty for ordinary files.
    public var customTensorTypes: [Int] = []
    /// The other files of a model split into numbered shards (the first shard is `path`).
    public var parts: [String]
    public var companions: ModelCompanions
    /// Engines that could run this model but are not installed on this Mac. `engines` holds
    /// only installed ones, so nothing is offered, chosen or started on an engine that isn't here.
    public var enginesNotInstalled: [String] = []
    /// Engines that could run this model after its parts are joined into one file.
    public var enginesAfterJoining: [String] = []
    /// The joined one-file copy, if it has been made.
    public var joinedCopyPath: String?

    public init(id: String, name: String, path: String, sizeBytes: Int64, format: ModelFormat, quant: String,
                source: String, sourceKind: ModelSourceKind, engines: [String], notes: String,
                kind: ModelKind = .unknown, architecture: String = "", contextLength: Int? = nil,
                parameters: String = "", group: String = "", vocabSize: Int? = nil, parts: [String] = [],
                companions: ModelCompanions = ModelCompanions()) {
        self.id = id; self.name = name; self.path = path; self.sizeBytes = sizeBytes; self.format = format
        self.quant = quant; self.source = source; self.sourceKind = sourceKind; self.engines = engines; self.notes = notes
        self.kind = kind; self.architecture = architecture; self.contextLength = contextLength
        self.parameters = parameters; self.group = group.isEmpty ? ModelInspector.baseName(name) : group
        self.vocabSize = vocabSize; self.parts = parts; self.companions = companions
    }

    enum CodingKeys: String, CodingKey {
        case id, name, path, sizeBytes, format, quant, source, sourceKind, engines, notes
        case kind, architecture, contextLength, parameters, group, vocabSize, parts, companions
        case enginesAfterJoining, enginesNotInstalled, joinedCopyPath, contextMemory, sparseBytes, tableBytes, splashRuns, customTensorTypes
    }

    /// Fields added after 0.1 decode with defaults, so older helpers still talk to newer apps.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
            path: try c.decode(String.self, forKey: .path), sizeBytes: try c.decode(Int64.self, forKey: .sizeBytes),
            format: try c.decode(ModelFormat.self, forKey: .format), quant: try c.decode(String.self, forKey: .quant),
            source: try c.decode(String.self, forKey: .source), sourceKind: try c.decode(ModelSourceKind.self, forKey: .sourceKind),
            engines: try c.decode([String].self, forKey: .engines), notes: try c.decode(String.self, forKey: .notes),
            kind: try c.decodeIfPresent(ModelKind.self, forKey: .kind) ?? .unknown,
            architecture: try c.decodeIfPresent(String.self, forKey: .architecture) ?? "",
            contextLength: try c.decodeIfPresent(Int.self, forKey: .contextLength),
            parameters: try c.decodeIfPresent(String.self, forKey: .parameters) ?? "",
            group: try c.decodeIfPresent(String.self, forKey: .group) ?? "",
            vocabSize: try c.decodeIfPresent(Int.self, forKey: .vocabSize),
            parts: try c.decodeIfPresent([String].self, forKey: .parts) ?? [],
            companions: try c.decodeIfPresent(ModelCompanions.self, forKey: .companions) ?? ModelCompanions())
        enginesAfterJoining = try c.decodeIfPresent([String].self, forKey: .enginesAfterJoining) ?? []
        enginesNotInstalled = try c.decodeIfPresent([String].self, forKey: .enginesNotInstalled) ?? []
        joinedCopyPath = try c.decodeIfPresent(String.self, forKey: .joinedCopyPath)
        contextMemory = try c.decodeIfPresent(ContextMemory.self, forKey: .contextMemory)
        sparseBytes = try c.decodeIfPresent(Int64.self, forKey: .sparseBytes)
        tableBytes = try c.decodeIfPresent(Int64.self, forKey: .tableBytes)
        splashRuns = try c.decodeIfPresent(Bool.self, forKey: .splashRuns)
        customTensorTypes = try c.decodeIfPresent([Int].self, forKey: .customTensorTypes) ?? []
    }

    public var sizeGB: Double { Double(sizeBytes) / 1e9 }

    /// Why no engine can read this file, when it uses a quantization only a fork knows.
    public var customQuantReason: String? {
        format == .gguf ? GGUFHeader.customQuantReason(customTensorTypes) : nil
    }
}

/// Files that belong with a model and that engines can use alongside it.
public struct ModelCompanions: Codable, Sendable, Hashable {
    /// A separate per-layer embedding ("engram") table, as Qwen4-style GGUF models ship.
    public var engram: String?
    /// A vision projector (mmproj) that lets the model read images.
    public var visionProjector: String?
    /// Ids of draft models that fit this model (same family and vocabulary), best first.
    public var draftIDs: [String]
    /// The files an image model runs with, by what they do (see ImageModelSet): only those found on this Mac.
    public var imageParts: [String: String] = [:]

    enum CodingKeys: String, CodingKey { case engram, visionProjector, draftIDs = "draftIds", imageParts }
    public init(engram: String? = nil, visionProjector: String? = nil, draftIDs: [String] = []) {
        self.engram = engram; self.visionProjector = visionProjector; self.draftIDs = draftIDs
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engram = try c.decodeIfPresent(String.self, forKey: .engram)
        visionProjector = try c.decodeIfPresent(String.self, forKey: .visionProjector)
        draftIDs = try c.decodeIfPresent([String].self, forKey: .draftIDs) ?? []
        imageParts = try c.decodeIfPresent([String: String].self, forKey: .imageParts) ?? [:]
    }
    public var isEmpty: Bool { engram == nil && visionProjector == nil && draftIDs.isEmpty && imageParts.isEmpty }
    /// How much the image model's other files add to it.
    public var imagePartBytes: Int64 { imageParts.values.reduce(0) { $0 + Files.size(atPath: $1) } }
}

/// User-supplied corrections for a model, keyed by path (for example: "this is an image model").
public struct ModelOverride: Codable, Sendable, Hashable {
    public var source: String?
    public var notes: String?
    public var engines: [String]?
    public var kind: ModelKind?
    public init(source: String? = nil, notes: String? = nil, engines: [String]? = nil, kind: ModelKind? = nil) {
        self.source = source; self.notes = notes; self.engines = engines; self.kind = kind
    }
}

/// Where to look for models.
public struct ScanRoots: Codable, Sendable, Hashable {
    public var localDirectories: [String]
    public var huggingFaceCache: String?
    public var lmStudioModels: String?
    /// Ollama's store (`~/.ollama/models`, or $OLLAMA_MODELS).
    public var ollamaModels: String?
    /// ComfyUI `models` folders (each with checkpoints/, loras/, vae/…).
    public var comfyUIModels: [String]
    /// Ghost State's own folder (~/.ghoststate/models): copies it makes and models it downloads.
    public var ghostStateModels: String?
    /// App recipes, whose downloaded checkpoints are listed as models they run.
    public var appRecipes: [AppRecipe] = []

    public init(localDirectories: [String] = [], huggingFaceCache: String? = nil, lmStudioModels: String? = nil,
                ollamaModels: String? = nil, comfyUIModels: [String] = [], ghostStateModels: String? = nil) {
        self.localDirectories = localDirectories
        self.huggingFaceCache = huggingFaceCache
        self.lmStudioModels = lmStudioModels
        self.ollamaModels = ollamaModels
        self.comfyUIModels = comfyUIModels
        self.ghostStateModels = ghostStateModels
    }

    /// All folders Ghost State may scan (and therefore may move models out of).
    public var allFolders: [String] {
        [ghostStateModels].compactMap { $0 } + localDirectories + [huggingFaceCache, lmStudioModels, ollamaModels].compactMap { $0 } + comfyUIModels
    }

    /// The standard locations on this Mac, honouring HF_HUB_CACHE / HF_HOME.
    public static func defaults(home: String = NSHomeDirectory(), environment: [String: String] = ProcessInfo.processInfo.environment) -> ScanRoots {
        let hf: String
        if let c = environment["HF_HUB_CACHE"], !c.isEmpty { hf = c }
        else if let h = environment["HF_HOME"], !h.isEmpty { hf = (h as NSString).appendingPathComponent("hub") }
        else { hf = home + "/.cache/huggingface/hub" }
        let ollama = environment["OLLAMA_MODELS"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.ollama/models"
        return ScanRoots(localDirectories: [], huggingFaceCache: hf, lmStudioModels: home + "/.lmstudio/models",
                         ollamaModels: ollama, comfyUIModels: ComfyUIInstall.modelFolders(home: home),
                         ghostStateModels: home == NSHomeDirectory() ? GhostPaths.modelsDirectory : home + "/.ghoststate/models")
            .with { $0.appRecipes = home == NSHomeDirectory() ? AppRecipes.all() : [] }
    }

    func with(_ change: (inout ScanRoots) -> Void) -> ScanRoots { var c = self; change(&c); return c }
}

public enum Registry {
    /// Finds models in the given roots. Local folders are scanned first, then LM Studio, then the
    /// Hugging Face cache; a file reached twice through symlinks is listed once. Sorted largest first.
    public static func scan(_ roots: ScanRoots, overrides: [String: ModelOverride] = [:]) -> [ModelRecord] {
        var seen = Set<String>()
        var results: [ModelRecord] = []

        func accept(path: String, name: String, format: ModelFormat, quant: String, source: String, kind: ModelSourceKind,
                    metadataPath: String? = nil, size: Int64? = nil, forcedKind: ModelKind? = nil, parts: [String] = []) {
            let real = Files.realPath(path)
            guard seen.insert(real).inserted else { return }
            var meta = ModelInspector.inspect(path: metadataPath ?? path, name: name, format: format)
            if let forcedKind { meta.kind = forcedKind }
            var record = ModelRecord(
                id: modelID(path: path, name: name), name: name, path: path,
                sizeBytes: size ?? Files.size(atPath: path), format: format, quant: quant,
                source: source, sourceKind: kind, engines: [], notes: "",
                kind: meta.kind, architecture: meta.architecture, contextLength: meta.contextLength,
                parameters: meta.parameters, vocabSize: meta.vocabSize, parts: parts)
            record.contextMemory = meta.contextMemory
            record.sparseBytes = meta.sparseBytes
            if format == .safetensors, meta.architecture.hasPrefix("Qwen4") {
                let table = Safetensors.bytes(in: path) { $0.contains(".ngram_embedding.") }
                if table > 0 { record.tableBytes = table }
            }
            record.customTensorTypes = meta.customTensorTypes
            if let o = overrides[path] {
                if let s = o.source { record.source = s }
                if let n = o.notes { record.notes = n }
                if let k = o.kind { record.kind = k }
            }
            // Told by the file itself: other tools' Whisper folders (faster-whisper) have the same kind and format.
            record.engines = overrides[path]?.engines ?? (format == .other && record.kind == .speech && WhisperCppAdapter.isModel(path) ? ["whispercpp"] : engines(for: record.format, kind: record.kind))
            results.append(record)
        }

        // a) Ghost State's own folder, then plain folders: every GGUF file, at any depth.
        for dir in [roots.ghostStateModels].compactMap({ $0 }) + roots.localDirectories where !dir.isEmpty && Files.isDirectory(atPath: dir) {
            for file in Files.walkFiles(dir) {
                let base = (file as NSString).lastPathComponent
                guard base.hasSuffix(".gguf") || base.hasSuffix(".gguf_file") else { continue }
                guard let shard = Shards.parse(file) else {
                    accept(path: file, name: stripExtension(base), format: .gguf, quant: Quant.guess(base), source: "", kind: .local)
                    continue
                }
                guard shard.index == 1 else { continue }   // the first shard stands for the whole model
                let all = Shards.siblings(of: file)
                accept(path: file, name: shard.name, format: .gguf, quant: Quant.guess(base), source: "", kind: .local,
                       size: all.reduce(0) { $0 + Files.size(atPath: $1) }, parts: Array(all.dropFirst()))
            }
        }

        // a0) The same folders: Whisper models for whisper.cpp, one file each.
        for dir in [roots.ghostStateModels].compactMap({ $0 }) + roots.localDirectories where !dir.isEmpty && Files.isDirectory(atPath: dir) {
            for file in Files.walkFiles(dir) where WhisperCppAdapter.isModel(file) {
                let folder = (file as NSString).deletingLastPathComponent
                let repo = folder.hasPrefix(dir + "/") ? String(folder.dropFirst(dir.count + 1)) : ""
                accept(path: file, name: WhisperCppAdapter.modelName(file: file), format: .other, quant: Quant.guess((file as NSString).lastPathComponent),
                       source: repo.split(separator: "/").count == 2 ? "https://huggingface.co/\(repo)" : "", kind: .local, forcedKind: .speech)
            }
        }

        // a1) The same folders: image models mflux saved, each a folder of parts with everything it needs.
        var imageFolders: [String] = []
        for dir in [roots.ghostStateModels].compactMap({ $0 }) + roots.localDirectories where !dir.isEmpty && Files.isDirectory(atPath: dir) {
            for file in Files.walkFiles(dir) where file.hasSuffix("/transformer/0.safetensors") {
                let folder = String(file.dropLast("/transformer/0.safetensors".count))
                guard folder.hasPrefix(dir + "/"), MFluxAdapter.isModel(folder) else { continue }
                imageFolders.append(folder)
                let rel = String(folder.dropFirst(dir.count + 1))
                accept(path: folder, name: rel, format: .safetensors, quant: Quant.guess(rel), source: rel.split(separator: "/").count == 2 ? "https://huggingface.co/\(rel)" : "",
                       kind: .local, size: Files.walkFiles(folder).filter { $0.hasSuffix(".safetensors") }.reduce(Int64(0)) { $0 + Files.size(atPath: $1) })
            }
        }

        // a2) The same folders: MLX models, each a folder with a config.json and safetensors weights
        //     (Discover downloads them to <root>/<owner>/<repo>).
        for dir in [roots.ghostStateModels].compactMap({ $0 }) + roots.localDirectories where !dir.isEmpty && Files.isDirectory(atPath: dir) {
            var configs = Set<String>(), weights = Set<String>()
            for file in Files.walkFiles(dir) {
                let folder = (file as NSString).deletingLastPathComponent
                let base = (file as NSString).lastPathComponent
                if base == "config.json" { configs.insert(folder) }
                if base.hasSuffix(".safetensors") { weights.insert(folder) }
            }
            for folder in configs.intersection(weights).sorted() where !imageFolders.contains(where: { folder.hasPrefix($0 + "/") }) {
                let rel = folder.hasPrefix(dir + "/") ? String(folder.dropFirst(dir.count + 1)) : (folder as NSString).lastPathComponent
                let size = Files.walkFiles(folder).filter { $0.hasSuffix(".safetensors") }.reduce(Int64(0)) { $0 + Files.size(atPath: $1) }
                accept(path: folder, name: rel, format: .safetensors, quant: Quant.guess(rel), source: rel.split(separator: "/").count == 2 ? "https://huggingface.co/\(rel)" : "",
                       kind: .local, size: size)
            }
        }

        // a3) Muse Inference models: a folder per variant, each holding a .pte file (Discover downloads them to
        //     <root>/<owner>/<repo>/<variant>/). The model is the folder that holds the variants.
        for dir in [roots.ghostStateModels].compactMap({ $0 }) + roots.localDirectories where !dir.isEmpty && Files.isDirectory(atPath: dir) {
            let models = Set(Files.walkFiles(dir).filter { $0.hasSuffix(".pte") }
                .map { (($0 as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent })
            for folder in models.sorted() where folder.hasPrefix(dir + "/") {
                let rel = String(folder.dropFirst(dir.count + 1))
                let size = Files.walkFiles(folder).reduce(Int64(0)) { $0 + Files.size(atPath: $1) }
                accept(path: folder, name: rel, format: .other, quant: Quant.guess(rel),
                       source: rel.split(separator: "/").count == 2 ? "https://huggingface.co/\(rel)" : "", kind: .local, size: size, forcedKind: .text)
            }
        }

        // b) LM Studio: <root>/<publisher>/<repo>/<file>.gguf
        if let lms = roots.lmStudioModels, Files.isDirectory(atPath: lms) {
            for publisher in Files.sortedEntries(lms) {
                let pubPath = (lms as NSString).appendingPathComponent(publisher)
                guard Files.isDirectory(atPath: pubPath) else { continue }
                for repo in Files.sortedEntries(pubPath) {
                    let repoPath = (pubPath as NSString).appendingPathComponent(repo)
                    guard Files.isDirectory(atPath: repoPath) else { continue }
                    for file in Files.sortedEntries(repoPath) where file.hasSuffix(".gguf") {
                        let filePath = (repoPath as NSString).appendingPathComponent(file)
                        guard Files.isFile(atPath: filePath) else { continue }
                        var name = stripExtension(file), parts: [String] = [], size: Int64? = nil
                        if let shard = Shards.parse(filePath) {
                            guard shard.index == 1 else { continue }
                            let all = Shards.siblings(of: filePath)
                            name = shard.name; parts = Array(all.dropFirst()); size = all.reduce(0) { $0 + Files.size(atPath: $1) }
                        }
                        accept(path: filePath, name: name, format: .gguf, quant: Quant.guess(file),
                               source: "https://huggingface.co/\(publisher)/\(repo)", kind: .lmstudio, size: size, parts: parts)
                    }
                }
            }
        }

        // c) Hugging Face cache: models--OWNER--REPO/snapshots/<revision>; the newest snapshot is the model.
        if let hf = roots.huggingFaceCache, Files.isDirectory(atPath: hf) {
            for entry in Files.sortedEntries(hf) where entry.hasPrefix("models--") {
                let parts = entry.components(separatedBy: "--")
                guard parts.count >= 3, !parts[1].isEmpty else { continue }
                let owner = parts[1]
                let repo = parts[2...].joined(separator: "--")
                let snapshots = (hf as NSString).appendingPathComponent(entry + "/snapshots")
                let snaps = Files.sortedEntries(snapshots)
                    .map { (snapshots as NSString).appendingPathComponent($0) }
                    .filter { Files.isDirectory(atPath: $0) }
                guard let newest = snaps.max(by: { Files.modificationTime(atPath: $0) < Files.modificationTime(atPath: $1) }) else { continue }
                let files = Files.walkFiles(newest)
                let whisper = files.filter { WhisperCppAdapter.isModel($0) }
                if !whisper.isEmpty {   // a repository of many sizes: each file is a model
                    for file in whisper {
                        accept(path: file, name: WhisperCppAdapter.modelName(file: file), format: .other, quant: Quant.guess((file as NSString).lastPathComponent),
                               source: "https://huggingface.co/\(owner)/\(repo)", kind: .huggingface, forcedKind: .speech)
                    }
                    continue
                }
                let format: ModelFormat = files.contains { $0.hasSuffix(".gguf") } ? .gguf
                    : files.contains { $0.hasSuffix(".safetensors") } ? .safetensors : .other
                var quant = Quant.guess(repo)
                if quant.isEmpty {
                    quant = files.lazy.map { Quant.guess(($0 as NSString).lastPathComponent) }.first { !$0.isEmpty } ?? ""
                }
                accept(path: newest, name: "\(owner)/\(repo)", format: format, quant: quant,
                       source: "https://huggingface.co/\(owner)/\(repo)", kind: .huggingface,
                       forcedKind: files.contains { $0.hasSuffix(".pte") } ? .text : nil)
            }
        }

        // d) Ollama: manifests/<registry>/<namespace>/<model>/<tag> list the blobs that make a model.
        if let store = roots.ollamaModels, Files.isDirectory(atPath: store) {
            for m in OllamaStore.models(in: store) {
                accept(path: m.manifestPath, name: m.name, format: .gguf, quant: Quant.guess(m.name),
                       source: m.namespace == "library" ? "https://ollama.com/library/\(m.model)" : "https://ollama.com/\(m.namespace)/\(m.model)",
                       kind: .ollama, metadataPath: m.weightsPath, size: m.sizeBytes)
            }
        }

        // e) ComfyUI: model files sorted into folders by role.
        for base in roots.comfyUIModels where Files.isDirectory(atPath: base) {
            for (folder, kind) in ComfyUIInstall.folderKinds {
                let dir = base + "/" + folder
                guard Files.isDirectory(atPath: dir) else { continue }
                for file in Files.walkFiles(dir) {
                    let fileName = (file as NSString).lastPathComponent
                    guard [".safetensors", ".gguf", ".ckpt", ".pth", ".sft"].contains(where: { fileName.hasSuffix($0) }) else { continue }
                    accept(path: file, name: stripExtension(fileName), format: fileName.hasSuffix(".gguf") ? .gguf : fileName.hasSuffix(".safetensors") ? .safetensors : .other,
                           quant: Quant.guess(fileName), source: "", kind: .comfyui, forcedKind: kind)
                }
            }
        }

        // f) App recipes: their checkpoints, downloaded into Ghost State's folder, run with the recipe's app.
        if let models = roots.ghostStateModels {
            for recipe in roots.appRecipes {
                let folder = recipe.checkpointDirectory(models: models)
                for c in recipe.checkpoints {
                    let file = folder + "/" + c.file
                    guard Files.isFile(atPath: file) else { continue }
                    let before = results.count
                    accept(path: file, name: "\(recipe.name) · " + stripExtension(c.file), format: .other, quant: "", source: "https://huggingface.co/\(recipe.huggingFace)",
                           kind: .local, forcedKind: recipe.kind)
                    if results.count > before {
                        results[results.count - 1].engines = [recipe.engineID]
                        results[results.count - 1].notes = c.title
                    }
                }
            }
        }

        Companions.attach(&results)
        ImageModelSet.attach(&results, folders: [roots.ghostStateModels].compactMap { $0 } + roots.localDirectories + roots.comfyUIModels)
        return results.sorted { $0.sizeBytes != $1.sizeBytes ? $0.sizeBytes > $1.sizeBytes : $0.name < $1.name }
    }

    /// Which engines can usually load a model. The helper refines this with each adapter's own check.
    public static func engines(for format: ModelFormat, kind: ModelKind = .text) -> [String] {
        switch kind {
        case .image: return ["comfyui"]
        case .text, .unknown: break
        case .speech, .voice: return format == .safetensors ? ["mlx-audio"] : []
        case .embedding, .draft, .component, .threeD: return []
        }
        switch format {
        case .gguf: return ["llama.cpp", "splash"]
        case .safetensors: return ["mlx", "splash"]
        case .other: return []
        }
    }

    /// Stable id: 8 hex chars of SHA-1 of the path, then a readable slug of the name.
    public static func modelID(path: String, name: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        var slug = ""
        var lastDash = false
        for ch in name.lowercased().unicodeScalars {
            if (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") { slug.unicodeScalars.append(ch); lastDash = false }
            else if !lastDash { slug.append("-"); lastDash = true }
        }
        slug = String(slug.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(30))
        return String(digest.prefix(8)) + "-" + slug
    }

    static func stripExtension(_ file: String) -> String {
        for ext in [".gguf_file", ".gguf", ".safetensors", ".ckpt", ".pth", ".sft"] where file.hasSuffix(ext) {
            return String(file.dropLast(ext.count))
        }
        return file
    }
}
