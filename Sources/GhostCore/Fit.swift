import Foundation

/// Memory a model needs per token of context (its key/value cache), split by layer type:
/// full-attention layers grow with the whole context, sliding-window layers stop at their window.
public struct ContextMemory: Codable, Sendable, Hashable {
    public var fullBytesPerToken: Int
    public var slidingBytesPerToken: Int
    public var slidingWindow: Int?

    public init(fullBytesPerToken: Int, slidingBytesPerToken: Int = 0, slidingWindow: Int? = nil) {
        self.fullBytesPerToken = fullBytesPerToken; self.slidingBytesPerToken = slidingBytesPerToken; self.slidingWindow = slidingWindow
    }

    /// Bytes for `tokens` of context, at 16 bits per value.
    public func bytes(context tokens: Int) -> Int64 {
        Int64(fullBytesPerToken) * Int64(tokens) + Int64(slidingBytesPerToken) * Int64(min(tokens, slidingWindow ?? tokens))
    }

    static func fromGGUF(_ kv: [String: GGUFHeader.Value], arch: String) -> ContextMemory? {
        guard let layers = kv["\(arch).block_count"]?.intValue, layers > 0,
              let kvHeads = kv["\(arch).attention.head_count_kv"]?.perLayer(layers), kvHeads.count == layers else { return nil }
        let heads = kv["\(arch).attention.head_count"]?.perLayer(layers)?.first ?? 0
        let width = kv["\(arch).embedding_length"]?.intValue ?? 0
        let keyLength = kv["\(arch).attention.key_length"]?.intValue ?? (heads > 0 ? width / heads : 0)
        let valueLength = kv["\(arch).attention.value_length"]?.intValue ?? keyLength
        guard keyLength > 0 else { return nil }
        // Hybrid models (Qwen3.5/4) use full attention only every Nth layer; the rest keep a fixed-size state.
        let interval = kv["\(arch).full_attention_interval"]?.intValue ?? 1
        let window = kv["\(arch).attention.sliding_window"]?.intValue
        let pattern = window == nil ? nil : kv["\(arch).attention.sliding_window_pattern"]?.perLayer(layers)
        var full = 0, sliding = 0
        for l in 0..<layers where interval <= 1 || (l + 1) % interval == 0 {
            let perToken = kvHeads[l] * (keyLength + valueLength) * 2
            if let pattern, l < pattern.count, pattern[l] != 0 { sliding += perToken } else { full += perToken }
        }
        return ContextMemory(fullBytesPerToken: full, slidingBytesPerToken: sliding, slidingWindow: sliding > 0 ? window : nil)
    }

    static func fromConfig(_ c: [String: Any]) -> ContextMemory? {
        guard let layers = c["num_hidden_layers"] as? Int, let heads = c["num_attention_heads"] as? Int, heads > 0 else { return nil }
        let kvHeads = c["num_key_value_heads"] as? Int ?? heads
        let headDim = c["head_dim"] as? Int ?? ((c["hidden_size"] as? Int ?? 0) / heads)
        guard headDim > 0 else { return nil }
        let perLayer = kvHeads * headDim * 2 * 2
        if let types = c["layer_types"] as? [String], let window = c["sliding_window"] as? Int {
            let slidingLayers = types.filter { $0.contains("sliding") }.count
            return ContextMemory(fullBytesPerToken: (types.count - slidingLayers) * perLayer,
                                 slidingBytesPerToken: slidingLayers * perLayer, slidingWindow: window)
        }
        return ContextMemory(fullBytesPerToken: layers * perLayer)
    }
}

