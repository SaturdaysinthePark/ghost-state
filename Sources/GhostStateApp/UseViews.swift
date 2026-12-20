import GhostCore
import SwiftUI

// MARK: - Connect

/// Point coding tools and scripts at Ghost State: the address up top, then a guided setup (pick a
/// tool, pick a model, paste, see it connect), the tools already using it, and the router's settings.
struct ConnectView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("connectTool") private var toolID = ConnectGuide.Tool.claudeCode.rawValue
    /// Whether the tool was picked by hand; until then Connect opens on the first tool found on this Mac.
    @AppStorage("connectToolChosen") private var toolChosen = false
    @State private var installedTools: [ConnectGuide.Tool] = []
    @State private var modelName = ""
    /// When setup began: "Check it works" counts requests from then on (a tool or model picked now,
    /// or the last ten minutes when the screen opens), never yesterday's.
    @State private var setupSince = Date().addingTimeInterval(-600)

    private var models: [ModelRecord] { app.textModels }
    private var tool: ConnectGuide.Tool { ConnectGuide.Tool(rawValue: toolID) ?? .claudeCode }
    private var address: String { "\(ConnectGuide.baseURL(port: app.routerPort))/v1" }
    private var context: Int { app.router.routerContextTokens ?? 32768 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                addressCard
                setupCard
                ConnectedTools()
                // The router's own settings live in Settings › Router (UX K2).
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3").foregroundStyle(Spectral.inkTertiary)
                    Text("Port, network sharing, context and which model answers unknown names:").foregroundStyle(Spectral.inkSecondary)
                    SettingsLink { Text("Router Settings…") }.buttonStyle(.link)
                }
                .font(.callout)
                .padding(.horizontal, 4)
            }
            .padding(Spectral.pageInset)
            .frame(maxWidth: Spectral.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Connect")
        .onAppear {
            if modelName.isEmpty || !models.contains(where: { $0.name == modelName }) {
                // The running model, else the largest that fits (tools do better with bigger models).
                let fitting = models.filter { app.fit($0, context: context, options: LaunchOptions(contextTokens: context))?.verdict == .fits }
                modelName = app.runningEngine?.run?.modelName ?? fitting.max { $0.sizeBytes < $1.sizeBytes }?.name ?? models.first?.name ?? ""
            }
        }
        .task {
            let found = await Task.detached { ConnectGuide.Tool.detected() }.value
            installedTools = found
            if !toolChosen, let first = found.first { toolID = first.rawValue }
        }
        .task {
            // Keep "Check it works" and the connected tools current while this screen is open.
            while !Task.isCancelled {
                await app.refreshActivity()
                try? await Task.sleep(for: .seconds(4))
            }
        }
        // Picking a tool or a model starts setup over: only what arrives from then on counts.
        .onChange(of: toolID) { setupSince = Date() }
        .onChange(of: modelName) { old, _ in if !old.isEmpty { setupSince = Date() } }
    }

    /// Every other tool, by group, for the "Something else" menu.
    private func otherToolOptions(excluding found: [ConnectGuide.Tool]) -> [Dropdown<String>.Option] {
        var out: [Dropdown<String>.Option] = []
        for group in ConnectGuide.Tool.Group.allCases {
            let tools = ConnectGuide.Tool.allCases.filter { $0.group == group && !found.contains($0) }
            for (i, t) in tools.enumerated() {
                out.append(.init(value: t.rawValue, title: "\(t.title)  ·  \(group.rawValue)", dividerAfter: i == tools.count - 1))
            }
        }
        return out
    }

    // MARK: 1. the address

    private var addressCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle().fill(Spectral.mint).frame(width: 8, height: 8).shadow(color: Spectral.mint, radius: 4)
                Text("Your local AI address").font(.callout.weight(.semibold)).foregroundStyle(Spectral.inkSecondary)
                TermHelp(.router, .context)
                Spacer()
                CompatBadge(text: "OpenAI API")
                CompatBadge(text: "Anthropic API")
                if app.models.contains(where: { $0.kind == .speech || $0.kind == .voice }) { CompatBadge(text: "Audio API") }
            }
            HStack(spacing: 12) {
                Text(address).font(Spectral.number(26)).textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.6)
                Spacer()
                CopyPill(text: address, title: "Copy address")
            }
            Text("Use this one address in any tool, with any model's name. Ghost State starts the model you ask for on the right engine, and makes room first if memory is short. Your prompts stay on this Mac.")
                .font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            if app.models.contains(where: { $0.kind == .speech || $0.kind == .voice }) {
                Text("Voice: tools that read aloud or transcribe (Open WebUI, for one) use the same address. Text-to-speech and speech-to-text go to your voice and speech models on MLX Audio, which runs beside the language model.")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .spectralCard(padding: 22)
    }

    // MARK: 2. guided setup

    private var setupCard: some View {
        let snip = ConnectGuide.snippet(for: tool, model: modelName.isEmpty ? "MODEL" : modelName, port: app.routerPort, contextTokens: context,
                                        allModels: models.map(\.name))
        return VStack(alignment: .leading, spacing: 20) {
            CardTitle(title: "Set up a tool", systemImage: "wand.and.stars")

            Step(number: 1, title: "Pick what you use") {
                // Tools found on this Mac as tiles; everything else in one menu, not 17 tiles (UX K1).
                VStack(alignment: .leading, spacing: 10) {
                    let found = installedTools
                    if !found.isEmpty {
                        Text("On this Mac").font(.caption.weight(.semibold)).foregroundStyle(Spectral.inkTertiary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                            ForEach(found) { t in
                                ToolTile(tool: t, selected: t == tool, connected: lastRequest(from: t) != nil) {
                                    withAnimation(Spectral.quick) { toolID = t.rawValue; toolChosen = true }
                                }
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        Text(found.isEmpty ? "App" : "Something else").font(.callout).foregroundStyle(Spectral.inkSecondary)
                        Dropdown(otherToolOptions(excluding: found), selection: Binding(
                            get: { found.contains(tool) ? "" : toolID },
                            set: { if !$0.isEmpty { toolID = $0; toolChosen = true } }), placeholder: "Choose an app")
                            .frame(maxWidth: 260)
                    }
                }
            }

            Step(number: 2, title: "Pick a model") {
                VStack(alignment: .leading, spacing: 8) {
                    Dropdown(app.modelPickerOptions().filter { o in models.contains { $0.name == o.value } }, selection: $modelName, placeholder: "Choose a model")
                        .frame(maxWidth: 440)
                    if let m = models.first(where: { $0.name == modelName }),
                       let fit = app.fit(m, context: context, options: LaunchOptions(contextTokens: context)) {
                        FitAdvice(fit: fit)
                    }
                    if tool == .claudeCode {
                        Label("Claude Code leans on tool calls, so larger coding models do best. The first request waits while the model loads.",
                              systemImage: "lightbulb").font(.caption).foregroundStyle(Spectral.inkSecondary)
                    }
                }
            }

            if let why = tool.unsupportedReason {
                Step(number: 3, title: "Not yet", last: true) {
                    Label(why, systemImage: "clock").font(.callout).foregroundStyle(Spectral.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
            Step(number: 3, title: tool == .openCode ? "Add it to OpenCode" : snip.stepTitle) {
                VStack(alignment: .leading, spacing: 10) {
                    if tool == .openCode { OpenCodeSetup() }
                    Text(snip.instructions).font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                    if let docs = tool.docs, let url = URL(string: docs) {
                        Link(destination: url) { Label("\(tool.title)'s own setup guide", systemImage: "arrow.up.right.square") }
                            .font(.callout)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(snip.file ?? label(for: tool))
                                .font(.caption.weight(.semibold)).foregroundStyle(Spectral.inkTertiary)
                            Spacer()
                            CopyPill(text: snip.text, title: "Copy")
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        Rectangle().fill(Spectral.hairline).frame(height: 1)
                        ScrollView(.horizontal) {
                            Text(snip.text)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(14)
                        }
                    }
                    .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous).strokeBorder(Spectral.hairline))
                }
            }

            if tool == .claudeCode {
                Step(number: 4, title: "Or use one short command") {
                    // The short command once it is on PATH (Settings › Command line), else the full path.
                    let cli = "\(app.commandLineName) claude \"\(modelName)\""
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Ghost State's command-line tool does the same for one session, and passes anything after -- on to Claude Code (for example -- --resume).")
                            .font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                        HStack(alignment: .top) {
                            Text(cli).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            CopyPill(text: cli, title: "Copy")
                        }
                        .padding(12)
                        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
                    }
                }
            }

            Step(number: tool == .claudeCode ? 5 : 4, title: "Check it works", last: true) {
                checkRow
            }
            }
        }
        .spectralCard(padding: 22)
    }

    private func label(for t: ConnectGuide.Tool) -> String {
        switch t {
        case .python: "Python"
        case .claudeCode, .aider, .goose, .curl, .llm, .openCode: "Terminal"
        default: "Settings"
        }
    }

    /// A tile's dot: a request answered in the last day.
    private func lastRequest(from t: ConnectGuide.Tool) -> RequestRecord? {
        let day = Date().addingTimeInterval(-86_400)
        let names = t.requestNames
        return app.requests.first { names.contains($0.tool) && $0.time > day && !$0.failed }
    }

    @ViewBuilder private var checkRow: some View {
        switch tool.check(requests: app.requests, since: setupSince) {
        case .connected(let r):
            HStack(spacing: 12) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(Spectral.mint)
                    .frame(width: 28, height: 28).background(Circle().fill(Spectral.mint.opacity(0.15)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(tool.title) is connected").font(.callout.weight(.semibold))
                    Text("\(r.model) answered \(r.time.formatted(.relative(presentation: .named)))\(r.tokensPerSecond.map { " · " + Fmt.tps($0) } ?? "")")
                        .font(.caption).foregroundStyle(Spectral.inkSecondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Spectral.mint.opacity(0.07), in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
            .particleBorder(radius: Spectral.Radius.inner, active: Date().timeIntervalSince(r.time) < 600)
        case .failed(let r):
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(Spectral.danger)
                    .frame(width: 28, height: 28).background(Circle().fill(Spectral.danger.opacity(0.12)))
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(tool.title) reached Ghost State, but its request failed").font(.callout.weight(.semibold))
                    Text("It asked for \(r.model) at \(r.time.formatted(date: .omitted, time: .shortened)): \(r.error ?? "the engine answered with HTTP \(r.status)").")
                        .font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                    Button("Show Engines…") { app.linkScreen = .engines }.buttonStyle(.link).font(.caption)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Spectral.danger.opacity(0.06), in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
        case .unrecognised(let sender):
            HStack(spacing: 12) {
                Image(systemName: "questionmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(Spectral.amber)
                    .frame(width: 28, height: 28).background(Circle().fill(Spectral.amber.opacity(0.14)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("A request arrived from an app that doesn't name itself").font(.callout.weight(.semibold))
                    Text("It is listed as \(sender). If that was \(tool.title), it reached Ghost State.")
                        .font(.caption).foregroundStyle(Spectral.inkSecondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Spectral.amber.opacity(0.07), in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
        case .waiting:
            HStack(spacing: 12) {
                ProgressView().controlSize(.small).frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Waiting for \(tool.title)…").font(.callout.weight(.semibold))
                    Text("Send it a message. When its first request arrives, this turns green.")
                        .font(.caption).foregroundStyle(Spectral.inkSecondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
        }
    }
}

/// How the router address behaves: port, network sharing, context for models it starts, and which
/// model answers names it doesn't have. Shown in Settings › Router.
struct RouterSettings: View {
    @Environment(AppModel.self) private var app
    private var models: [ModelRecord] { app.textModels }
    private var context: Int { app.router.routerContextTokens ?? 32768 }

    /// Tools that have used Ghost State, plus Claude Code (which always sends its own model names).
    private var knownTools: [String] {
        let seen = Set(app.requests.map(\.tool)).subtracting(["Ghost State Chat", "Ghost State Compare", "Ghost State Tests", "Unknown", "Other"])
        return Array(seen.union(["Claude Code"])).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingRow(title: "Port", detail: "Change it if another app needs \(String(app.routerPort)). Tools you set up before then need the new address.") {
                PortField(current: app.routerPort) { p in var s = GhostSettings(); s.routerPort = p; app.updateRouter(s) }
                    .labelsHidden()   // the row already says "Port"; a Settings form would repeat it
            }
            if let why = app.router.routerError {
                Label(why, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Spectral.danger)
            }
            Rectangle().fill(Spectral.hairline).frame(height: 1)
            NetworkSharing()
            Rectangle().fill(Spectral.hairline).frame(height: 1)
            SettingRow(title: "Context for models it starts",
                       detail: "How much text a model can hold at once. More lets tools send bigger files, and uses more memory. A model never gets more than its own limit.") {
                Dropdown(Fmt.contextChoices.filter { $0 >= 8192 }.map { ($0, "\(Fmt.tokens($0)) tokens") },
                         selection: Binding(get: { context }, set: { app.updateRouter(context: $0) }), compact: true)
            }
            Rectangle().fill(Spectral.hairline).frame(height: 1)
            SettingRow(title: "When a tool asks for a model it doesn't have",
                       detail: "Some tools send their own model names (like gpt-4o). Pick what answers them.") {
                Dropdown([("", "Use the running model")] + models.map { ($0.id, "Use \(ModelNames.line($0))") },
                         selection: Binding(get: { app.router.routerDefaultModelID ?? "" }, set: { app.updateRouter(defaultModelID: $0) }))
                    .frame(maxWidth: 300)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Or choose per tool").font(.callout.weight(.medium))
                ForEach(knownTools, id: \.self) { t in
                    HStack {
                        Text(t).foregroundStyle(Spectral.inkSecondary)
                        Spacer()
                        Dropdown([("", "As above")] + models.map { ($0.id, ModelNames.line($0)) },
                                 selection: Binding(get: { app.router.routerToolModels?[t] ?? "" },
                                                    set: { var s = GhostSettings(); s.routerToolModels = [t: $0]; app.updateRouter(s) }))
                            .frame(maxWidth: 300)
                    }
                    .font(.callout)
                }
            }
            .padding(.leading, 2)
        }
    }
}

/// One click to add Ghost State to OpenCode's settings (and keep its model list current), or take it out.
private struct OpenCodeSetup: View {
    @Environment(AppModel.self) private var app
    @State private var status: OpenCodeConfig.Status = .absent

    var body: some View {
        let names = app.textModels.map(\.name).sorted()
        VStack(alignment: .leading, spacing: 8) {
            switch status {
            case .absent, .notAdded:
                HStack(spacing: 10) {
                    Button { app.addToOpenCode(); refresh() } label: { Label("Add Ghost State to OpenCode", systemImage: "plus.circle.fill") }
                        .buttonStyle(.borderedProminent).disabled(names.isEmpty)
                    Text("All \(names.count) models, in its model picker")
                        .font(.callout).foregroundStyle(Spectral.inkSecondary)
                }
                Text(status == .absent
                     ? "Creates ~/.config/opencode/opencode.json with only Ghost State in it."
                     : "Adds Ghost State to ~/.config/opencode/opencode.json. Nothing else in the file changes, your default model included, and the original is kept as opencode.json.ghoststate-backup.")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
            case .added(let listed):
                HStack(spacing: 10) {
                    Label("In OpenCode with \(listed.count) model\(listed.count == 1 ? "" : "s")", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Spectral.ok).font(.callout.weight(.medium))
                    Spacer()
                    if listed != names { Button("Update List") { app.addToOpenCode(); refresh() } }
                    Button("Remove") { app.removeFromOpenCode(); refresh() }
                }
                Text("Ghost State keeps the list current as you add or remove models. Restart OpenCode if it was open, then pick a Ghost State model.")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
            case .unreadable(let why):
                Label(why, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Spectral.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Or do it by hand:").font(.caption.weight(.semibold)).foregroundStyle(Spectral.inkTertiary).padding(.top, 6)
        }
        .onAppear(perform: refresh)
    }

    private func refresh() { status = OpenCodeConfig().status() }
}

/// A port number with an Apply button (the router restarts on the new port; if it cannot, it stays put).
private struct PortField: View {
    let current: Int
    let apply: (Int) -> Void
    @State private var text = ""
    var body: some View {
        HStack(spacing: 6) {
            TextField("Port", text: $text).textFieldStyle(.roundedBorder).frame(width: 80).monospacedDigit()
                .onSubmit(commit)
            Button("Apply", action: commit).disabled(Int(text) == nil || Int(text) == current)
        }
        .onAppear { text = String(current) }
        .onChange(of: current) { text = String(current) }
    }
    private func commit() { if let p = Int(text), p != current { apply(p) } }
}

/// Lets other devices on the network (a laptop, a Linux box, Open WebUI elsewhere) use this Mac's
/// models, with a key. Off by default.
private struct NetworkSharing: View {
    @Environment(AppModel.self) private var app
    @State private var showKey = false

    var body: some View {
        let on = app.router.routerShareOnNetwork == true
        VStack(alignment: .leading, spacing: 10) {
            SettingRow(title: "Share with other devices on my network",
                       detail: "Other computers can use these models with the key below. This Mac does the work and its memory is used. macOS may ask whether Ghost State can accept incoming connections.") {
                Toggle("Share with other devices on my network", isOn: Binding(get: { on }, set: { v in var s = GhostSettings(); s.routerShareOnNetwork = v; app.updateRouter(s) }))
                    .toggleStyle(.switch).labelsHidden()
            }
            if on {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(app.router.networkAddresses ?? [], id: \.self) { ip in
                        let url = "http://\(ip):\(String(app.routerPort))/v1"
                        HStack {
                            Text(url).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            Spacer()
                            CopyPill(text: url, title: "Copy")
                        }
                    }
                    if (app.router.networkAddresses ?? []).isEmpty {
                        Text("This Mac is not on a network right now.").font(.caption).foregroundStyle(Spectral.inkSecondary)
                    }
                    HStack {
                        Text("Key").foregroundStyle(Spectral.inkSecondary)
                        Text(showKey ? (app.router.routerNetworkKey ?? "") : String(repeating: "•", count: 20))
                            .font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(showKey ? "Hide" : "Show") { showKey.toggle() }.buttonStyle(.borderless)
                        CopyPill(text: app.router.routerNetworkKey ?? "", title: "Copy key")
                        Button("New Key") { var s = GhostSettings(); s.routerNetworkKey = ""; app.updateRouter(s) }
                            .help("Make a new key; devices using the old one stop working")
                    }
                    .font(.callout)
                    Text("Other devices use the key as their API key. Requests from this Mac do not need it.")
                        .font(.caption).foregroundStyle(Spectral.inkTertiary)
                }
                .padding(12)
                .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
            }
        }
    }
}

/// A numbered step in a guided setup, with a rail joining it to the next.
private struct Step<Content: View>: View {
    let number: Int
    let title: String
    var last = false
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 6) {
                Text("\(number)").font(Spectral.number(13)).foregroundStyle(Spectral.surface)
                    .frame(width: 24, height: 24).background(Circle().fill(Spectral.ink))
                if !last { Rectangle().fill(Spectral.hairline).frame(width: 1).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline).foregroundStyle(Spectral.ink).padding(.top, 2)
                content
            }
            .padding(.bottom, last ? 0 : 4)
        }
    }
}

private struct ToolTile: View {
    let tool: ConnectGuide.Tool
    let selected: Bool
    let connected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: symbol).font(.title3).foregroundStyle(selected ? Spectral.cobalt : Spectral.inkSecondary)
                        .frame(width: 26, height: 24, alignment: .leading)
                    Spacer()
                    if tool.unsupportedReason != nil {
                        Text("Not yet").font(.caption2.weight(.semibold)).foregroundStyle(Spectral.inkTertiary)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Spectral.inset))
                    } else if connected {
                        Circle().fill(Spectral.mint).frame(width: 7, height: 7).help("Used Ghost State in the last day")
                    }
                }
                Text(tool.title).font(.callout.weight(.semibold)).foregroundStyle(Spectral.ink)
                Text(tool.summary).font(.caption).foregroundStyle(Spectral.inkTertiary).lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous)
                .fill(selected ? Spectral.cobalt.opacity(0.10) : hovering ? Spectral.inset : .clear))
            .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous)
                .strokeBorder(selected ? Spectral.cobalt : Spectral.hairline, lineWidth: selected ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: Spectral.Radius.inner))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .opacity(tool.unsupportedReason == nil ? 1 : 0.6)
        .accessibilityHint(tool.summary)
    }

    private var symbol: String {
        switch tool {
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

private struct CompatBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(Spectral.inkSecondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Spectral.inset))
            .overlay(Capsule().strokeBorder(Spectral.hairline))
    }
}

