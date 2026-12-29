import Foundation

/// What a model does, which decides the engines that can run it.
public enum ModelKind: String, Codable, Sendable, CaseIterable {
    /// A language model that generates text (possibly with vision input).
    case text
    /// An image generation pipeline (diffusers / ComfyUI style).
    case image
    /// Speech-to-text, such as Whisper or Parakeet.
    case speech
    /// Text-to-speech (reading aloud), such as Kokoro.
    case voice
    /// Text embeddings for search.
    case embedding
    /// A small draft model used to speed up a bigger one (speculative decoding).
    case draft
    /// A part used alongside a model, such as a vision projector or an engram table.
    case component
    /// A model that makes 3D objects (run through an app recipe, such as FLiTo).
    case threeD
    case unknown

    public var label: String {
        switch self {
        case .text: return "Text"
        case .image: return "Image"
        case .speech: return "Speech"
        case .voice: return "Voice"
        case .embedding: return "Embedding"
        case .draft: return "Draft"
        case .component: return "Component"
        case .threeD: return "3D"
        case .unknown: return "Unknown"
        }
    }
}

/// Facts read from the model files themselves.
public struct ModelMetadata: Sendable, Hashable {
    public var kind: ModelKind = .unknown
    /// Architecture as the files name it, such as "qwen4moe" or "Ideogram46Pipeline".
    public var architecture: String = ""
    public var contextLength: Int?
    public var layers: Int?
    /// Parameter count label such as "35B-A3B", when the files say.
    public var parameters: String = ""
    /// Tokenizer vocabulary size. A draft model must match its target's.
    public var vocabSize: Int?
    /// How much memory each token of context takes.
    public var contextMemory: ContextMemory?
    /// Bytes of tensors that are read a few rows at a time (per-layer embedding tables), so most
    /// of them never needs to be in memory.
    public var sparseBytes: Int64?
    /// Tensor types in a GGUF file that no standard GGUF reader knows (made by a fork's own quantizer).
    public var customTensorTypes: [Int] = []
    public init() {}
}

public enum ModelInspector {
    /// What was read from each file, kept while the file is unchanged. Reading every header again took
    /// about a second with 40 models, and a request waits for it whenever the list is a minute old.
    private static let known = LockedBox<[String: ModelMetadata]>([:])

    /// Reads metadata for a model path: a GGUF file, or a folder (Hugging Face snapshot).
    public static func inspect(path: String, name: String, format: ModelFormat) -> ModelMetadata {
        // A folder's own date says nothing about the files in it: read those each time (small JSON files).
        guard Files.isFile(atPath: path) else { return read(path: path, name: name, format: format) }
        let key = "\(path)|\(name)|\(format.rawValue)|\(Files.size(atPath: path))|\(Files.modificationTime(atPath: path))"
        if let m = known.get()[key] { return m }
        let m = read(path: path, name: name, format: format)
        known.update { if $0.count > 2000 { $0 = [:] }; $0[key] = m }
        return m
    }

    private static func read(path: String, name: String, format: ModelFormat) -> ModelMetadata {
        var meta: ModelMetadata
        if Files.isDirectory(atPath: path) {
            meta = inspectFolder(path)
        } else if format == .gguf {
            meta = inspectGGUF(path)
        } else {
            meta = ModelMetadata()
        }
        // File and folder names fill in what the metadata does not say.
        let lower = name.lowercased()
        if path.hasSuffix(".gguf_file") || lower.contains("engram") || lower.hasPrefix("mmproj") {
            meta.kind = .component
        } else if lower.contains("dflash") || lower.contains("eagle") || lower.range(of: #"(^|[-_/])draft($|[-_])"#, options: .regularExpression) != nil {
            meta.kind = .draft
        } else if format == .gguf, ImageModelSet.isImageModel(file: (path as NSString).lastPathComponent) {
            // Image models' GGUF files often name no architecture, or one no language model has.
            meta.kind = .image
        } else if meta.kind == .unknown {
            if lower.contains("whisper") { meta.kind = .speech }
            else if lower.contains("embed") { meta.kind = .embedding }
            else if format == .gguf { meta.kind = .text }
        }
        // A name like "35B-A3B" reads better than GGUF's "256x3.0B", but a draft or component's name
        // describes the model it serves, not its own size.
        let fromName = parameterLabel(in: name)
        switch meta.kind {
        case .draft, .component: if meta.parameters.contains("x") { meta.parameters = "" }
        default: if !fromName.isEmpty { meta.parameters = fromName }
        }
        return meta
    }

