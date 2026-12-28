import Foundation

/// Sorts an answer that arrives in pieces into thinking and text, for engines that send a model's thinking
/// inside `<think>` tags as ordinary text. Only an answer that begins with the tag is touched, so an answer
/// about the tag is left as it is.
public struct ThinkTags: Sendable {
    private enum Place { case start, thinking, text }
    private var place = Place.start
    private var held = ""
    /// The white space around the tags is theirs, not the answer's.
    private var trims = false
    public init() {}

    /// What the next piece adds to each. Part of a tag at the end is held until the rest arrives.
    public mutating func take(_ piece: String) -> (thinking: String, text: String) {
        held += piece
        var thinking = "", text = ""
        if place == .start {
            let begin = held.drop(while: \.isWhitespace)
            if begin.hasPrefix("<think>") { held = String(begin.dropFirst(7)); place = .thinking; trims = true }
            else if "<think>".hasPrefix(begin) { return ("", "") }
            else { place = .text }
        }
        if place == .thinking {
            if trims { held = String(held.drop(while: \.isWhitespace)); trims = held.isEmpty }
            if let end = held.range(of: "</think>") {
                thinking = String(held[..<end.lowerBound]); held = String(held[end.upperBound...]); place = .text; trims = true
            } else {
                let keep = Self.partOfTag(at: held)
                thinking = String(held.dropLast(keep)); held = String(held.suffix(keep))
                return (thinking, "")
            }
        }
        if trims { held = String(held.drop(while: \.isWhitespace)); trims = held.isEmpty }
        text = held; held = ""
        return (thinking, text)
    }

    /// What was still held when the answer ended.
    public mutating func finish() -> (thinking: String, text: String) {
        defer { held = "" }
        return place == .thinking ? (held, "") : ("", held)
    }

    private static func partOfTag(at s: String) -> Int {
        for n in stride(from: min(7, s.count), to: 0, by: -1) where "</think>".hasPrefix(s.suffix(n)) { return n }
        return 0
    }
}