/// Will this model fit in memory right now? Weights + context + working overhead, compared with
/// free memory plus what stopping the current model would free.
public struct FitEstimate: Codable, Sendable, Hashable {
    public enum Verdict: String, Codable, Sendable {
        /// Fits with room to spare.
        case fits
        /// Fits only by compressing or swapping other apps' memory; it will run, perhaps slowly at first.
        case tight
        /// Needs more memory than this Mac can give it.
        case tooBig
    }
    public var weightsBytes: Int64
    public var contextBytes: Int64
    public var overheadBytes: Int64
    public var totalBytes: Int64
    /// Free now, plus what stopping the running model frees.
    public var budgetBytes: Int64
    public var verdict: Verdict
    /// Whether the context figure comes from the model's own layout (false: a rough guess).
    public var contextKnown: Bool
    public var message: String
    /// For an engine that streams weights from the SSD (Splash): the part it reads from disk
    /// instead of holding in memory. Nil or zero when everything is held.
    public var streamedBytes: Int64?
    /// Too big only because of the GPU memory limit, which Settings can raise.
    public var overGPULimit: Bool?

    /// The line between "fits this Mac" and "too big for this Mac": what a model may take and
    /// still leave macOS room, with other apps closed. Discover's list and its card both use it.
    public static func macCanHold(_ totalBytes: Int64, _ memory: MemoryInfo) -> Bool { totalBytes <= memory.modelCeiling }

    /// Too big only for the GPU memory limit: the Mac itself could hold it if the limit were raised.
    public static func overGPULimit(_ totalBytes: Int64, _ memory: MemoryInfo) -> Bool {
        guard let limit = memory.gpuLimitBytes else { return false }
        return totalBytes > Int64(limit) && totalBytes <= Int64(memory.totalBytes) * 85 / 100
    }
    static func limitMessage(_ need: String, _ memory: MemoryInfo) -> String {
        "\(need), more than the \(ByteFormat.memory(Int64(memory.gpuLimitBytes ?? 0))) this Mac lets the GPU use. Raise the GPU memory limit in Settings, or choose a smaller quantization."
    }

    /// What "fits" keeps free beside the model, so it is not squeezed the moment it runs.
    public static let roomToSpare: Int64 = 3 << 29

    /// How much more memory the model needs than is free now: what "Short by" shows.
    public var shortBytes: Int64 { max(0, totalBytes - budgetBytes) }

    /// How much more it needs to fit with room to spare (see `roomToSpare`).
    public var shortOfRoomBytes: Int64 { max(0, totalBytes + Self.roomToSpare - budgetBytes) }

    /// The context Discover judges a download at.
    public static let discoverContext = 16384

    /// What a GGUF download of `fileBytes` needs at Discover's context, as `estimate` counts it
    /// when the model's layout is not known yet.
    /// Whether a download of this size fits in what is free now, with room to spare: Discover's
    /// green mark. The Mac holding it at all (amber) is `macCanHold`.
    public static func fitsNow(fileBytes: Int64, availableBytes: Int64) -> Bool {
        roughNeed(fileBytes: fileBytes) + roomToSpare <= availableBytes
    }

    public static func roughNeed(fileBytes: Int64) -> Int64 {
        fileBytes + Int64(1 << 30) + fileBytes / 50 + Int64(discoverContext) * 128 * 1024
    }

