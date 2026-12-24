import Foundation

/// What a person chose for one model: how it answers, and how it is kept running. Nil means the
/// default: for answers, what the model's publisher recommends.
public struct ModelTuning: Codable, Sendable, Hashable {
    public var temperature: Double?
    public var topP: Double?
    public var topK: Int?
    /// The longest answer, in tokens.
    public var maxTokens: Int?
    /// How many requests are answered together. Needs a restart of the model.
    public var parallel: Int?
    /// Draft with the model's own part for it, where it has one (oMLX). Needs a restart of the model.
    public var drafting: Bool?
    /// Minutes without requests before it is stopped; 0 never. Nil follows the general setting.
    public var idleMinutes: Int?
    /// Never stopped to make room for another model, nor for being idle.
    public var keepLoaded: Bool?

    public init(temperature: Double? = nil, topP: Double? = nil, topK: Int? = nil, maxTokens: Int? = nil, parallel: Int? = nil, idleMinutes: Int? = nil, keepLoaded: Bool? = nil, drafting: Bool? = nil) {
        self.temperature = temperature; self.topP = topP; self.topK = topK; self.maxTokens = maxTokens; self.parallel = parallel; self.idleMinutes = idleMinutes; self.keepLoaded = keepLoaded; self.drafting = drafting
    }

    public var isEmpty: Bool { { var t = self; if t.keepLoaded == false { t.keepLoaded = nil }; if t.drafting == false { t.drafting = nil }; return t == ModelTuning() }() }

    /// Engines that take a number of requests to answer together.
    public static let parallelEngines: Set<String> = ["llamacpp", "omlx", "rapidmlx", "mlx-vlm"]

    /// Why a value can't be used; nil when all can.
    public var problem: String? {
        if let t = temperature, !(0...2).contains(t) { return "Temperature must be from 0 to 2." }
        if let p = topP, !(p > 0 && p <= 1) { return "Top P must be above 0 and at most 1." }
        if let k = topK, !(0...1000).contains(k) { return "Top K must be from 0 (off) to 1000." }
        if let m = maxTokens, !(1...1_048_576).contains(m) { return "The longest answer must be from 1 to 1M tokens." }
        if let n = parallel, !(1...32).contains(n) { return "Requests at once must be from 1 to 32." }
        if let i = idleMinutes, !(0...10_080).contains(i) { return "The idle time must be from 0 (never) to a week." }
        return nil
    }

    /// Fills in what a chat request leaves open; what the tool sent stays. Ghost State's own Chat always
    /// sends a high answer limit (some engines stop at 512 without one), which is not the person's choice.
    public func fill(_ request: inout [String: JSONValue], tool: String = "") {
        func set(_ key: String, _ value: JSONValue?) {
            if let value, request[key] == nil || request[key] == .null { request[key] = value }
        }
        set("temperature", temperature.map { .number($0) })
        set("top_p", topP.map { .number($0) })
        set("top_k", topK.map { .number(Double($0)) })
        if let maxTokens {
            let sent = ["max_tokens", "max_completion_tokens"].contains { request[$0].map { $0 != .null } ?? false }
            if !sent || tool == RouterChat.clientName { request["max_tokens"] = .number(Double(maxTokens)); request["max_completion_tokens"] = nil }
        }
    }
}
