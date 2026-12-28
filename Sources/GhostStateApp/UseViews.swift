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
    /// The most it held while answering.
    var peakBytes: UInt64?
    /// Tokens per second all through the newest round, one figure every `trailStep` seconds.
    var trail: [Double]?
    /// Each round of several requests at once.
    var levels: [LoadLevel]?
    static let trailStep = 0.5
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
    /// A model's name, or `sameAsLeft` to follow the left side.
    @State private var right = ""
    static let sameAsLeft = "=left"
    private var rightModel: String { right == Self.sameAsLeft ? left : right }
    @State private var leftEngine = ""
    @State private var rightEngine = ""
    @State private var leftContext = 0
    @State private var rightContext = 0
    @State private var measures: [String: CompareMeasure] = [:]
    @State private var prompt = "Write a Python function that returns the n-th Fibonacci number iteratively, with a docstring and two doctests."
    @State private var results: [String: ChatTurn] = [:]
    /// How many requests to send together, and whether to try fewer first.
    @State private var requests = 1
    @State private var stepUp = true
    /// The most sent together so far, which the figures are about.
    @State private var shown = 1
    @State private var stages: [String: [LoadMeter.Stage]] = [:]
    /// The option each engine's program has for several requests, once looked up, and the engine being changed.
    @State private var requestFlags: [String: String] = [:]
    @State private var fixing: String?
    @State private var running: String?
    @State private var task: Task<Void, Never>?
    @State private var suite: [String: [CodingSuite.Result]] = [:]
    @State private var suiteTask: Task<Void, Never>?
    @State private var saved: [SavedComparison] = []
    /// The saved comparison on screen, if any (a new run on the same prompt and models updates it).
    @State private var currentID: UUID?
    @State private var selection: UUID?

    private var leftSide: CompareSide { CompareSide(model: left, engine: leftEngine, context: leftContext == 0 ? nil : leftContext) }
    private var rightSide: CompareSide { CompareSide(model: rightModel, engine: rightEngine, context: rightContext == 0 ? nil : rightContext) }
    private var sides: [CompareSide] { [leftSide, rightSide] }
    private var ready: Bool { notReady == nil }
    /// What to choose before it can run.
    private var notReady: String? {
        if left.isEmpty || rightModel.isEmpty { return "Choose a model for each side." }
        return leftSide.key == rightSide.key ? "Both sides are the same. Change one side's engine or context." : nil
    }

    /// Pictures only: sides and requests to run as soon as it opens.
    var auto: (left: CompareSide, right: CompareSide, requests: Int)?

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
            if let auto {
                left = auto.left.model; leftEngine = auto.left.engine; right = Self.sameAsLeft; rightEngine = auto.right.engine; requests = auto.requests
                Task { try? await Task.sleep(for: .milliseconds(300)); run() }
                return
            }
            guard left.isEmpty && right.isEmpty else { return }
            // Files only (Apple's built-in model has no size to weigh), smallest first: each runs alone.
            let files = app.textModels.filter { $0.sizeBytes > 0 }
            let fitting = files.filter { app.fit($0, context: 8192, options: LaunchOptions(contextTokens: 8192))?.verdict != .tooBig }
                .sorted { $0.sizeBytes < $1.sizeBytes }
            // What only Ghost State can show: one model on two engines. Else the two smallest that fit.
            if let m = fitting.first(where: { $0.engines.count >= 2 }) {
                left = m.name; leftEngine = m.engines[0]
                right = Self.sameAsLeft; rightEngine = m.engines[1]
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
        .onChange(of: left) {
            if !engines(for: left).contains(leftEngine) { leftEngine = "" }
            if right == Self.sameAsLeft { matchRight() }
        }
        .onChange(of: right) { matchRight() }
    }

    /// Keeps the right side's engine to one that can run its model, and another than the left's when both run the same one.
    private func matchRight() {
        let can = engines(for: rightModel)
        if !can.contains(rightEngine) { rightEngine = "" }
        guard right == Self.sameAsLeft, leftSide.key == rightSide.key else { return }
        let usual = app.textModels.first { $0.name == left }.flatMap { app.preferredEngine($0) }
        rightEngine = can.first { $0 != (leftEngine.isEmpty ? usual : leftEngine) } ?? ""
    }

    // MARK: saved comparisons

    private var savedList: some View {
        VStack(spacing: 0) {
            Button {
                stopAll()
                results = [:]; suite = [:]; measures = [:]; stages = [:]; shown = 1; currentID = nil; selection = nil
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
        right = s.dropFirst().first?.model ?? ""
        if right == left, !right.isEmpty { right = Self.sameAsLeft }
        rightEngine = s.dropFirst().first?.engine ?? ""; rightContext = s.dropFirst().first?.context ?? 0
        results = c.answers
        suite = c.suite
        measures = c.measures ?? [:]
        stages = [:]
        shown = measures.values.flatMap { $0.levels ?? [] }.map(\.requests).max() ?? 1
        requests = shown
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
        currentID = nil; selection = nil; results = [:]; suite = [:]; measures = [:]; stages = [:]; shown = 1
    }

    /// Saves what is on screen: a new record, or the open one when the prompt and models match.
    private func save() {
        guard !results.isEmpty || !suite.isEmpty else { return }
        let models = [left, rightModel]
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
            HStack(alignment: .top, spacing: 12) {
                column(selection: $left, engine: $leftEngine, context: $leftContext, side: leftSide)
                column(selection: $right, follows: true, engine: $rightEngine, context: $rightContext, side: rightSide)
            }
            .frame(minHeight: 0, maxHeight: .infinity)
            if !suite.isEmpty { SuiteGrid(models: sides.map(\.key), results: suite, running: suiteTask != nil ? running : nil) }
            ComparePanel(left: panelSide(leftSide, other: rightSide), right: panelSide(rightSide, other: leftSide), requests: shown, running: running != nil)
                .frame(minHeight: 0, maxHeight: .infinity)
            options
            ForEach(untold) { warning($0) }
            // The prompt sits at the bottom, as in Chat, so the answers get the middle of the screen.
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask both the same thing", text: $prompt, axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.roundedBorder)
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
                        .help("Starts each side with its engine and context and asks it, one after the other, so each has the whole Mac.")
                        .buttonStyle(.borderedProminent)
                        .disabled(!ready || prompt.isEmpty || suiteTask != nil)
                }
            }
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

    private func column(selection: Binding<String>, follows: Bool = false, engine: Binding<String>, context: Binding<Int>, side: CompareSide) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let same: [Dropdown<String>.Option] = !follows || left.isEmpty ? [] : [.init(value: Self.sameAsLeft, title: "Same model as the left  ·  \(app.textModels.first { $0.name == left }.map(ModelNames.line) ?? left)", dividerAfter: true, symbol: "equal.circle", tint: .secondaryLabelColor)]
            let gone = selection.wrappedValue != Self.sameAsLeft && !selection.wrappedValue.isEmpty && !app.textModels.contains(where: { $0.name == selection.wrappedValue })
            Dropdown(same + app.modelPickerOptions(showFormat: true) + (gone ? [.init(value: selection.wrappedValue, title: "\(selection.wrappedValue) (no longer on this Mac)")] : []),
                     selection: selection, placeholder: "Choose a model")
            // The same model can be raced against itself on another engine or context.
            FlowRow(spacing: 6) {
                Dropdown([("", "Engine: Ghost State picks")] + engines(for: side.model).map { ($0, "Engine: \(app.engineName($0))") },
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
                VStack(alignment: .leading, spacing: 6) {
                    if let r = results[side.key] {
                        if shown > 1 { Text("The first request's answer, kept to \(LoadTest.answerTokens) tokens").font(.caption).foregroundStyle(Spectral.inkTertiary) }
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
    private func prepare(_ side: CompareSide, requests: Int = 1) async -> String? {
        guard let model = app.textModels.first(where: { $0.name == side.model }) else {
            results[side.key] = ChatTurn(role: "assistant", text: "", error: "\(side.model) is no longer on this Mac.")
            return nil
        }
        guard let engine = side.engine.isEmpty ? app.preferredEngine(model) : side.engine else {
            results[side.key] = ChatTurn(role: "assistant", text: "", error: "No installed engine can run \(ModelNames.title(model)).")
            return nil
        }
        let context = side.context ?? app.router.routerModelContext?[model.id] ?? app.router.routerContextTokens ?? 32768
        var options = LaunchOptions(contextTokens: context)
        if requests > 1 {
            options.parallel = requests
            // Most engines share one memory of the conversation between all the requests; the person's own are given what was chosen.
            if app.engines.first(where: { $0.id == engine })?.custom == nil, side.context == nil { options.contextTokens = max(context, requests * LoadTest.tokensEach) }
        }
        do {
            let seconds = try await app.startAndWait(model, on: engine, options: options)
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

    /// Asks each side in turn, following it as it answers.
    private func run() {
        results = [:]; measures = [:]; stages = [:]
        let sides = sides, text = prompt, port = app.routerPort
        let rounds = requests == 1 ? [1] : stepUp ? LoadTest.steps(to: requests) : [requests]
        shown = rounds[0]
        task = Task {
            for side in sides {
                if Task.isCancelled { break }
                running = side.key
                // Start this side's exact setup first: the router then answers on it.
                guard let engine = await prepare(side, requests: requests) else { continue }
                let strained = app.state.map { $0.system.pressure != .normal } ?? false
                for n in rounds {
                    if Task.isCancelled { break }
                    if n > 1, !strained, app.state?.system.pressure == .warning || app.state?.system.pressure == .critical {
                        var l = LoadLevel(requests: n); l.problem = "Stopped before \(n) at once: this Mac is running short of memory."
                        measures[side.key]?.levels?.append(l)
                        break
                    }
                    await round(n, side: side, engine: engine, text: text, port: port)
                }
            }
            let finished = !Task.isCancelled
            running = nil
            task = nil
            if finished { save() }
        }
    }

    /// One round: `n` requests sent together, drawn while they are answered.
    private func round(_ n: Int, side: CompareSide, engine: String, text: String, port: Int) async {
        let key = side.key, meter = LoadMeter(requests: n), several = requests > 1
        shown = max(shown, n)
        results[key] = ChatTurn(role: "assistant", text: "")
        measures[key]?.trail = []
        let work = Task { await LoadTest.round(model: side.model, prompts: LoadTest.prompts(text, requests: n, shared: several), maxTokens: several ? LoadTest.answerTokens : nil, port: port, client: "Ghost State Compare", meter: meter) }
        let ended = LockedBox(false)
        Task { _ = await work.value; ended.set(true) }
        var counts = [0], stopped: String?, ticks = 0, peak: UInt64 = 0
        while !ended.get() {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { work.cancel(); _ = await work.value; return }
            ticks += 1
            show(meter.now, key)
            if ticks % 2 == 0 {
                counts.append(meter.now.pieces)
                // Over the last second, so one late piece doesn't make it jump.
                let back = max(0, counts.count - 3)
                measures[key]?.trail?.append(Double(counts[counts.count - 1] - counts[back]) / (Double(counts.count - 1 - back) * CompareMeasure.trailStep))
                if let now = app.engines.first(where: { $0.id == engine })?.footprintBytes { peak = max(peak, now); measures[key]?.memoryBytes = now }
            }
            if n > 1, stopped == nil, app.state?.system.pressure == .critical {
                stopped = "Stopped at \(n) at once: this Mac ran short of memory."
                work.cancel()
            }
        }
        var level = await work.value
        let end = meter.now
        show(end, key)
        results[key]?.stats = end.stats
        // Several are kept short on purpose.
        if several { results[key]?.stats?.stoppedAtLimit = nil }
        results[key]?.error = end.error
        // Pieces are about a token each; now the real count is known.
        if end.pieces > 0, level.tokens > 0 {
            let k = Double(level.tokens) / Double(end.pieces)
            measures[key]?.trail = measures[key]?.trail?.map { $0 * k }
        }
        // Memory once it has answered, so the context it filled is counted.
        let memory = await app.engineMemory(engine)
        if let memory { measures[key]?.memoryBytes = memory; peak = max(peak, memory) }
        measures[key]?.peakBytes = max(peak, measures[key]?.peakBytes ?? 0)
        if several {
            level.memoryBytes = memory
            if let stopped { level.problem = stopped }
            measures[key]?.levels = (measures[key]?.levels ?? []) + [level]
        }
    }

    private func show(_ s: LoadMeter.Snapshot, _ key: String) {
        if stages[key] != s.stages { stages[key] = s.stages }
        guard results[key]?.text != s.text || results[key]?.thinking != s.thinking else { return }
        results[key]?.text = s.text
        results[key]?.thinking = s.thinking
    }

    private func panelSide(_ side: CompareSide, other: CompareSide) -> ComparePanel.Side {
        let m = measures[side.key], r = results[side.key], st = stages[side.key] ?? []
        let state: String
        if running == side.key {
            state = r == nil ? "Starting…" : st.allSatisfy { $0 == .waiting } ? "Reading the prompt…" : r?.text.isEmpty == true && r?.thinking.isEmpty == false ? "Thinking…" : "Answering…"
        } else if r?.error != nil { state = "Failed" }
        else if r?.stats != nil || m?.levels != nil { state = "Finished" }
        else { state = running != nil ? "Waiting its turn" : "Not run yet" }
        // The model's name only when it tells the sides apart.
        let engine = (m?.engine ?? (side.engine.isEmpty ? nil : side.engine)).map(app.engineName)
        let title = side.model == other.model ? [engine ?? "Ghost State picks", side.context.map { "\($0 / 1024)K" }].compactMap { $0 }.joined(separator: ", ") : sideTitle(side)
        return .init(title: title, measure: m, stats: r?.stats, stages: st, state: state)
    }

    /// Engines of the person's own that will keep some requests waiting, or may.
    private var untold: [CustomEngine] {
        guard requests > 1 else { return [] }
        var seen: Set<String> = []
        return sides.compactMap { s in
            let id = s.engine.isEmpty ? app.textModels.first { $0.name == s.model }.flatMap { app.preferredEngine($0) } : s.engine
            return app.engines.first { $0.id == id }?.custom
        }
        .filter { !$0.toldRequests && ($0.requestLimit ?? 0) < requests && seen.insert($0.id).inserted }
    }

    private func warning(_ e: CustomEngine) -> some View {
        let fixed = e.tellingRequests(flag: requestFlags[e.id])
        let isRunning = app.engines.first { $0.id == e.id }?.run != nil
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Spectral.amber).accessibilityHidden(true)
            Text(e.requestLimit.map { "\(e.name) is set to \($0) at a time, so the other \(requests - $0) will wait." }
                 ?? "\(e.name) isn't told how many requests to expect, so some may wait.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let fixed {
                Button(fixing == e.id ? "Fixing…" : isRunning ? "Stop It and Fix" : "Fix") { fix(fixed, stop: isRunning) }
                    .disabled(fixing != nil)
                    .help("Changes its start options to: \(fixed.arguments)")
            } else {
                Text("If it has an option for that, add it to its start options with {requests}.").foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Spectral.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .disabled(task != nil || suiteTask != nil)
        .task(id: e.program) {
            guard e.requestLimit == nil, requestFlags[e.id] == nil else { return }
            let program = e.program
            requestFlags[e.id] = await Task.detached { EngineHints.requestFlag(program: program) }.value
        }
    }

    private func fix(_ e: CustomEngine, stop: Bool) {
        fixing = e.id
        Task {
            if stop { await app.stopAndWait(e.id) }
            _ = await app.saveEngine(e)
            fixing = nil
        }
    }

    private var options: some View {
        FlowRow(spacing: 12) {
            HStack(spacing: 6) {
                Text("Requests at once").help("How many copies of the question are sent together. They share a long opening and end differently, like agents working on one project; each answer stops at \(LoadTest.answerTokens) tokens, so both engines do the same work.")
                TextField("Requests at once", value: Binding { requests } set: { requests = min(max(1, $0), LoadTest.most) }, format: .number)
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 46)
                Stepper("Requests at once", value: $requests, in: 1...LoadTest.most).labelsHidden()
            }
            Toggle(requests > 1 ? "Step up to it: \(LoadTest.steps(to: requests).map(String.init).joined(separator: ", "))" : "Step up to it", isOn: $stepUp)
                .toggleStyle(.checkbox).disabled(requests == 1).frame(height: 24)
                .help("Tries fewer first, and charts how each engine copes as more arrive.")
            if let why = notReady { Text(why).foregroundStyle(Spectral.amber) }
        }
        .font(.callout)
        .disabled(task != nil || suiteTask != nil)
    }
}