    public static func estimate(model: ModelRecord, contextTokens: Int, options: LaunchOptions = LaunchOptions(),
                                draft: ModelRecord? = nil, memory: MemoryInfo, freedByStopping: Int64,
                                streamsWeights: Bool = false, promptCacheBytes: Int64 = 0) -> FitEstimate {
        // The same rule the running engine's figure uses.
        let weights = EngineMemory.heldWeights(model, engram: model.companions.engram,
                                               projector: options.vision ?? true ? model.companions.visionProjector : nil,
                                               draftBytes: (draft?.sizeBytes ?? 0) + model.companions.imagePartBytes)
        // Speech, voice, image and 3D models keep no context.
        let hasContext = ![.speech, .voice, .image, .threeD].contains(model.kind)
        let context = !hasContext ? 0 : model.contextMemory?.bytes(context: contextTokens)
            ?? Int64(contextTokens) * 128 * 1024   // unknown layout: assume a dense 7–8B-class cache
        // The engine's own working memory, plus its prompt cache where it keeps one (llama.cpp).
        let overhead = Int64(1 << 30) + weights / 50 + max(0, promptCacheBytes)
        var total = weights + context + overhead
        // Free now plus what stopping the running model frees, never more than the Mac has.
        let budget = min(Int64(memory.availableBytes) + max(0, freedByStopping), Int64(memory.totalBytes))
        let ram = Int64(memory.totalBytes)
        // An engine that streams weights from the SSD (Splash) holds at most its memory budget: the
        // cap when one is set, else its automatic one (about the GPU's working set, three quarters
        // of memory). The rest is read from disk as it is needed: slower, but it runs.
        var streamed: Int64 = 0
        if streamsWeights {
            // Splash reads "12G" as 12 × 1024³ bytes, the same gigabytes Ghost State shows memory in.
            let cap = options.memoryLimitGB.flatMap { $0 > 0 ? Int64($0 * 1_073_741_824) : nil } ?? ram * 3 / 4
            streamed = max(0, total - cap)
            total = min(total, cap)
        }
        // Other engines load the whole model whatever limit is set: a limit changes nothing for them.
        let verdict: Verdict
        if streamsWeights {
            // It never runs out: macOS compresses other apps' memory first, then Splash reads more from disk.
            verdict = total + roomToSpare <= budget ? .fits : .tight
        } else if !macCanHold(total, memory) { verdict = .tooBig }
        else if total + roomToSpare <= budget { verdict = .fits }               // 1.5 GB to spare
        else if total <= budget + total / 4 { verdict = .tight }
        else { verdict = .tooBig }
        let gb = { (b: Int64) in ByteFormat.memory(b) }
        // A per-layer lookup table (inside the file or beside it) is read a row at a time: say so, or the
        // "model" figure looks far smaller than the file (MEM-04).
        let table = min(model.sparseBytes ?? 0, model.sizeBytes) + (model.companions.engram.map { Files.size(atPath: $0) } ?? 0)
        let tableNote = table > 1 << 30 ? "; its \(gb(table)) per-layer table is read from disk as needed, not held" : ""
        let need = "Needs about \(gb(total)) in memory (model \(gb(weights))\(hasContext ? ", context \(gb(context))" : ""), working \(gb(overhead)))\(tableNote)"
        var message: String
        switch verdict {
        case .fits: message = "\(need); \(gb(budget)) is free."
        case .tight: message = "\(need) but only \(gb(budget)) is free: macOS will compress or swap other apps' memory, and the first answers may be slow. Closing apps or a shorter context helps."
        case .tooBig: message = overGPULimit(total, memory) ? limitMessage(need, memory) : !macCanHold(total, memory)
            ? "\(need), more than this Mac's \(ByteFormat.macMemory(UInt64(ram))) can hold. Choose a smaller quantization or context\(model.engines.contains("splash") ? ", or set a memory limit for Splash" : "")."
            : "\(need) but only \(gb(budget)) is free. Close other apps, choose a shorter context, or a smaller model."
        }
        if streamed > 0 {
            message = "Splash holds about \(gb(total)) in memory and reads the other \(gb(streamed)) of the model from disk as it runs, so it answers more slowly than if all of it fitted. "
                + (verdict == .fits ? "\(gb(budget)) is free." : "Only \(gb(budget)) is free, so macOS compresses other apps' memory first.")
        } else if streamsWeights, verdict == .tight {
            message = "\(need) but only \(gb(budget)) is free: macOS will compress other apps' memory, and Splash reads from disk what doesn't fit."
        }
        var result = FitEstimate(weightsBytes: weights, contextBytes: context, overheadBytes: overhead, totalBytes: total,
                           budgetBytes: budget, verdict: verdict, contextKnown: !hasContext || model.contextMemory != nil, message: message,
                           streamedBytes: streamed > 0 ? streamed : nil)
        if verdict == .tooBig, overGPULimit(total, memory) { result.overGPULimit = true }
        return result
    }
}
