import GhostCore
import SwiftUI

/// Connect's list of tools: whether each is connected, what it last used, and how much. A click sets one up underneath.
struct ToolList: View {
    @Environment(AppModel.self) private var app
    let installed: [ConnectGuide.Tool]
    let selected: ConnectGuide.Tool
    /// OpenCode's settings already list Ghost State's models.
    let inOpenCode: Bool
    let choose: (ConnectGuide.Tool) -> Void
    @State private var narrow = false
    @State private var hovering: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { time in
            let uses = ToolUse.list(installed: installed, chosen: selected, requests: app.requests, now: time.date)
            let most = uses.flatMap(\.days).max() ?? 0
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 12) {
                    Text("Your tools").font(.headline)
                    Spacer()
                    let hidden = ConnectGuide.Tool.allCases.filter { t in !uses.contains { $0.tool == t } }
                    if !hidden.isEmpty {
                        Text("Not on this Mac").font(.callout).foregroundStyle(Spectral.inkSecondary)
                        Dropdown(options(hidden), selection: Binding(get: { "" }, set: { if let t = ConnectGuide.Tool(rawValue: $0) { choose(t) } }),
                                 placeholder: "Choose from \(hidden.count) more")
                            .frame(maxWidth: 220)
                    }
                }
                .padding(.bottom, 6)
                cells(icon: Color.clear.frame(height: 1), name: Text("Tool"), status: Text("Status"), model: Text("Last model"), days: Text("Last 7 days"), today: Text("Today"), action: Text(""))
                    .font(.caption.weight(.semibold)).foregroundStyle(Spectral.inkTertiary)
                    .padding(.horizontal, 10)
                    .accessibilityHidden(true)
                ForEach(uses) { u in
                    Rectangle().fill(Spectral.hairline).frame(height: 1)
                    if let t = u.tool {
                        Button { choose(t) } label: { row(u, most: most, now: time.date) }
                            .buttonStyle(.plain)
                            .onHover { hovering = $0 ? u.id : hovering == u.id ? nil : hovering }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(t == selected ? [.isButton, .isSelected] : .isButton)
                            .accessibilityHint("Shows how to set up \(t.title)")
                    } else {
                        row(u, most: most, now: time.date).accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .spectralCard(padding: 18)
        .onGeometryChange(for: Bool.self) { $0.size.width < 820 } action: { narrow = $0 }
    }

    /// Every other tool, by group.
    private func options(_ tools: [ConnectGuide.Tool]) -> [Dropdown<String>.Option] {
        ConnectGuide.Tool.Group.allCases.flatMap { group in
            let these = tools.filter { $0.group == group }
            return these.enumerated().map { i, t in Dropdown<String>.Option(value: t.rawValue, title: "\(t.title)  ·  \(group.rawValue)", dividerAfter: i == these.count - 1) }
        }
    }

    private func cells(icon: some View, name: some View, status: some View, model: some View, days: some View, today: some View, action: some View) -> some View {
        HStack(spacing: 10) {
            icon.frame(width: 24)
            name.frame(width: narrow ? 118 : 150, alignment: .leading)
            status.frame(width: narrow ? 112 : 136, alignment: .leading)
            // A cell can be empty, and must keep its place all the same.
            ZStack(alignment: .leading) { Color.clear.frame(height: 1); model }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            days.frame(width: 7 * ToolDays.day, alignment: .leading)
            today.frame(width: 80, alignment: .leading)
            ZStack(alignment: .trailing) { Color.clear.frame(height: 1); action }.frame(width: 84, alignment: .trailing)
        }
    }

    private func row(_ u: ToolUse, most: Int, now: Date) -> some View {
        let on = u.tool == selected
        return cells(
            icon: Image(systemName: u.tool?.symbol ?? (u.title == ToolUse.ownTitle ? "circle.hexagongrid" : "questionmark")).foregroundStyle(on ? Spectral.cobalt : Spectral.inkSecondary).accessibilityHidden(true),
            name: Text(u.title).font(.callout.weight(.semibold)).lineLimit(2)
                .help(u.tool?.summary ?? (u.title == ToolUse.ownTitle ? "Its own Chat, Compare, Images and Transcribe" : u.title == ToolUse.unnamedTitle ? "Requests that did not carry the name of an app" : "Sent requests to your address")),
            status: status(u, now: now),
            model: model(u, now: now),
            days: ToolDays(days: u.days, most: most),
            today: Text(u.requestsToday == 0 ? "—" : u.tokensToday > 0 ? "\(compact(u.tokensToday)) tokens" : "\(u.requestsToday) request\(u.requestsToday == 1 ? "" : "s")")
                .font(.callout).monospacedDigit().foregroundStyle(u.requestsToday == 0 ? Spectral.inkTertiary : Spectral.inkSecondary).lineLimit(1).fixedSize()
                .help(u.requestsToday == 0 ? "Nothing today" : "\(u.requestsToday) request\(u.requestsToday == 1 ? "" : "s"), \(u.tokensToday.formatted()) tokens written today"),
            action: Group {
                if on { Text("Shown below").font(.caption.weight(.semibold)).foregroundStyle(Spectral.cobalt) }
                else if u.tool != nil {
                    Text("Set up").font(.callout.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Spectral.inset))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Spectral.hairline))
                }
            })
            .padding(.horizontal, 10).padding(.vertical, 8).frame(minHeight: 44)
            .background(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous).fill(on ? Spectral.cobalt.opacity(0.10) : hovering == u.id ? Spectral.inset : .clear))
            .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous).strokeBorder(on ? Spectral.cobalt : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
    }

    @ViewBuilder private func status(_ u: ToolUse, now: Date) -> some View {
        switch u.status(now: now) {
        case .connected: mark("Connected", dot: Spectral.mint, Spectral.ok).help("A model answered it in the last hour")
        case .used(let d): mark("Used " + day(d, now), dot: Spectral.inkTertiary, Spectral.inkSecondary).help(d.formatted(date: .complete, time: .shortened))
        case .failed: mark("Last one failed", dot: Spectral.amber, Spectral.amber).help(u.newest?.error ?? "The engine answered with HTTP \(u.newest?.status ?? 0)")
        case .never:
            if u.tool == .openCode, inOpenCode { mark("Added", dot: Spectral.inkTertiary, Spectral.inkSecondary).help("Ghost State is in its settings. No requests from it yet.") }
            else { mark("No requests yet", dot: Spectral.inkTertiary.opacity(0.4), Spectral.inkTertiary).help("None in the last 30 days, which is as far back as Ghost State remembers") }
        }
    }

    private func mark(_ text: String, dot: Color, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 7, height: 7)
            Text(text).font(.callout).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.85)
        }
    }

    private func day(_ d: Date, _ now: Date) -> String {
        let cal = Calendar.current
        if cal.isDate(d, inSameDayAs: now) { return "today" }
        let ago = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 0
        return ago == 1 ? "yesterday" : ago < 7 ? d.formatted(.dateTime.weekday(.wide)) : d.formatted(.dateTime.month(.abbreviated).day())
    }

    @ViewBuilder private func model(_ u: ToolUse, now: Date) -> some View {
        if let r = u.answered {
            let name = Text(ModelNames.title(name: r.model)).font(.callout).lineLimit(1).truncationMode(.middle)
            let when = Text(now.timeIntervalSince(r.time) < 60 ? "just now" : r.time.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                .font(.caption).foregroundStyle(Spectral.inkTertiary).lineLimit(1)
            VStack(alignment: .leading, spacing: 1) { name; when }.help(r.model)
        }
    }

    private func compact(_ n: Int) -> String { n.formatted(.number.notation(.compactName).precision(.significantDigits(1...2))) }
}

