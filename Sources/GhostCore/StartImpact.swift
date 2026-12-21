import Foundation

/// How fast a model will answer here: measured when it has been, else estimated from how fast this
/// Mac runs its other models. Generating each token reads the model's active weights once, so speed
/// is roughly this Mac's effective memory bandwidth divided by those bytes.
public struct SpeedEstimate: Codable, Sendable, Hashable {
    public enum Source: String, Codable, Sendable {
        /// A benchmark of this model on this engine.
        case measured
        /// Answers this model gave tools through the router.
        case observed
        /// Worked out from other models' measurements on this Mac.
        case estimated
    }
    public var low: Double
    public var high: Double
    public var source: Source
    public var date: Date?

    public var text: String {
        low == high || high - low < 2 ? String(format: "%.0f tok/s", low) : String(format: "%.0f–%.0f tok/s", low, high)
    }

    /// Bytes read per generated token: all the weights for a dense model, the active share for a
    /// mixture of experts ("35B-A3B" reads about 3/35 of them).
    public static func activeBytes(_ m: ModelRecord) -> Int64? {
        let weights = m.sizeBytes - (m.sparseBytes ?? 0)
        guard weights > 0 else { return nil }
        let (total, active) = HubFacts.parameters(in: m.parameters.isEmpty ? m.name : m.parameters + " " + m.name)
        if let total, let active, total > 0, active < total { return Int64(Double(weights) * active / total) }
        return weights
    }

    public static func estimate(model: ModelRecord, engineID: String, models: [ModelRecord],
                                benchmarks: [BenchmarkResult], requests: [RequestRecord]) -> SpeedEstimate? {
        if let b = benchmarks.filter({ $0.modelID == model.id && $0.engineID == engineID }).max(by: { $0.date < $1.date }) {
            return SpeedEstimate(low: b.tokensPerSecond, high: b.tokensPerSecond, source: .measured, date: b.date)
        }
        let seen = requests.filter { $0.model == model.name }.compactMap(\.tokensPerSecond).sorted()
        if seen.count >= 3 {
            return SpeedEstimate(low: seen[seen.count / 4], high: seen[seen.count * 3 / 4], source: .observed, date: requests.first?.time)
        }
        // Speculative engines (Splash) run faster than bandwidth alone suggests: only trust their own measurements.
        guard engineID != "splash", let bytes = activeBytes(model), bytes > 0 else { return nil }
        let byID = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let rates: [Double] = benchmarks.filter { $0.engineID != "splash" }.compactMap { b in
            guard let m = byID[b.modelID], let a = activeBytes(m) else { return nil }
            return b.tokensPerSecond * Double(a)   // effective bytes per second
        }.sorted()
        guard !rates.isEmpty else { return nil }
        let rate = rates[rates.count / 2]
        let mid = rate / Double(bytes)
        return SpeedEstimate(low: mid * 0.75, high: mid * 1.15, source: .estimated, date: nil)
    }
}

/// What starting a model will do: memory before and after, what stops, speed, and load time.
public struct StartImpact: Sendable, Hashable {
    public var fit: FitEstimate
    /// Memory left once it runs (negative: what macOS must compress or swap from other apps).
    public var leftBytes: Int64
    /// The model that will be stopped first, and what that frees.
    public var stops: (name: String, bytes: Int64)?
    public var speed: SpeedEstimate?
    /// Seconds to load: the last start's time when known, else the weights read at about 2.5 GB/s.
    public var loadSeconds: Double
    public var loadMeasured: Bool

    public static func == (a: StartImpact, b: StartImpact) -> Bool {
        a.fit == b.fit && a.leftBytes == b.leftBytes && a.stops?.name == b.stops?.name && a.speed == b.speed && a.loadSeconds == b.loadSeconds
    }
    public func hash(into h: inout Hasher) { h.combine(fit); h.combine(leftBytes); h.combine(loadSeconds) }

    public static func make(fit: FitEstimate, model: ModelRecord, stopping: (name: String, bytes: Int64)?, speed: SpeedEstimate?,
                            lastStart: Double?) -> StartImpact {
        StartImpact(fit: fit, leftBytes: fit.budgetBytes - fit.totalBytes, stops: stopping, speed: speed,
                    loadSeconds: lastStart ?? max(3, Double(fit.weightsBytes) / 2.5e9 + 3), loadMeasured: lastStart != nil)
    }
}

/// The engine and context a model starts with when nobody said. The app's model panel, the
/// router and `ghoststate start` all use this, so a model runs the same wherever it is started.
public struct LaunchDefaults: Codable, Sendable, Hashable {
    public var engineID: String?
    public var contextTokens: Int
    enum CodingKeys: String, CodingKey { case engineID = "engineId", contextTokens }
    public init(engineID: String?, contextTokens: Int) { self.engineID = engineID; self.contextTokens = contextTokens }

    /// The engine saved for this model, else the fastest benchmarked, else the preferred one
    /// (EngineChoice); the context saved for this model, else the router's (32K), never more than
    /// the model holds.
    public static func choose(for model: ModelRecord, config: GhostConfig, benchmarks: [BenchmarkResult]) -> LaunchDefaults {
        let wanted = config.routerModelContext?[model.id] ?? config.routerContextTokens ?? 32768
        return LaunchDefaults(engineID: EngineChoice.preferred(for: model, saved: config.routerEngines, benchmarks: benchmarks),
                              contextTokens: model.contextLength.map { min(wanted, $0) } ?? wanted)
    }
}

/// Which engine starts a model when nobody said: the person's saved choice, else the engine that
/// ran it fastest in a benchmark here, else Splash where it can (it streams weights under a memory
/// cap and drafts tokens ahead, so it is usually both faster and lighter), else the first that can.
public enum EngineChoice {
    /// `splashRuns`: whether Splash itself says it runs an MLX model.
    public static func preferred(for model: ModelRecord, saved: [String: String]?, benchmarks: [BenchmarkResult], splashRuns: (ModelRecord) -> Bool = SplashAdapter.confirms) -> String? {
        if let s = saved?[model.id], model.engines.contains(s) { return s }
        if let best = benchmarks.filter({ $0.modelID == model.id && model.engines.contains($0.engineID) })
            .max(by: { $0.tokensPerSecond < $1.tokensPerSecond }) { return best.engineID }
        // A file in PrismML's PTQ1_0 format is tried on the PrismML build first: stock llama.cpp may refuse it.
        // Answers the images API and the app's own screens; ComfyUI is a page of its own.
        if model.kind == .image, let e = model.engines.first(where: ImageModelSet.engines.contains) { return e }
        if model.customTensorTypes.contains(143), model.engines.contains("prismml") { return "prismml" }
        // Splash is the default for GGUF, and for the few MLX models it says it runs: it drafts, and keeps Qwen4's
        // big table on the SSD, where MLX runs out of memory. Other MLX folders go to the MLX engine.
        if model.format == .safetensors, model.engines.contains("splash"), splashRuns(model) { return "splash" }
        // Ones that also take pictures or sound go to MLX Vision, when it is here: MLX would run them as text only.
        if model.format == .safetensors, model.engines.contains("mlx-vlm") { return "mlx-vlm" }
        if model.format == .safetensors, model.engines.contains("mlx") { return "mlx" }
        if model.engines.contains("splash") { return "splash" }
        return model.engines.first
    }
}
