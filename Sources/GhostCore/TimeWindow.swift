import Foundation

/// The stretch of time a chart shows: the last so many hours, moving with the clock, or a start and an end.
public struct TimeWindow: Hashable, Sendable {
    /// How far back from now; nil for a start picked by hand.
    public var hours: Double?
    public var from: Date
    /// Nil: up to now, whenever that is.
    public var to: Date?

    public static func last(_ hours: Double) -> TimeWindow { TimeWindow(hours: hours, from: .distantPast, to: nil) }
    /// Never shorter than a minute, whichever way round the two are given.
    public static func between(_ a: Date, _ b: Date?) -> TimeWindow {
        guard let b else { return TimeWindow(hours: nil, from: a, to: nil) }
        return TimeWindow(hours: nil, from: min(a, b), to: max(max(a, b), min(a, b).addingTimeInterval(60)))
    }
    public var live: Bool { to == nil }
    public func bounds(now: Date) -> (since: Date, until: Date) {
        let until = to ?? now
        return (hours.map { until.addingTimeInterval(-$0 * 3600) } ?? min(from, until.addingTimeInterval(-60)), until)
    }

    /// Where to mark the time axis: round clock times, `most` at the most, and the seconds between them.
    public static func ticks(since: Date, until: Date, most: Int = 7, calendar: Calendar = .current) -> (at: [Date], step: Double) {
        let span = until.timeIntervalSince(since), day = 86_400.0
        let step = [10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 10_800, 14_400, 21_600, 43_200, day, 2 * day, 5 * day, 10 * day, 30 * day]
            .first { span / $0 <= Double(most) } ?? 90 * day
        let midnight = calendar.startOfDay(for: since)
        var out: [Date] = [], i = 0
        while i < 10_000 {
            // Whole days by the calendar, so a clock change does not shift them off midnight.
            let t = step >= day ? calendar.date(byAdding: .day, value: i * Int(step / day), to: midnight) ?? until
                : midnight.addingTimeInterval(((since.timeIntervalSince(midnight) / step).rounded(.up) + Double(i)) * step)
            if t > until { break }
            if t >= since { out.append(t) }
            i += 1
        }
        return (out, step)
    }
}
