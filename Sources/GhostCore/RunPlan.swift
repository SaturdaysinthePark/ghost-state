import Foundation

/// Which models make room for one about to start. Several stay loaded when they fit together; when
/// they don't, the ones unused longest go first, and never one the person marked Keep loaded.
public enum RunPlan {
    public struct Running: Sendable, Hashable {
        /// The engine's id (a second copy's own: "llamacpp-2").
        public var id: String
        public var modelID: String
        public var modelName: String
        public var bytes: Int64
        public var lastUsed: Date
        public var kept: Bool
        public init(id: String, modelID: String, modelName: String, bytes: Int64, lastUsed: Date, kept: Bool = false) {
            self.id = id; self.modelID = modelID; self.modelName = modelName; self.bytes = bytes; self.lastUsed = lastUsed; self.kept = kept
        }
    }

    /// What is running, from the engines' states. Engines that take none of the memory models
    /// compete for (Apple's model, speech, embeddings) are not part of this.
    public static func running(_ states: [EngineState], tuning: [String: ModelTuning]?, alongside: (String) -> Bool) -> [Running] {
        states.compactMap { e in
            guard let run = e.run, e.status != .stopped, !alongside(e.id) else { return nil }
            return Running(id: e.id, modelID: run.modelID, modelName: run.modelName, bytes: Int64(e.footprintBytes ?? 0),
                           lastUsed: e.lastActive ?? run.startedAt, kept: tuning?[run.modelID]?.keepLoaded == true)
        }
    }

    /// The models to stop before starting `modelID` on `engine`, which needs `needs` bytes.
    /// `copies`: how many models the engine can run at once (1: only one, whatever is kept).
    public static func stops(starting modelID: String, on engine: String, copies: Int, needs: Int64, available: Int64,
                             running: [Running], keepSeveral: Bool) -> [Running] {
        // The same model starts afresh (another context, say), and an engine that runs one model swaps it.
        var must = running.filter { $0.modelID == modelID }
        let here = running.filter { EngineCopy.base($0.id) == engine && $0.modelID != modelID }.sorted { $0.lastUsed < $1.lastUsed }
        must += here.prefix(max(0, here.count - (copies - 1)))
        let others = running.filter { !must.contains($0) && !$0.kept }.sorted { $0.lastUsed < $1.lastUsed }
        guard keepSeveral else { return must + others }

        let spare = needs + FitEstimate.roomToSpare
        var free = available + must.reduce(0) { $0 + $1.bytes }
        var chosen: [Running] = []
        for r in others where free < spare { chosen.append(r); free += r.bytes }
        // Stopping a big one later can make an earlier small one unnecessary: keep that one.
        for r in chosen where free - r.bytes >= spare { chosen.removeAll { $0 == r }; free -= r.bytes }
        return must + chosen
    }
}

/// Another copy of an engine that runs one model per process, so two of its models can be loaded at
/// once. It behaves as the engine does, with an id and port of its own; it is listed only while it runs.
public struct EngineCopy: EngineAdapter {
    public static let most = 4
    let engine: any EngineAdapter
    let number: Int

    init(_ engine: any EngineAdapter, number: Int) { self.engine = engine; self.number = number }

    static func id(_ base: String, _ number: Int) -> String { number == 1 ? base : "\(base)-\(number)" }
    /// The engine a copy belongs to: "llamacpp-2" → "llamacpp". Anything else is itself.
    public static func base(_ id: String) -> String {
        guard let dash = id.lastIndex(of: "-"), let n = Int(id[id.index(after: dash)...]), (2...most).contains(n) else { return id }
        return String(id[..<dash])
    }

    public var id: String { Self.id(engine.id, number) }
    public var displayName: String { "\(engine.displayName) (\(number))" }
    public var defaultPort: Int { engine.defaultPort + 20 * (number - 1) }
    public var startupTimeout: Double { engine.startupTimeout }
    public var healthPath: String { engine.healthPath }
    public var api: EngineAPI { engine.api }
    public var apiPath: String { engine.apiPath }
    public var runsSeveral: Bool { true }
    public var requestKey: String? { engine.requestKey }
    public var hasBuiltInDraft: Bool { engine.hasBuiltInDraft }
    public func detect() -> EngineInstall { engine.detect() }
    public func compatibility(with model: ModelRecord) -> Compatibility { engine.compatibility(with: model) }
    public func servedModelName(for model: ModelRecord) -> String { engine.servedModelName(for: model) }
    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec { try engine.launchSpec(for: model, port: port, options: options) }
    public func browserGuard(port: Int) -> [String] { engine.browserGuard(port: port) }
    public func isReady(port: Int) async throws -> Bool { try await engine.isReady(port: port) }
    public func liveCounters(port: Int) async -> LiveCounters? { await engine.liveCounters(port: port) }
    public func acceptsDraft(_ draft: ModelRecord) -> Bool { engine.acceptsDraft(draft) }
}
