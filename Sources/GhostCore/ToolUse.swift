import Foundation

/// One line of Connect's list: a tool, and what it has done with your models.
public struct ToolUse: Sendable, Hashable, Identifiable {
    /// Nil for a sender Connect has no guide for.
    public var tool: ConnectGuide.Tool?
    public var title: String
    /// Its newest request, answered or not.
    public var newest: RequestRecord?
    /// Its newest request a model answered.
    public var answered: RequestRecord?
    /// Requests on each of the last seven days, today last.
    public var days = [Int](repeating: 0, count: 7)
    public var requestsToday = 0
    public var tokensToday = 0
    public var id: String { tool?.rawValue ?? title }

    public enum Status: Sendable, Hashable { case connected, used(Date), failed, never }
    /// Connected: a model answered it in the last hour, as the sidebar counts it.
    public func status(now: Date) -> Status {
        guard let newest else { return .never }
        if newest.failed { return .failed }
        return now.timeIntervalSince(newest.time) < 3600 ? .connected : .used(newest.time)
    }

    public static let ownTitle = "Ghost State", unnamedTitle = "Apps that don't say who they are"

    /// The tools on this Mac in their own order, then others that have sent something, then Ghost State's own screens.
    /// `chosen` is always in the list. `requests` can be in any order.
    public static func list(installed: [ConnectGuide.Tool], chosen: ConnectGuide.Tool?, requests: [RequestRecord], now: Date) -> [ToolUse] {
        let cal = Calendar.current, today = cal.startOfDay(for: now)
        var byName: [String: ConnectGuide.Tool] = [:]
        for t in ConnectGuide.Tool.allCases { for n in t.requestNames { byName[n] = t } }
        var uses: [String: ToolUse] = [:]
        for r in requests {
            let tool = byName[r.tool]
            let title = tool?.title ?? (r.tool.hasPrefix("Ghost State") ? ownTitle : ["Unknown", "Other", ""].contains(r.tool) ? unnamedTitle : r.tool)
            var u = uses[title] ?? ToolUse(tool: tool, title: title)
            if r.time > u.newest?.time ?? .distantPast { u.newest = r }
            if !r.failed, !r.cancelledByClient, r.time > u.answered?.time ?? .distantPast { u.answered = r }
            if let ago = cal.dateComponents([.day], from: cal.startOfDay(for: r.time), to: today).day, (0..<7).contains(ago) { u.days[6 - ago] += 1 }
            if r.time >= today { u.requestsToday += 1; u.tokensToday += r.completionTokens ?? 0 }
            uses[title] = u
        }
        let known = installed + ConnectGuide.Tool.allCases.filter { !installed.contains($0) && ($0 == chosen || uses[$0.title] != nil) }
        let others = uses.values.filter { $0.tool == nil }.sorted { a, b in
            if (a.title == ownTitle) != (b.title == ownTitle) { return b.title == ownTitle }
            return a.title < b.title
        }
        return known.map { uses[$0.title] ?? ToolUse(tool: $0, title: $0.title) } + others
    }
}
