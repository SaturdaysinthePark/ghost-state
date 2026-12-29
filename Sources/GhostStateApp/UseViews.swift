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
    /// Whether OpenCode's own settings list Ghost State.
    @State private var openCode: OpenCodeConfig.Status = .absent
    /// Too narrow for the steps and the code side by side.
    @State private var stacked = false

    private var models: [ModelRecord] { app.textModels }
    private var tool: ConnectGuide.Tool { ConnectGuide.Tool(rawValue: toolID) ?? .claudeCode }
    private var address: String { "\(ConnectGuide.baseURL(port: app.routerPort))/v1" }
    private var context: Int { app.router.routerContextTokens ?? 32768 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                addressCard
                ToolList(installed: installedTools, selected: tool, inOpenCode: inOpenCode) { t in
                    withAnimation(Spectral.quick) { toolID = t.rawValue; toolChosen = true }
                }
                setupCard
                settingsCard
            }
            .padding(Spectral.pageInset)
            .frame(maxWidth: Spectral.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .solidHeader()
        .navigationTitle("Connect")
        .onAppear {
            refreshOpenCode()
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

    // MARK: 1. the address

    private var addressCard: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { theAddress; Spacer(minLength: 16); badges }
            VStack(alignment: .leading, spacing: 10) { theAddress; badges }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .spectralCard(padding: 18)
    }

    private var theAddress: some View {
        HStack(spacing: 10) {
            Circle().fill(Spectral.mint).frame(width: 8, height: 8).shadow(color: Spectral.mint, radius: 4)
            Text(address).font(Spectral.number(20)).textSelection(.enabled).lineLimit(1).fixedSize()
                .help("Your local AI address. Use it in any tool, with any model's name: Ghost State starts the model you ask for on the right engine, and makes room first if memory is short. Your prompts stay on this Mac.")
                .accessibilityLabel("Your local AI address, \(address)")
            CopyPill(text: address, title: "Copy address")
            TermHelp(.router, .context)
        }
    }

    private var badges: some View {
        HStack(spacing: 8) {
            CompatBadge(text: "OpenAI API")
            CompatBadge(text: "Anthropic API")
            if app.models.contains(where: { $0.kind == .speech || $0.kind == .voice }) { CompatBadge(text: "Audio API").help("Tools that read aloud or transcribe, such as Open WebUI, use the same address. They get your voice and speech models on MLX Audio, which runs beside the language model.") }
            if app.models.contains(where: { !ImageModelSet.engines.isDisjoint(with: $0.engines) }) { CompatBadge(text: "Images API").help("Tools that make pictures use the same address, and get your image models.") }
        }
        .fixedSize()
    }

    // MARK: 2. guided setup

    private var setupCard: some View {
        let snip = ConnectGuide.snippet(for: tool, model: modelName.isEmpty ? "MODEL" : modelName, port: app.routerPort, contextTokens: context,
                                        allModels: models.map(\.name))
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("Set up \(tool.title)").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if tool == .openCode, case .added(let listed) = openCode {
                    Label("Added, with \(listed.count) model\(listed.count == 1 ? "" : "s")", systemImage: "checkmark")
                        .font(.caption.weight(.semibold)).foregroundStyle(Spectral.ok).lineLimit(1)
                        .padding(.horizontal, 9).padding(.vertical, 3).background(Capsule().fill(Spectral.ok.opacity(0.12)))
                        .help("Ghost State keeps the list current as you add or remove models.")
                }
                Spacer(minLength: 8)
                if let docs = tool.docs, let url = URL(string: docs) {
                    Link(destination: url) { Label("\(tool.title)'s own guide", systemImage: "arrow.up.right.square").lineLimit(1) }.font(.callout)
                }
                if tool == .openCode, case .added(let listed) = openCode {
                    if listed != models.map(\.name).sorted() { Button("Update List") { app.addToOpenCode(); refreshOpenCode() } }
                    Button("Remove") { app.removeFromOpenCode(); refreshOpenCode() }
                        .help("Takes Ghost State out of OpenCode's settings. Nothing else in them changes.")
                }
            }
            HStack(alignment: .top, spacing: 24) {
                steps(snip).frame(maxWidth: stacked ? .infinity : 340, alignment: .leading)
                if !stacked { code(snip).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .spectralCard(padding: 18)
        .onGeometryChange(for: Bool.self) { $0.size.width < 820 } action: { stacked = $0 }
    }

    private func steps(_ snip: ConnectGuide.Snippet) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Step(number: 1, title: "Choose a model") {
                Dropdown(app.modelPickerOptions().filter { o in models.contains { $0.name == o.value } }, selection: $modelName, placeholder: "Choose a model")
                    .frame(maxWidth: 440)
                if let m = models.first(where: { $0.name == modelName }),
                   let fit = app.fit(m, context: context, options: LaunchOptions(contextTokens: context)) {
                    FitAdvice(fit: fit)
                }
                if tool == .claudeCode {
                    Label("Larger coding models do best here", systemImage: "lightbulb").font(.caption).foregroundStyle(Spectral.inkSecondary)
                        .help("Claude Code leans on tool calls, which small models get wrong. The first request waits while the model loads.")
                }
            }
            if let why = tool.unsupportedReason {
                Step(number: 2, title: "Not yet") {
                    Label(why, systemImage: "clock").font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                if tool == .openCode { openCodeStep } else {
                    Step(number: 2, title: snip.stepTitle) {
                        Text(snip.instructions).font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if stacked { code(snip) }   // under the step that uses it
                Step(number: 3, title: "Check it works") { checkRow }
            }
        }
    }

    /// OpenCode is the one tool Ghost State can add itself to.
    @ViewBuilder private var openCodeStep: some View {
        switch openCode {
        case .added:
            Step(number: 2, title: "Restart OpenCode and pick it") {
                Text("Ghost State's models are in its model picker.").font(.callout).foregroundStyle(Spectral.inkSecondary)
            }
        case .absent, .notAdded:
            Step(number: 2, title: "Add it to OpenCode") {
                Button { app.addToOpenCode(); refreshOpenCode() } label: { Label("Add Ghost State to OpenCode", systemImage: "plus.circle.fill") }
                    .buttonStyle(.borderedProminent).disabled(models.isEmpty)
                Text(openCode == .absent
                     ? "Creates ~/.config/opencode/opencode.json with only Ghost State in it."
                     : "Adds all \(models.count) models to ~/.config/opencode/opencode.json. Nothing else in the file changes, your default model included, and the original is kept as opencode.json.ghoststate-backup.")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
                Text("Then restart OpenCode and pick a Ghost State model.").font(.callout).foregroundStyle(Spectral.inkSecondary)
            }
        case .unreadable(let why):
            Step(number: 2, title: "Add it to OpenCode by hand") {
                Label(why, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var inOpenCode: Bool { if case .added = openCode { return true }; return false }
    private func refreshOpenCode() { openCode = OpenCodeConfig().status() }

    @ViewBuilder private func code(_ snip: ConnectGuide.Snippet) -> some View {
        if tool.unsupportedReason == nil {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text(tool == .openCode ? "Or by hand · opencode.json" : snip.file ?? label(for: tool))
                            .font(.caption.weight(.semibold)).foregroundStyle(Spectral.inkSecondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        CopyPill(text: snip.text, title: "Copy")
                        CopyPill(text: ConnectGuide.curl(model: modelName.isEmpty ? "MODEL" : modelName, port: app.routerPort), title: "Copy as curl")
                            .help("A one-line test for Terminal: asks \(modelName.isEmpty ? "the model" : modelName) a short question through your address.")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    Rectangle().fill(Spectral.hairline).frame(height: 1)
                    // As tall as the text, up to a point: past that it scrolls. Copy takes all of it.
                    ScrollView([.horizontal, .vertical]) {
                        Text(snip.text)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled).fixedSize()
                            .padding(14)
                    }
                    .defaultScrollAnchor(.topLeading)
                    .frame(height: min(260, CGFloat(snip.text.split(separator: "\n", omittingEmptySubsequences: false).count) * 15.5 + 32))
                }
                .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous).strokeBorder(Spectral.hairline))
                if tool == .openCode {
                    Text(snip.instructions).font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
                }
                if tool == .claudeCode {
                    // The short command once it is on PATH (Settings › Command line), else the full path.
                    let cli = "\(app.commandLineName) claude \"\(modelName)\""
                    Text("Or use one short command").font(.callout.weight(.semibold))
                        .help("Ghost State's command-line tool does the same for one session, and passes anything after -- on to Claude Code, for example -- --resume.")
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
    }

    private func label(for t: ConnectGuide.Tool) -> String {
        switch t {
        case .python: "Python"
        case .claudeCode, .aider, .goose, .curl, .llm, .openCode: "Terminal"
        default: "Settings"
        }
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

    // MARK: 4. settings

    /// Tools that have used Ghost State, plus Claude Code (which always sends its own model names).
    private var knownTools: [String] {
        let seen = Set(app.requests.map(\.tool)).subtracting(["Ghost State Chat", "Ghost State Compare", "Ghost State Tests", "Unknown", "Other"])
        return Array(seen.union(["Claude Code"])).sorted()
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardTitle(title: "How the address behaves", systemImage: "slider.horizontal.3")
            SettingRow(title: "Port", detail: "Change it if another app needs \(String(app.routerPort)). Tools you set up before then need the new address.") {
                PortField(current: app.routerPort) { p in var s = GhostSettings(); s.routerPort = p; app.updateRouter(s) }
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
        .spectralCard(padding: 22)
    }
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
                       detail: "Other computers can use these models with the key below. This Mac does the work and its memory is used. macOS may ask whether Ghost State can accept incoming connections.", shown: true) {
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
                        Text("Key").foregroundStyle(Spectral.inkSecondary).help("Other devices use this as their API key. Requests from this Mac do not need it.")
                        Text(showKey ? (app.router.routerNetworkKey ?? "") : String(repeating: "•", count: 20))
                            .font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(showKey ? "Hide" : "Show") { showKey.toggle() }.buttonStyle(.borderless)
                        CopyPill(text: app.router.routerNetworkKey ?? "", title: "Copy key")
                        Button("New Key") { var s = GhostSettings(); s.routerNetworkKey = ""; app.updateRouter(s) }
                            .help("Make a new key; devices using the old one stop working")
                    }
                    .font(.callout)
                }
                .padding(12)
                .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
            }
        }
    }
}

/// One step of setting up a tool: a number, a title, and what to do.
private struct Step<Content: View>: View {
    let number: Int
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Text("\(number)").font(Spectral.number(12)).foregroundStyle(Spectral.surface)
                    .frame(width: 22, height: 22).background(Circle().fill(Spectral.ink))
                Text(title).font(.callout.weight(.semibold)).foregroundStyle(Spectral.ink)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
    /// What it does, in a hover; `shown` for one that must be read before the setting is changed.
    let detail: String
    var shown = false
    @ViewBuilder let control: Control
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.medium)).help(shown ? "" : detail)
                if shown { Text(detail).font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            control
        }
    }
}

/// Coding test results: a row per task, a column per model.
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