/// A tool's last seven days: a small dotted column a day, all tools to one scale.
private struct ToolDays: View {
    let days: [Int]
    let most: Int
    static let day: CGFloat = 15
    var body: some View {
        Canvas { g, _ in
            for (i, n) in days.enumerated() {
                let lit = n == 0 ? 0 : max(1, Int((Double(n) / Double(max(1, most)) * 6).rounded()))
                for row in 0..<6 { for col in 0..<3 {
                    let at = CGRect(x: CGFloat(i) * Self.day + CGFloat(col) * 4, y: 21 - CGFloat(row) * 4, width: 2.6, height: 2.6)
                    g.fill(Path(at), with: .color(row < lit ? Spectral.mint : Spectral.inkTertiary.opacity(0.18)))
                } }
            }
        }
        .frame(width: 7 * Self.day, height: 24)
        .help(days.allSatisfy { $0 == 0 } ? "No requests in the last 7 days" : "Requests a day, today last: " + days.map(String.init).joined(separator: ", "))
        .accessibilityElement()
        .accessibilityLabel("\(days.reduce(0, +)) requests in the last 7 days")
    }
}

extension ConnectGuide.Tool {
    var symbol: String {
        switch self {
        case .claudeCode: "asterisk"
        case .openCode: "terminal"
        case .aider: "person.2"
        case .goose: "bird"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .xcode: "hammer"
        case .zed: "bolt"
        case .vscode: "square.split.2x1"
        case .continueDev: "arrow.right.circle"
        case .cline: "curlybraces"
        case .roo: "hare"
        case .openWebUI: "globe"
        case .jan: "bubble.left.and.text.bubble.right"
        case .raycast: "command"
        case .python: "doc.text"
        case .llm: "text.cursor"
        case .curl: "network"
        }
    }
}