/// A labelled copy button that confirms with a tick.
struct CopyPill: View {
    let text: String
    var title = "Copy"
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            withAnimation(Spectral.quick) { copied = true }
            Task { try? await Task.sleep(for: .seconds(1.5)); withAnimation(Spectral.quick) { copied = false } }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.callout.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 5)
                .foregroundStyle(copied ? Spectral.mint : Spectral.cobalt)
                .background(Capsule().fill((copied ? Spectral.mint : Spectral.cobalt).opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}

private struct SettingRow<Control: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let control: Control
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            control
        }
    }
}

/// Coding test results: a row per task, a column per model.
struct SuiteGrid: View {
    let models: [String]
    let results: [String: [CodingSuite.Result]]
    let running: String?
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
            GridRow {
                Text("Coding tests").font(.callout.weight(.semibold))
                ForEach(models, id: \.self) { m in
                    let r = results[m] ?? []
                    HStack(spacing: 6) {
                        Text(m).lineLimit(1).truncationMode(.middle)
                        Text("\(r.filter(\.passed).count)/\(CodingSuite.tasks.count)").font(Spectral.number(15))
                            .foregroundStyle(Spectral.mint)
                        if running == m { ProgressView().controlSize(.mini) }
                    }
                    .font(.callout.weight(.semibold))
                }
            }
            ForEach(CodingSuite.tasks, id: \.id) { t in
                GridRow {
                    Text(t.title).foregroundStyle(.secondary)
                    ForEach(models, id: \.self) { m in
                        if let r = results[m]?.first(where: { $0.taskID == t.id }) {
                            HStack(spacing: 6) {
                                Image(systemName: r.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(r.passed ? Spectral.ok : Spectral.danger)
                                Text(String(format: "%.1f s", r.seconds)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .help(r.detail)
                        } else {
                            Text("—").foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .font(.callout)
        .spectralCard(padding: 14, radius: Spectral.Radius.inner)
    }
}

/// The two answers side by side in numbers, the better one in each row marked.
struct ResultStrip: View {
    let left: (String, RouterChat.Stats)
    let right: (String, RouterChat.Stats)
    /// Load time and memory for each side, when Compare started them itself.
    var measures: (CompareMeasure?, CompareMeasure?) = (nil, nil)
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
            GridRow {
                Text("")
                Text(left.0).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text(right.0).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            }
            row("Speed", left.1.tokensPerSecond, right.1.tokensPerSecond, higherIsBetter: true) { Fmt.tps($0) }
            row("First token", left.1.timeToFirstToken, right.1.timeToFirstToken, higherIsBetter: false) { String(format: "%.2f s", $0) }
            row("Total time", left.1.seconds, right.1.seconds, higherIsBetter: false) { String(format: "%.1f s", $0) }
            row("Answer length", left.1.completionTokens.map(Double.init), right.1.completionTokens.map(Double.init), higherIsBetter: nil) { "\(Int($0)) tokens" }
            if measures.0?.loadSeconds != nil || measures.1?.loadSeconds != nil {
                row("Load time", measures.0?.loadSeconds, measures.1?.loadSeconds, higherIsBetter: false) { String(format: "%.1f s", $0) }
            }
            if measures.0?.memoryBytes != nil || measures.1?.memoryBytes != nil {
                row("Memory", measures.0?.memoryBytes.map(Double.init), measures.1?.memoryBytes.map(Double.init), higherIsBetter: false) { Fmt.memory(UInt64($0)) }
            }
        }
        .font(.callout)
        .spectralCard(padding: 14, radius: Spectral.Radius.inner)
    }

    @ViewBuilder private func row(_ title: String, _ a: Double?, _ b: Double?, higherIsBetter: Bool?, _ f: (Double) -> String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            cell(a, other: b, higherIsBetter: higherIsBetter, f)
            cell(b, other: a, higherIsBetter: higherIsBetter, f)
        }
    }

    @ViewBuilder private func cell(_ v: Double?, other: Double?, higherIsBetter: Bool?, _ f: (Double) -> String) -> some View {
        if let v {
            let wins = higherIsBetter.flatMap { h in other.map { h ? v > $0 * 1.05 : v < $0 * 0.95 } } ?? false
            HStack(spacing: 4) {
                Text(f(v)).monospacedDigit()
                if wins { Image(systemName: "checkmark.circle.fill").foregroundStyle(Spectral.mint) }
            }
        } else { Text("—").foregroundStyle(.tertiary) }
    }
}

struct StatsLine: View {
    let stats: RouterChat.Stats
    var body: some View {
        let parts = [stats.tokensPerSecond.map { Fmt.tps($0) },
                     stats.timeToFirstToken.map { String(format: "first token %.1f s", $0) },
                     stats.completionTokens.map { "\($0) tokens" },
                     String(format: "%.1f s total", stats.seconds)].compactMap { $0 }
        Text(parts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }
}

// MARK: - Compare

/// A finished comparison, kept as JSON in Ghost State's data folder so it can be reopened later.
/// One column of a comparison: a model, and optionally the engine and context to run it with.
/// The same model can sit in both columns on different engines or contexts.
struct CompareSide: Codable, Hashable {
    var model: String
    /// "" lets Ghost State pick the engine, as a tool's request would.
    var engine: String = ""
    /// nil uses the context the router would start the model with.
    var context: Int? = nil

    /// How results are keyed: the model's name alone for a plain column (as older comparisons were saved).
    var key: String {
        engine.isEmpty && context == nil ? model : [model, engine.isEmpty ? "auto" : engine, context.map { "\($0 / 1024)K" } ?? "default"].joined(separator: " · ")
    }
}

/// What starting a column's setup cost.
struct CompareMeasure: Codable, Hashable {
    var engine: String?
    var loadSeconds: Double?
    var memoryBytes: UInt64?
}

struct SavedComparison: Identifiable, Codable, Hashable {
    var id = UUID()
    var prompt: String
    var models: [String]
    var answers: [String: ChatTurn]
    var suite: [String: [CodingSuite.Result]]
    var updated: Date
    /// The model, engine and context each column ran with (older comparisons have none: models only).
    var sides: [CompareSide]? = nil
    /// Load time and memory for each column, keyed like `answers`.
    var measures: [String: CompareMeasure]? = nil

    var title: String {
        let line = prompt.split(separator: "\n").first.map(String.init) ?? prompt
        return line.count > 60 ? String(line.prefix(57)) + "…" : line
    }

    static var folder: URL { GhostPaths.defaultStateDirectory.appendingPathComponent("comparisons", isDirectory: true) }

    static func loadAll() -> [SavedComparison] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }
            .compactMap { try? GhostJSON.decoder().decode(SavedComparison.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updated > $1.updated }
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let data = try? GhostJSON.encoder().encode(self) {
            try? data.write(to: Self.folder.appendingPathComponent(id.uuidString + ".json"), options: .atomic)
        }
    }

    func delete() { try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(id.uuidString + ".json")) }
}

/// The same prompt to two models, one after the other (they rarely fit in memory together).
/// Every finished comparison is saved and listed on the left, so it can be reopened or run again.
struct CompareView: View {
    @Environment(AppModel.self) private var app
    @State private var left = ""
    @State private var right = ""
    @State private var leftEngine = ""
    @State private var rightEngine = ""
    @State private var leftContext = 0
    @State private var rightContext = 0
    @State private var measures: [String: CompareMeasure] = [:]
    @State private var prompt = "Write a Python function that returns the n-th Fibonacci number iteratively, with a docstring and two doctests."
    @State private var results: [String: ChatTurn] = [:]
    @State private var running: String?
    @State private var task: Task<Void, Never>?
    @State private var suite: [String: [CodingSuite.Result]] = [:]
    @State private var suiteTask: Task<Void, Never>?
    @State private var saved: [SavedComparison] = []
    /// The saved comparison on screen, if any (a new run on the same prompt and models updates it).
    @State private var currentID: UUID?
    @State private var selection: UUID?

    private var leftSide: CompareSide { CompareSide(model: left, engine: leftEngine, context: leftContext == 0 ? nil : leftContext) }
    private var rightSide: CompareSide { CompareSide(model: right, engine: rightEngine, context: rightContext == 0 ? nil : rightContext) }
    private var sides: [CompareSide] { [leftSide, rightSide] }
    private var ready: Bool { !left.isEmpty && !right.isEmpty && leftSide.key != rightSide.key }

    var body: some View {
        HStack(spacing: 0) {
            savedList.frame(width: 200)
            Divider()
            comparison
                // Never taller or wider than the window: the answers scroll inside their columns.
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        }
        .navigationTitle("Compare")
        .onAppear {
            saved = SavedComparison.loadAll()
            guard left.isEmpty && right.isEmpty else { return }
            // Files only (Apple's built-in model has no size to weigh), smallest first: each runs alone.
            let files = app.textModels.filter { $0.sizeBytes > 0 }
            let fitting = files.filter { app.fit($0, context: 8192, options: LaunchOptions(contextTokens: 8192))?.verdict != .tooBig }
                .sorted { $0.sizeBytes < $1.sizeBytes }
            // What only Ghost State can show: one model on two engines. Else the two smallest that fit.
            if let m = fitting.first(where: { $0.engines.count >= 2 }) {
                left = m.name; leftEngine = m.engines[0]
                right = m.name; rightEngine = m.engines[1]
                return
            }
            let rest = files.filter { m in !fitting.contains { $0.id == m.id } }.sorted { $0.sizeBytes < $1.sizeBytes }
            let names = (fitting + rest).map(\.name)   // fitting first; if only one fits, the next smallest
            left = names.first ?? ""
            right = names.dropFirst().first ?? ""
        }
        .onChange(of: selection) {
            guard let id = selection, id != currentID, let c = saved.first(where: { $0.id == id }) else { return }
            open(c)
        }
        .onChange(of: leftSide) { detachIfChanged() }
        .onChange(of: rightSide) { detachIfChanged() }
        // A model change resets its engine to one that can run it.
        .onChange(of: left) { if !engines(for: left).contains(leftEngine) { leftEngine = "" } }
        .onChange(of: right) { if !engines(for: right).contains(rightEngine) { rightEngine = "" } }
    }

    // MARK: saved comparisons

    private var savedList: some View {
        VStack(spacing: 0) {
            Button {
                stopAll()
                results = [:]; suite = [:]; measures = [:]; currentID = nil; selection = nil
            } label: {
                Label("New Comparison", systemImage: "square.and.pencil").frame(maxWidth: .infinity)
            }
            .padding(12)
            List(selection: $selection) {
                ForEach(saved) { c in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.title).lineLimit(2)
                        Text((c.sides?.map(sideTitle) ?? c.models).joined(separator: " vs ")).font(.caption).foregroundStyle(Spectral.inkSecondary).lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 6) {
                            Text(c.updated.formatted(.relative(presentation: .named)))
                            if !c.suite.isEmpty {
                                Text(c.models.map { m in "\(c.suite[m]?.filter(\.passed).count ?? 0)" }.joined(separator: " : ") + " tests")
                                    .foregroundStyle(Spectral.mint)
                            }
                        }
                        .font(.caption2).foregroundStyle(Spectral.inkTertiary)
                    }
                    .padding(.vertical, 2)
                    .tag(c.id)
                    .contextMenu {
                        Button("Delete", role: .destructive) { delete(c) }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if saved.isEmpty {
                    Text("Finished comparisons are saved here.").font(.caption).foregroundStyle(Spectral.inkSecondary)
                        .multilineTextAlignment(.center).padding()
                }
            }
        }
    }

    private func open(_ c: SavedComparison) {
        stopAll()
        prompt = c.prompt
        currentID = c.id   // set first, so the model changes below keep it
        let s = c.sides ?? c.models.map { CompareSide(model: $0) }
        left = s.first?.model ?? ""; leftEngine = s.first?.engine ?? ""; leftContext = s.first?.context ?? 0
        right = s.dropFirst().first?.model ?? ""; rightEngine = s.dropFirst().first?.engine ?? ""; rightContext = s.dropFirst().first?.context ?? 0
        results = c.answers
        suite = c.suite
        measures = c.measures ?? [:]
    }

    private func delete(_ c: SavedComparison) {
        c.delete()
        saved.removeAll { $0.id == c.id }
        if currentID == c.id { currentID = nil; selection = nil }
    }

    /// Picking other models starts a new comparison rather than changing a saved one.
    private func detachIfChanged() {
        guard let id = currentID, let c = saved.first(where: { $0.id == id }),
              (c.sides ?? c.models.map { CompareSide(model: $0) }) != sides else { return }
        currentID = nil; selection = nil; results = [:]; suite = [:]; measures = [:]
    }

    /// Saves what is on screen: a new record, or the open one when the prompt and models match.
    private func save() {
        guard !results.isEmpty || !suite.isEmpty else { return }
        let models = [left, right]
        var record: SavedComparison
        if let id = currentID, let i = saved.firstIndex(where: { $0.id == id }), saved[i].prompt == prompt,
           (saved[i].sides ?? saved[i].models.map { CompareSide(model: $0) }) == sides {
            record = saved[i]
            saved.remove(at: i)
        } else {
            record = SavedComparison(prompt: prompt, models: models, answers: [:], suite: [:], updated: Date())
        }
        if !results.isEmpty { record.answers = results }
        if !suite.isEmpty { record.suite = suite }
        record.sides = sides
        if !measures.isEmpty { record.measures = measures }
        record.updated = Date()
        record.save()
        saved.insert(record, at: 0)
        currentID = record.id
        selection = record.id
    }

    private func stopAll() {
        task?.cancel(); task = nil
        suiteTask?.cancel(); suiteTask = nil
        running = nil
    }

    // MARK: the comparison

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Prompt", text: $prompt, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
            HStack {
                Text("Starts each side with its engine and context and asks it, one after the other, so each has the whole Mac.")
                    .font(.caption).foregroundStyle(Spectral.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if suiteTask != nil {
                    Button("Stop Tests", systemImage: "stop.fill") { suiteTask?.cancel(); suiteTask = nil; running = nil }
                } else {
                    Button("Coding Tests", systemImage: "checklist") { runSuite() }
                        .disabled(!ready || task != nil)
                        .help("\(CodingSuite.tasks.count) small Python tasks for each model; their code is checked in a sandbox (no network, no writes outside a scratch folder)")
                }
                if task != nil {
                    Button("Stop", systemImage: "stop.fill") { task?.cancel(); task = nil; running = nil }
                } else {
                    Button("Compare", systemImage: "play.fill", action: run)
                        .buttonStyle(.borderedProminent)
                        .disabled(!ready || prompt.isEmpty || suiteTask != nil)
                }
            }
            if !suite.isEmpty { SuiteGrid(models: sides.map(\.key), results: suite, running: suiteTask != nil ? running : nil) }
            if let a = results[leftSide.key]?.stats, let b = results[rightSide.key]?.stats, running == nil {
                ResultStrip(left: (sideTitle(leftSide), a), right: (sideTitle(rightSide), b),
                            measures: (measures[leftSide.key], measures[rightSide.key]))
            }
            HStack(alignment: .top, spacing: 12) {
                column(selection: $left, engine: $leftEngine, context: $leftContext, side: leftSide)
                column(selection: $right, engine: $rightEngine, context: $rightContext, side: rightSide)
            }
            .frame(minHeight: 0, maxHeight: .infinity)
        }
        .padding(16)
    }

