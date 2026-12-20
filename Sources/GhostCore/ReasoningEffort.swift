import Foundation

/// Tools send `reasoning_effort` from their own list (OpenCode's "Medium"), but a model's chat
/// template may accept only some levels; llama.cpp then refuses every request with HTTP 400
/// ("reasoning_effort "medium" is not supported by the chat template, supported levels: low, high, xhigh").
/// The router moves such a request to the nearest level the model accepts.
public enum ReasoningEffort {
    /// Levels from least to most thinking.
    static let order = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// The levels an engine's refusal lists, or nil when the error is about something else.
    public static func supported(inError text: String) -> [String]? {
        guard text.contains("reasoning_effort"), let r = text.range(of: "supported levels:") else { return nil }
        var rest = text[r.upperBound...]
        if let end = rest.firstIndex(where: { "\"}\n".contains($0) }) { rest = rest[..<end] }
        let levels = rest.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) }.filter { !$0.isEmpty }
        return levels.isEmpty ? nil : levels
    }

    /// The accepted level closest to `level`, the higher one on a tie (asking for more thought than
    /// meant costs time; less can cost the answer). Nil when either is not a known level.
    public static func nearest(_ level: String, in accepted: [String]) -> String? {
        guard let want = order.firstIndex(of: level.lowercased()) else { return nil }
        let known = accepted.compactMap { a in order.firstIndex(of: a.lowercased()).map { (a, $0) } }
        return known.min { a, b in
            let da = abs(a.1 - want), db = abs(b.1 - want)
            return da != db ? da < db : a.1 > b.1
        }?.0
    }

    /// `body` with its `reasoning_effort` moved to an accepted level, or nil when nothing changes.
    public static func adjusted(_ body: JSONValue, accepted: [String]) -> JSONValue? {
        guard case .object(var json) = body, let e = json["reasoning_effort"]?.stringValue,
              !accepted.contains(e), let n = nearest(e, in: accepted) else { return nil }
        json["reasoning_effort"] = .string(n)
        return .object(json)
    }

    /// An engine's error message from its JSON body ({"error":{"message":…}}), else the text itself.
    public static func message(inBody text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let json = trimmed.hasPrefix("data:") ? String(trimmed.dropFirst(5)) : trimmed
        if let j = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)),
           let m = j["error"]?["message"]?.stringValue ?? j["error"]?.stringValue ?? j["message"]?.stringValue { return m }
        return trimmed
    }
}
