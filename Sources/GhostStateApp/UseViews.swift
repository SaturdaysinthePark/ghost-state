import GhostCore
import SwiftUI

// MARK: - Connect

/// Settings to paste into coding tools, pointing them at the model router.
struct ConnectView: View {
    @Environment(AppModel.self) private var app
    @State private var tool: ConnectGuide.Tool = .claudeCode
    @State private var modelName = ""

    private var models: [ModelRecord] { app.textModels }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(title: "One address for every model", systemImage: "point.3.filled.connected.trianglepath.dotted")
                    Text("Coding tools and scripts talk to Ghost State instead of a single engine. Ask for any model by name: Ghost State starts it on the right engine (stopping another model first if memory needs it) and answers with the OpenAI or Anthropic API.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text("\(ConnectGuide.baseURL(port: app.routerPort))/v1").font(.title3.monospaced()).textSelection(.enabled)
                        CopyButton(text: "\(ConnectGuide.baseURL(port: app.routerPort))/v1")
                    }
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            Text("Context for models it starts").foregroundStyle(.secondary)
                            Picker("", selection: Binding(get: { app.router.routerContextTokens ?? 32768 },
                                                          set: { app.updateRouter(context: $0) })) {
                                ForEach([8192, 16384, 32768, 65536, 131072], id: \.self) { Text("\(Fmt.tokens($0)) tokens").tag($0) }
                            }
                            .labelsHidden().fixedSize()
                        }
                        GridRow {
                            Text("When a tool asks for an unknown model").foregroundStyle(.secondary)
                            Picker("", selection: Binding(get: { app.router.routerDefaultModelID ?? "" },
                                                          set: { app.updateRouter(defaultModelID: $0) })) {
                                Text("Use the running model").tag("")
                                ForEach(models) { Text("Use \($0.name)").tag($0.id) }
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                    .font(.callout)
                }
                .glassCard()

                ConnectedTools()

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Picker("Tool", selection: $tool) {
                            ForEach(ConnectGuide.Tool.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        Spacer()
                        Picker("Model", selection: $modelName) {
                            ForEach(models) { Text($0.name).tag($0.name) }
                        }
                        .frame(maxWidth: 360)
                    }
                    let snip = ConnectGuide.snippet(for: tool, model: modelName.isEmpty ? "MODEL" : modelName,
                                                    port: app.routerPort, contextTokens: app.router.routerContextTokens ?? 32768)
                    Text(snip.instructions).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ZStack(alignment: .topTrailing) {
                        Text(snip.text)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
                        CopyButton(text: snip.text).padding(8)
                    }
                    if tool == .claudeCode {
                        Label("Claude Code needs a model that handles tool calls well; larger coding models do best. The first request waits while the model loads.",
                              systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .glassCard()
            }
            .padding(20)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Connect")
        .onAppear {
            if modelName.isEmpty {
                modelName = app.runningEngine?.run?.modelName ?? models.first?.name ?? ""
            }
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

/// The same prompt to two models, one after the other (they rarely fit in memory together).
struct CompareView: View {
    @Environment(AppModel.self) private var app
    @State private var left = ""
    @State private var right = ""
    @State private var prompt = "Write a Python function that returns the n-th Fibonacci number iteratively, with a docstring and two doctests."
    @State private var results: [String: ChatTurn] = [:]
    @State private var running: String?
    @State private var task: Task<Void, Never>?
    @State private var suite: [String: [CodingSuite.Result]] = [:]
    @State private var suiteTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Prompt", text: $prompt, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
            HStack {
                Text("Models run one after the other, so each gets the whole Mac's memory.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if suiteTask != nil {
                    Button("Stop Tests", systemImage: "stop.fill") { suiteTask?.cancel(); suiteTask = nil; running = nil }
                } else {
                    Button("Coding Tests", systemImage: "checklist") { runSuite() }
                        .disabled(left.isEmpty || right.isEmpty || left == right || task != nil)
                        .help("\(CodingSuite.tasks.count) small Python tasks for each model; their code is checked in a sandbox (no network, no writes outside a scratch folder)")
                }
                if task != nil {
                    Button("Stop", systemImage: "stop.fill") { task?.cancel(); task = nil; running = nil }
                } else {
                    Button("Compare", systemImage: "play.fill", action: run)
                        .buttonStyle(.borderedProminent)
                        .disabled(left.isEmpty || right.isEmpty || left == right || prompt.isEmpty)
                }
            }
            if !suite.isEmpty { SuiteGrid(models: [left, right], results: suite, running: suiteTask != nil ? running : nil) }
            if let a = results[left]?.stats, let b = results[right]?.stats, running == nil {
                ResultStrip(left: (left, a), right: (right, b))
            }
            HStack(alignment: .top, spacing: 12) {
                column(selection: $left)
                column(selection: $right)
            }
        }
        .padding(16)
        .navigationTitle("Compare")
        .onAppear {
            // The two smallest models that fit (each runs alone, so each needs the whole Mac).
            let fitting = app.textModels
                .filter { app.fit($0, context: 8192, options: LaunchOptions(contextTokens: 8192))?.verdict != .tooBig }
                .sorted { $0.sizeBytes < $1.sizeBytes }
            let names = (fitting.isEmpty ? app.textModels.sorted { $0.sizeBytes < $1.sizeBytes } : fitting).map(\.name)
            if left.isEmpty { left = names.first ?? "" }
            if right.isEmpty { right = names.dropFirst().first ?? "" }
        }
    }

    private func column(selection: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Model", selection: selection) {
                ForEach(app.textModels) { Text($0.name).tag($0.name) }
            }
            .labelsHidden()
            ScrollView {
                Group {
                    if let r = results[selection.wrappedValue] {
                        TurnView(turn: r)
                    } else if running == selection.wrappedValue {
                        HStack { ProgressView().controlSize(.small); Text("Starting…").foregroundStyle(.secondary) }
                    } else {
                        Text("No answer yet.").foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .glassCard(cornerRadius: 14, padding: 12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func runSuite() {
        suite = [:]
        let models = [left, right], port = app.routerPort
        suiteTask = Task {
            for m in models {
                if Task.isCancelled { break }
                running = m
                suite[m] = []
                _ = await CodingSuite.run(model: m, port: port) { r in
                    Task { @MainActor in suite[m, default: []].append(r) }
                }
            }
            running = nil
            suiteTask = nil
        }
    }

    private func run() {
        results = [:]
        let models = [left, right], text = prompt, port = app.routerPort
        task = Task {
            for m in models {
                if Task.isCancelled { break }
                running = m
                results[m] = ChatTurn(role: "assistant", text: "")
                do {
                    for try await event in RouterChat.stream(model: m, messages: [.init(role: "user", content: text)], temperature: 0, port: port, client: "Ghost State Compare") {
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
            }
            running = nil
            task = nil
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
            CardTitle(title: "Connected tools", systemImage: "dot.radiowaves.left.and.right")
            if tools.isEmpty {
                Text("No tool has used the router in the last 24 hours. Paste the settings below into a tool, send it a message, and it shows up here.")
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
        .glassCard()
    }
}