    // MARK: Folders

    static func inspectFolder(_ dir: String) -> ModelMetadata {
        var meta = ModelMetadata()
        if MFluxAdapter.isModel(dir) {
            meta.kind = .image; meta.architecture = "mflux"
            return meta
        }
        if let index = readJSON(dir + "/model_index.json") {
            // A diffusers pipeline: a set of models that together make images (or video).
            meta.kind = .image
            meta.architecture = index["_class_name"] as? String ?? "diffusers"
            return meta
        }
        if let config = readJSON(dir + "/config.json") {
            let archs = config["architectures"] as? [String] ?? []
            let modelType = config["model_type"] as? String ?? ""
            meta.architecture = archs.first ?? modelType
            meta.layers = config["num_hidden_layers"] as? Int
            if let text = config["text_config"] as? [String: Any] {
                meta.layers = meta.layers ?? text["num_hidden_layers"] as? Int
                meta.contextLength = text["max_position_embeddings"] as? Int
            }
            meta.contextLength = meta.contextLength ?? config["max_position_embeddings"] as? Int
            meta.vocabSize = config["vocab_size"] as? Int ?? (config["text_config"] as? [String: Any])?["vocab_size"] as? Int
            meta.contextMemory = ContextMemory.fromConfig(config["text_config"] as? [String: Any] ?? config)

            let all = (archs + [modelType]).joined(separator: " ").lowercased()
            let folder = (dir as NSString).lastPathComponent.lowercased()
            if AudioKinds.isVoice(all) || (all.isEmpty && AudioKinds.isVoice(folder)) {
                meta.kind = .voice
            } else if config["alignment_heads"] != nil || AudioKinds.isSpeech(all) || (all.isEmpty && AudioKinds.isSpeech(folder)) {
                meta.kind = .speech
            } else if config["draft_vocab_size"] != nil || all.contains("eagle") || all.contains("dflash") {
                meta.kind = .draft
            } else if archs.contains(where: { $0.hasSuffix("ForCausalLM") || $0.hasSuffix("ForConditionalGeneration") }) {
                meta.kind = .text
            } else if all.contains("bert") || all.contains("embed") {
                meta.kind = .embedding
            } else if !modelType.isEmpty {
                meta.kind = .text
            }
            return meta
        }
        // A folder of GGUF files (rare in the HF cache): read the first.
        if let gguf = Files.walkFiles(dir).first(where: { $0.hasSuffix(".gguf") }) {
            return inspectGGUF(gguf)
        }
        return meta
    }

