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

// MARK: - Chat

struct ChatTurn: Identifiable, Hashable {
    let id = UUID()
    var role: String
    var text: String
    var thinking = ""
    var stats: RouterChat.Stats?
    var error: String?
}

/// A quick chat with any model, through the router (so it starts the model if needed).
struct ChatView: View {
    @Environment(AppModel.self) private var app
    @State private var modelName = ""
    @State private var system = ""
    @State private var input = ""
    @State private var turns: [ChatTurn] = []
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Model", selection: $modelName) {
                    ForEach(app.textModels) { Text($0.name).tag($0.name) }
                }
                .frame(maxWidth: 420)
                TextField("System prompt (optional)", text: $system).textFieldStyle(.roundedBorder)
                Button("Clear") { turns = [] }.disabled(turns.isEmpty || task != nil)
            }
            .padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if turns.isEmpty {
                            EmptyState(title: "Chat with a local model", systemImage: "bubble.left.and.bubble.right",
                                       message: "Pick a model and send a message. If it is not running, Ghost State starts it first.")
                                .padding(.top, 60)
                        }
                        ForEach(turns) { TurnView(turn: $0).id($0.id) }
                    }
                    .padding(16)
                }
                .onChange(of: turns.last?.text) { if let id = turns.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
            }
            Divider()
            HStack(alignment: .bottom) {
                TextField("Message", text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .onSubmit(send)
                    .padding(8)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                if task != nil {
                    Button("Stop", systemImage: "stop.fill") { task?.cancel(); task = nil }
                } else {
                    Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || modelName.isEmpty)
                }
            }
            .padding(12)
        }
        .navigationTitle("Chat")
        .onAppear { if modelName.isEmpty { modelName = app.runningEngine?.run?.modelName ?? app.textModels.first?.name ?? "" } }
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, task == nil, !modelName.isEmpty else { return }
        input = ""
        turns.append(ChatTurn(role: "user", text: text))
        var history: [RouterChat.Message] = system.isEmpty ? [] : [.init(role: "system", content: system)]
        history += turns.filter { $0.error == nil }.map { .init(role: $0.role, content: $0.text) }
        turns.append(ChatTurn(role: "assistant", text: ""))
        let index = turns.count - 1
        let model = modelName, port = app.routerPort
        task = Task {
            do {
                for try await event in RouterChat.stream(model: model, messages: history, port: port) {
                    switch event {
                    case .thinking(let t): turns[index].thinking += t
                    case .text(let t): turns[index].text += t
                    case .done(let s): turns[index].stats = s
                    }
                }
            } catch is CancellationError {
            } catch {
                turns[index].error = error.localizedDescription
            }
            task = nil
        }
    }
}

struct TurnView: View {
    let turn: ChatTurn
    @State private var showThinking = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(turn.role == "user" ? "You" : "Model").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if !turn.thinking.isEmpty {
                DisclosureGroup(isExpanded: $showThinking) {
                    Text(turn.thinking).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                } label: {
                    Label(turn.text.isEmpty && turn.stats == nil ? "Thinking…" : "Thought for a while", systemImage: "brain")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if turn.text.isEmpty && turn.thinking.isEmpty && turn.error == nil && turn.role == "assistant" {
                HStack { ProgressView().controlSize(.small); Text("Waiting for the model (it may be loading)…").foregroundStyle(.secondary) }
            }
            if !turn.text.isEmpty {
                Text(LocalizedStringKey(turn.text)).textSelection(.enabled)
            }
            if let e = turn.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled) }
            if let s = turn.stats { StatsLine(stats: s) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(turn.role == "user" ? AnyShapeStyle(.tint.opacity(0.10)) : AnyShapeStyle(.quaternary.opacity(0.35)),
                    in: RoundedRectangle(cornerRadius: 12))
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Prompt", text: $prompt, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
            HStack {
                Text("Models run one after the other, so each gets the whole Mac's memory.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if task != nil {
                    Button("Stop", systemImage: "stop.fill") { task?.cancel(); task = nil; running = nil }
                } else {
                    Button("Compare", systemImage: "play.fill", action: run)
                        .buttonStyle(.borderedProminent)
                        .disabled(left.isEmpty || right.isEmpty || left == right || prompt.isEmpty)
                }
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