    /// Engines that can run a model, by id.
    private func engines(for model: String) -> [String] {
        app.textModels.first { $0.name == model }?.engines ?? []
    }

    /// "Qwen3-0.6B on llama.cpp, 16K", for headers and the saved list.
    private func sideTitle(_ side: CompareSide) -> String {
        let name = app.textModels.first { $0.name == side.model }.map(ModelNames.title) ?? ModelNames.title(name: side.model)
        var parts = [name]
        if !side.engine.isEmpty { parts.append("on " + app.engineName(side.engine)) }
        if let c = side.context { parts.append("\(c / 1024)K") }
        return parts.joined(separator: " ")
    }

    private func column(selection: Binding<String>, engine: Binding<String>, context: Binding<Int>, side: CompareSide) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let gone = !selection.wrappedValue.isEmpty && !app.textModels.contains(where: { $0.name == selection.wrappedValue })
            Dropdown(app.modelPickerOptions() + (gone ? [.init(value: selection.wrappedValue, title: "\(selection.wrappedValue) (no longer on this Mac)")] : []),
                     selection: selection, placeholder: "Choose a model")
            // The same model can be raced against itself on another engine or context.
            VStack(alignment: .leading, spacing: 6) {
                Dropdown([("", "Engine: Ghost State picks")] + engines(for: selection.wrappedValue).map { ($0, "Engine: \(app.engineName($0))") },
                         selection: engine, compact: true)
                Dropdown([(0, "Context: default")] + [8192, 16384, 32768, 65536, 131072].map { ($0, "Context: \($0 / 1024)K") },
                         selection: context, compact: true)
            }
            .font(.callout)
            if let m = measures[side.key], running != side.key {
                Text([m.engine.map { "Ran on \(app.engineName($0))" }, m.loadSeconds.map { String(format: "loaded in %.1f s", $0) },
                      m.memoryBytes.map { Fmt.memory($0) + " in memory" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Spectral.inkSecondary)
            }
            ScrollView {
                Group {
                    if let r = results[side.key] {
                        TurnView(turn: r)
                    } else if running == side.key {
                        HStack { ProgressView().controlSize(.small); Text("Starting…").foregroundStyle(Spectral.inkSecondary) }
                    } else {
                        Text("No answer yet.").foregroundStyle(Spectral.inkTertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .glassCard(cornerRadius: Spectral.Radius.inner, padding: 12)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
    }

    /// Starts a side's model on its engine and context, and notes how long that took. Returns the
    /// engine it runs on, or nil (with the reason in `results`) when it could not start.
    private func prepare(_ side: CompareSide) async -> String? {
        guard let model = app.textModels.first(where: { $0.name == side.model }) else {
            results[side.key] = ChatTurn(role: "assistant", text: "", error: "\(side.model) is no longer on this Mac.")
            return nil
        }
        guard let engine = side.engine.isEmpty ? app.preferredEngine(model) : side.engine else {
            results[side.key] = ChatTurn(role: "assistant", text: "", error: "No installed engine can run \(ModelNames.title(model)).")
            return nil
        }
        let context = side.context ?? app.router.routerModelContext?[model.id] ?? app.router.routerContextTokens ?? 32768
        do {
            let seconds = try await app.startAndWait(model, on: engine, options: LaunchOptions(contextTokens: context))
            measures[side.key] = CompareMeasure(engine: engine, loadSeconds: seconds)
            return engine
        } catch is CancellationError {
            return nil
        } catch {
            results[side.key] = ChatTurn(role: "assistant", text: "", error: error.localizedDescription)
            return nil
        }
    }

    private func runSuite() {
        suite = [:]; measures = [:]
        let sides = sides, port = app.routerPort
        suiteTask = Task {
            for side in sides {
                if Task.isCancelled { break }
                running = side.key
                guard await prepare(side) != nil else { continue }
                suite[side.key] = []
                let key = side.key
                _ = await CodingSuite.run(model: side.model, port: port) { r in
                    Task { @MainActor in suite[key, default: []].append(r) }
                }
            }
            let finished = !Task.isCancelled
            running = nil
            suiteTask = nil
            if finished {
                try? await Task.sleep(for: .milliseconds(200))   // let the last result land
                save()
            }
        }
    }

    private func run() {
        results = [:]; measures = [:]
        let sides = sides, text = prompt, port = app.routerPort
        task = Task {
            for side in sides {
                if Task.isCancelled { break }
                let m = side.key
                running = m
                // Start this side's exact setup first: the router then answers on it.
                guard let engine = await prepare(side) else { continue }
                results[m] = ChatTurn(role: "assistant", text: "")
                do {
                    for try await event in RouterChat.stream(model: side.model, messages: [.init(role: "user", content: text)], temperature: 0, port: port, client: "Ghost State Compare") {
                        switch event {
                        case .thinking(let t): results[m]?.thinking += t
                        case .text(let t): results[m]?.text += t
                        case .done(let s): results[m]?.stats = s
                        }
                    }
                } catch is CancellationError {
                } catch {
                    results[m]?.error = error.localizedDescription
                }
                // Memory once it has answered, so the context it filled is counted.
                measures[m]?.memoryBytes = await app.engineMemory(engine)
            }
            let finished = !Task.isCancelled
            running = nil
            task = nil
            if finished { save() }
        }
    }
}

/// Which tools have used the router lately: a pill per tool, live (particle border) when it sent
/// a request in the last 10 minutes.
struct ConnectedTools: View {
    @Environment(AppModel.self) private var app

    struct ToolUse { var tool: String; var last: Date; var tokens: Int; var count: Int }

    static func summarize(_ requests: [RequestRecord]) -> [ToolUse] {
        var byTool: [String: ToolUse] = [:]
        for r in requests {
            var u = byTool[r.tool] ?? ToolUse(tool: r.tool, last: r.time, tokens: 0, count: 0)
            u.last = max(u.last, r.time)
            u.tokens += r.completionTokens ?? 0
            u.count += 1
            byTool[r.tool] = u
        }
        return byTool.values.sorted { $0.last > $1.last }
    }
    var body: some View {
        let day = Date().addingTimeInterval(-86_400)
        let recent = app.requests.filter { $0.time > day }
        let tools: [ToolUse] = Self.summarize(recent)
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(title: "Tools using Ghost State", systemImage: "dot.radiowaves.left.and.right")
            if tools.isEmpty {
                Text("None in the last 24 hours. Set one up above and it shows up here.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            FlowRow(spacing: 10) {
                ForEach(tools, id: \.tool) { t in
                    let live = Date().timeIntervalSince(t.last) < 600
                    let own = t.tool.hasPrefix("Ghost State")
                    HStack(spacing: 10) {
                        Circle().fill(live ? Spectral.mint : Spectral.inkTertiary).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.tool + (live && !own ? " connected" : "")).font(.callout.weight(.semibold))
                            Text("\(t.count) request\(t.count == 1 ? "" : "s") · \(t.tokens) tokens · \(t.last.formatted(.relative(presentation: .named)))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Capsule().fill(Spectral.inset))
                    .particleBorder(radius: 30, active: live)
                }
            }
        }
        .spectralCard(padding: 22)
    }
}