    static func readJSON(_ path: String) -> [String: Any]? {
        guard Files.isFile(atPath: path), Files.size(atPath: path) < 8_000_000,
              let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: GGUF

    static func inspectGGUF(_ path: String) -> ModelMetadata {
        var meta = ModelMetadata()
        guard let kv = GGUFHeader.read(path: path) else { return meta }
        let arch = kv["general.architecture"]?.stringValue ?? ""
        meta.architecture = arch
        meta.contextLength = kv["\(arch).context_length"]?.intValue
        meta.layers = kv["\(arch).block_count"]?.intValue
        meta.parameters = kv["general.size_label"]?.stringValue ?? ""
        if case .array(let n)? = kv["tokenizer.ggml.tokens"] { meta.vocabSize = Int(n) }
        meta.contextMemory = ContextMemory.fromGGUF(kv, arch: arch)
        if kv["\(arch).embedding_length_per_layer_input"] != nil || kv.keys.contains(where: { $0.hasPrefix("\(arch).ple.") }),
           let layout = try? GGUFMerge.layout(of: path) {
            let sparse = GGUFMerge.slots(layout).filter { $0.info.name.hasPrefix("per_layer_token_embd") }.reduce(Int64(0)) { $0 + Int64($1.length) }
            if sparse > 0 { meta.sparseBytes = sparse }
        }
        meta.customTensorTypes = GGUFHeader.customTensorTypes(path: path) ?? []
        let type = kv["general.type"]?.stringValue ?? ""
        switch true {
        case type == "mmproj" || arch == "clip": meta.kind = .component
        case arch.contains("bert") || kv["\(arch).pooling_type"] != nil: meta.kind = .embedding
        case arch.contains("whisper"): meta.kind = .speech
        case !arch.isEmpty: meta.kind = .text
        default: break
        }
        return meta
    }

    /// "Qwen4-35B-A3B-Fable" → "35B-A3B"; "Llama-3.1-8B" → "8B".
    static func parameterLabel(in name: String) -> String {
        let pattern = #"(?i)(?<![A-Za-z0-9.])(\d+(?:\.\d+)?[BM])(?:-(A\d+(?:\.\d+)?B))?(?![A-Za-z0-9])"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return "" }
        var label = String(name[Range(m.range(at: 1), in: name)!]).uppercased()
        if let r = Range(m.range(at: 2), in: name) { label += "-" + name[r].uppercased() }
        return label
    }

    /// A name for grouping copies of the same model: drops quantization, format and packaging words.
    /// "Ideogram-4.6-dev-MLX-5bit" and "Ideogram-4.6-dev-fp8" both become "ideogram-4.6-dev".
    public static func baseName(_ name: String) -> String {
        var s = (name as NSString).lastPathComponent
        let noise = ["gguf", "mlx", "merged", "fp8", "fp16", "bf16", "fp32", "f16", "f32", "awq", "gptq", "exl2",
                     "imatrix", "instruct-gguf", "dwq"]
        let quantPattern = #"(?i)^(i?q\d(_[a-z0-9]+)*|\d+bit|\d+-bit|mxfp4|nvfp4|ud)$"#
        let parts = s.split(separator: "-").map(String.init)
        let kept = parts.filter { part in
            !noise.contains(part.lowercased()) && part.range(of: quantPattern, options: .regularExpression) == nil
        }
        s = kept.joined(separator: "-")
        return s.lowercased()
    }
}

/// A minimal reader for the key/value section of a GGUF file header. Arrays are skipped,
/// so reading stays fast and small even for files with huge tokenizer vocabularies.
public enum GGUFHeader {
    public enum Value: Sendable, Hashable {
        case int(Int64), uint(UInt64), float(Double), bool(Bool), string(String), array(count: UInt64)
        /// Small whole-number arrays (per-layer settings) are kept; everything else is just counted.
        case intArray([Int64])
        public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
        public var intValue: Int? {
            switch self {
            case .int(let v): return Int(exactly: v)
            case .uint(let v): return Int(exactly: v)
            default: return nil
            }
        }
        /// Per-layer values: an array as is, or one value repeated for every layer.
        public func perLayer(_ layers: Int) -> [Int]? {
            switch self {
            case .intArray(let a): return a.map { Int($0) }
            default: return intValue.map { Array(repeating: $0, count: layers) }
            }
        }
    }

    /// Returns the header's key/value pairs, or nil when the file is not GGUF or is damaged.
    /// Reads at most `limit` bytes.
    public static func read(path: String, limit: Int = 64 << 20) -> [String: Value]? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var r = Reader(handle: handle, limit: limit)
        guard let magic = r.bytes(4), magic == Array("GGUF".utf8),
              let version = r.u32(), (2...3).contains(version),
              r.u64() != nil, let kvCount = r.u64(), kvCount < 100_000 else { return nil }
        var out: [String: Value] = [:]
        for _ in 0..<kvCount {
            guard let key = r.string(), let type = r.u32(), let value = r.value(type: type) else { return nil }
            out[key] = value
        }
        return out
    }

    /// Types above this are PrismML's own (or later forks'); the standard ggml types stop below it.
    public static let highestStandardTensorType: UInt32 = 141

    /// The fork types PrismML's build reads (see PrismMLAdapter), by name.
    public static let prismMLTypes: [Int: String] = [142: "PQ2_0", 143: "PTQ1_0"]

