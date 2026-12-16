import Foundation

/// One request the model router passed to an engine.
public struct RequestRecord: Codable, Sendable, Hashable {
    public var time: Date
    /// The model's name in Ghost State.
    public var model: String
    public var engine: String
    /// Which tool sent it: Claude Code, OpenCode, Python, Chat…
    public var tool: String
    /// "openai" or "anthropic".
    public var api: String
    public var promptTokens: Int?
    public var completionTokens: Int?
    public var seconds: Double
    public var timeToFirstToken: Double?
    /// HTTP status the engine answered with (0: no answer).
    public var status: Int

    public init(time: Date, model: String, engine: String, tool: String, api: String, promptTokens: Int?, completionTokens: Int?,
                seconds: Double, timeToFirstToken: Double?, status: Int) {
        self.time = time; self.model = model; self.engine = engine; self.tool = tool; self.api = api
        self.promptTokens = promptTokens; self.completionTokens = completionTokens; self.seconds = seconds
        self.timeToFirstToken = timeToFirstToken; self.status = status
    }

    /// Generation speed, when it can be worked out.
    public var tokensPerSecond: Double? {
        guard let c = completionTokens, c > 1 else { return nil }
        let gen = seconds - (timeToFirstToken ?? 0)
        return gen > 0 ? Double(c - 1) / gen : nil
    }

    /// Names the tool from its User-Agent (and Ghost State's own header for its chat and compare).
    public static func tool(userAgent: String?, client: String?) -> String {
        if let client, !client.isEmpty { return client }
        let ua = (userAgent ?? "").lowercased()
        if ua.contains("claude-cli") || ua.contains("claude-code") { return "Claude Code" }
        if ua.contains("opencode") { return "OpenCode" }
        if ua.contains("cline") { return "Cline" }
        if ua.contains("codex") { return "Codex" }
        if ua.contains("openai/python") || ua.contains("python") { return "Python" }
        if ua.contains("openai/js") || ua.contains("node") { return "JavaScript" }
        if ua.hasPrefix("curl/") { return "curl" }
        return ua.isEmpty ? "Unknown" : "Other"
    }
}

/// Tokens generated over time, per model, for the Activity chart.
public struct UsageReport: Codable, Sendable, Hashable {
    public struct Bucket: Codable, Sendable, Hashable {
        public var start: Date
        /// Completion tokens per model name.
        public var tokens: [String: Int]
    }
    public var bucketSeconds: Double
    public var buckets: [Bucket]
    public var totalTokens: Int
    public var requests: Int
    public var averageTokensPerSecond: Double?
    public var tokensByModel: [String: Int]
    public var tokensByTool: [String: Int]
    /// Every model and tool seen in the range, for the filter chips (before filtering).
    public var models: [String]
    public var tools: [String]

    /// Buckets `records` from `since` to `until` into `count` equal slices, keeping only the given
    /// models and tools (nil: all).
    public static func make(_ records: [RequestRecord], since: Date, until: Date, count: Int,
                            models: Set<String>?, tools: Set<String>?) -> UsageReport {
        let span = max(1, until.timeIntervalSince(since)), size = span / Double(max(1, count))
        var buckets = (0..<count).map { Bucket(start: since.addingTimeInterval(Double($0) * size), tokens: [:]) }
        var total = 0, n = 0, byModel: [String: Int] = [:], byTool: [String: Int] = [:], speeds: [Double] = []
        for r in records where r.time >= since && r.time <= until {
            guard models.map({ $0.contains(r.model) }) ?? true, tools.map({ $0.contains(r.tool) }) ?? true else { continue }
            let i = min(count - 1, Int(r.time.timeIntervalSince(since) / size))
            let tok = r.completionTokens ?? 0
            buckets[i].tokens[r.model, default: 0] += tok
            total += tok; n += 1; byModel[r.model, default: 0] += tok; byTool[r.tool, default: 0] += tok
            if let s = r.tokensPerSecond { speeds.append(s) }
        }
        let inRange = records.filter { $0.time >= since && $0.time <= until }
        return UsageReport(bucketSeconds: size, buckets: buckets, totalTokens: total, requests: n,
                           averageTokensPerSecond: speeds.isEmpty ? nil : speeds.reduce(0, +) / Double(speeds.count),
                           tokensByModel: byModel, tokensByTool: byTool,
                           models: Array(Set(inRange.map(\.model))).sorted(), tools: Array(Set(inRange.map(\.tool))).sorted())
    }
}

/// Measures one routed request as it passes through: when the first token arrived, how many tokens
/// came back (the engine's own count when it gives one, else one per streamed piece), and stores the
/// result when the request ends.
public final class RequestMeter: @unchecked Sendable {
    private let lock = NSLock()
    private let started = Date()
    private var firstToken: Date?
    private var pieces = 0
    private var prompt: Int?
    private var completion: Int?
    private var done = false
    let model: String, engine: String, tool: String, api: String
    let store: @Sendable (RequestRecord) -> Void

    public init(model: String, engine: String, tool: String, api: String, store: @escaping @Sendable (RequestRecord) -> Void) {
        self.model = model; self.engine = engine; self.tool = tool; self.api = api; self.store = store
    }

    /// Reads one OpenAI streamed chunk (decoded), or a whole non-streamed answer.
    public func observe(_ json: JSONValue) {
        lock.lock(); defer { lock.unlock() }
        if let u = json["usage"], u != .null {
            if let p = u["prompt_tokens"]?.numberValue { prompt = Int(p) }
            if let c = u["completion_tokens"]?.numberValue { completion = Int(c) }
        }
        if case .array(let choices)? = json["choices"], let c = choices.first {
            let d = c["delta"] ?? c["message"]
            let text = d?["content"]?.stringValue ?? d?["reasoning_content"]?.stringValue ?? ""
            let calls: Bool = { if case .array(let a)? = d?["tool_calls"] { return !a.isEmpty }; return false }()
            if !text.isEmpty || calls {
                if firstToken == nil { firstToken = Date() }
                pieces += 1
            }
        }
    }

    /// Reads one raw streamed line (`data: {...}`).
    public func observe(line: String) {
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard payload != "[DONE]", let json = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) else { return }
        observe(json)
    }

    public func finish(status: Int) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        let now = Date()
        let record = RequestRecord(time: started, model: model, engine: engine, tool: tool, api: api, promptTokens: prompt,
                                   completionTokens: completion ?? (pieces > 0 ? pieces : nil),
                                   seconds: now.timeIntervalSince(started),
                                   timeToFirstToken: firstToken.map { $0.timeIntervalSince(started) }, status: status)
        lock.unlock()
        store(record)
    }
}