    /// What a file's name says of Loyal's Puli formats: TQ1_G is Loyal's own, PULI_T1 someone else's, which no engine
    /// here reads. Only a hint for lists: opening the model reads the file's own header.
    public enum PuliName { case loyal, other }
    public static func puliName(_ path: String) -> PuliName? {
        let n = (path as NSString).lastPathComponent.uppercased()
        guard n.hasSuffix(".GGUF") else { return nil }
        return n.contains("TQ1_G") ? .loyal : n.contains("PULI_T1") ? .other : nil
    }

    /// Not a tensor type: a mark kept with them for a file whose weights are rotated the way Loyal 6GB's are
    /// ("explicit-post" signs), which only the Loyal build of llama.cpp reads (LoyalAdapter).
    public static let loyalRotation = 10_001

    /// Of a file's fork types, the ones stock llama.cpp and Splash refuse. PTQ1_0 (143) is left out:
    /// current llama.cpp builds know it, so it is tried rather than turned away.
    public static func stockRefuses(_ types: [Int]) -> [Int] { types.filter { $0 == 142 || $0 >= 144 } }

    /// Tensor types in the file that no standard engine reads, sorted (empty for an ordinary file).
    /// Nil when the header could not be read to its end (not GGUF, damaged, or cut short).
    public static func customTensorTypes(path: String, limit: Int = 64 << 20) -> [Int]? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var r = Reader(handle: handle, limit: limit)
        guard let magic = r.bytes(4), magic == Array("GGUF".utf8),
              let version = r.u32(), (2...3).contains(version),
              let tensorCount = r.u64(), let kvCount = r.u64(), kvCount < 100_000, tensorCount < 1_000_000 else { return nil }
        var found = Set<Int>()
        for _ in 0..<kvCount {
            guard let key = r.string(), let type = r.u32(), let value = r.value(type: type) else { return nil }
            if key == "prism.hadamard.sign_mode", value.stringValue == "explicit-post" { found.insert(loyalRotation) }
        }
        for _ in 0..<tensorCount {
            guard r.string() != nil, let dims = r.u32(), dims <= 8 else { return nil }
            for _ in 0..<dims { guard r.u64() != nil else { return nil } }
            guard let type = r.u32(), r.u64() != nil else { return nil }
            if type > highestStandardTensorType { found.insert(Int(type)) }
        }
        return Array(found).sorted()
    }

    /// The plain-words reason standard llama.cpp and Splash will not run a file with these tensor
    /// types, or nil when they might. A PrismML format names the PrismML engine; anything else is a custom build.
    public static func customQuantReason(_ types: [Int]) -> String? {
        let refused = stockRefuses(types)
        guard !refused.isEmpty else { return nil }
        if refused.allSatisfy({ prismMLTypes[$0] != nil }) {
            let names = refused.compactMap { prismMLTypes[$0] }.joined(separator: ", ")
            return "This file is in PrismML's \(names) format. llama.cpp and Splash can't read it; the PrismML engine can."
        }
        if LoyalAdapter.reads(types) {
            return "This file is stored the way Loyal 6GB is, which llama.cpp and Splash can't read. It needs the Loyal llama.cpp engine"
                + (LoyalAdapter().offered ? "." : ", which Ghost State can't install for you yet.")
        }
        if PuliAdapter.reads(types) {
            return "This file is in Loyal's Puli format, which llama.cpp and Splash can't read. It needs the Loyal Puli llama.cpp engine"
                + (PuliAdapter().offered ? "." : ", which Ghost State can't install for you yet.")
        }
        let list = refused.filter { $0 != loyalRotation }.map(String.init).joined(separator: ", ")
        return "This file is in its maker's own format (tensor type \(list)), which no engine here can read. It needs the patched build it was made with, or a copy in a standard format such as Q4_K_M."
    }

    struct Reader {
        let handle: FileHandle
        let limit: Int
        var buffer: [UInt8] = []
        var position = 0
        var consumed = 0

        init(handle: FileHandle, limit: Int) { self.handle = handle; self.limit = limit }

        mutating func bytes(_ n: Int) -> [UInt8]? {
            guard n >= 0, consumed + n <= limit else { return nil }
            while buffer.count - position < n {
                let chunk = (try? handle.read(upToCount: max(1 << 16, n))) ?? nil
                guard let chunk, !chunk.isEmpty else { return nil }
                buffer.removeFirst(position); position = 0
                buffer.append(contentsOf: chunk)
            }
            defer { position += n; consumed += n }
            return Array(buffer[position..<position + n])
        }

        mutating func skip(_ n: UInt64) -> Bool {
            guard n <= UInt64(limit) else { return false }
            var left = Int(n)
            while left > 0 {
                let step = min(left, 1 << 20)
                guard bytes(step) != nil else { return false }
                left -= step
            }
            return true
        }

        mutating func le<T: FixedWidthInteger>(_: T.Type) -> T? {
            guard let b = bytes(MemoryLayout<T>.size) else { return nil }
            // Build the raw bits unsigned, then reinterpret, so negative signed values cannot trap.
            let bits = b.reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            return T(truncatingIfNeeded: bits)
        }
        mutating func u32() -> UInt32? { le(UInt32.self) }
        mutating func u64() -> UInt64? { le(UInt64.self) }

        mutating func string() -> String? {
            guard let n = u64(), n < 1 << 24, let b = bytes(Int(n)) else { return nil }
            return String(decoding: b, as: UTF8.self)
        }

        static func fixedSize(_ type: UInt32) -> Int? {
            switch type {
            case 0, 1, 7: return 1
            case 2, 3: return 2
            case 4, 5, 6: return 4
            case 10, 11, 12: return 8
            default: return nil
            }
        }

        mutating func value(type: UInt32) -> Value? {
            switch type {
            case 0: return le(UInt8.self).map { .uint(UInt64($0)) }
            case 1: return le(Int8.self).map { .int(Int64($0)) }
            case 2: return le(UInt16.self).map { .uint(UInt64($0)) }
            case 3: return le(Int16.self).map { .int(Int64($0)) }
            case 4: return u32().map { .uint(UInt64($0)) }
            case 5: return le(Int32.self).map { .int(Int64($0)) }
            case 6: return u32().map { .float(Double(Float(bitPattern: $0))) }
            case 7: return le(UInt8.self).map { .bool($0 != 0) }
            case 8: return string().map { .string($0) }
            case 10: return u64().map { .uint($0) }
            case 11: return le(Int64.self).map { .int($0) }
            case 12: return u64().map { .float(Double(bitPattern: $0)) }
            case 9:
                guard let inner = u32(), let count = u64() else { return nil }
                let integer: Set<UInt32> = [0, 1, 2, 3, 4, 5, 7, 10, 11]
                if integer.contains(inner), count <= 4096, let size = Self.fixedSize(inner) {
                    var values: [Int64] = []
                    for _ in 0..<count {
                        guard let b = bytes(size) else { return nil }
                        let bits = b.reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                        switch inner {
                        case 1: values.append(Int64(Int8(truncatingIfNeeded: bits)))
                        case 3: values.append(Int64(Int16(truncatingIfNeeded: bits)))
                        case 5: values.append(Int64(Int32(truncatingIfNeeded: bits)))
                        default: values.append(Int64(truncatingIfNeeded: bits))
                        }
                    }
                    return .intArray(values)
                }
                if let size = Self.fixedSize(inner) {
                    guard count <= UInt64(limit), skip(count * UInt64(size)) else { return nil }
                } else if inner == 8 {
                    for _ in 0..<count { guard string() != nil else { return nil } }
                } else {
                    return nil // nested arrays do not occur in practice
                }
                return .array(count: count)
            default:
                return nil
            }
        }
    }
}

/// Telling audio models apart by their architecture (or folder) name.
public enum AudioKinds {
    /// Text-to-speech families mlx-audio runs ("tts" covers most: qwen3_tts, pocket_tts, spark-tts…).
    static let voice = ["kokoro", "tts", "vits", "melo", "voxcpm", "csm", "sesame", "chatterbox", "orpheus",
                        "bark", "marvis", "soprano", "phonon", "omnivoice", "audiodit"]
    /// Speech-to-text families.
    static let speech = ["whisper", "parakeet", "asr", "transcribe", "moonshine", "canary", "sensevoice", "funasr", "voxtral"]

    public static func isVoice(_ name: String) -> Bool {
        let n = name.lowercased()
        return voice.contains { n.contains($0) }
    }
    public static func isSpeech(_ name: String) -> Bool {
        let n = name.lowercased()
        return speech.contains { n.contains($0) }
    }
}
