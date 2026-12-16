import AppKit
import GhostCore
import SwiftUI

struct ChatTurn: Identifiable, Hashable, Codable {
    var id = UUID()
    var role: String
    var text: String
    var thinking = ""
    var stats: RouterChat.Stats?
    var error: String?
}

/// A saved conversation: kept as JSON in Ghost State's data folder, newest first in the list.
struct Conversation: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var model: String
    var system: String
    var turns: [ChatTurn]
    var updated: Date

    static var folder: URL { GhostPaths.defaultStateDirectory.appendingPathComponent("chats", isDirectory: true) }

    static func loadAll() -> [Conversation] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }
            .compactMap { try? GhostJSON.decoder().decode(Conversation.self, from: Data(contentsOf: $0)) }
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

/// Chat with any model through the router (so it starts the model if needed), with saved
/// conversations, code blocks with copy, and retry.
struct ChatView: View {
    @Environment(AppModel.self) private var app
    @State private var conversations: [Conversation] = []
    @State private var current = Conversation(title: "New chat", model: "", system: "", turns: [], updated: Date())
    @State private var input = ""
    @State private var task: Task<Void, Never>?
    @State private var selection: UUID?

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            conversation
        }
        .navigationTitle("Chat")
        .onAppear {
            conversations = Conversation.loadAll()
            if current.model.isEmpty { current.model = app.runningEngine?.run?.modelName ?? app.textModels.first?.name ?? "" }
        }
        .onChange(of: selection) {
            guard let id = selection, id != current.id, let c = conversations.first(where: { $0.id == id }) else { return }
            task?.cancel(); task = nil
            current = c
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Button {
                task?.cancel(); task = nil
                current = Conversation(title: "New chat", model: current.model, system: current.system, turns: [], updated: Date())
                selection = nil
            } label: {
                Label("New Chat", systemImage: "square.and.pencil").frame(maxWidth: .infinity)
            }
            .padding(12)
            List(selection: $selection) {
                ForEach(conversations) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.title).lineLimit(1)
                        Text("\(c.model) · \(c.updated.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .tag(c.id)
                    .contextMenu {
                        Button("Delete", role: .destructive) {
                            c.delete()
                            conversations.removeAll { $0.id == c.id }
                            if current.id == c.id { current = Conversation(title: "New chat", model: current.model, system: "", turns: [], updated: Date()) }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if conversations.isEmpty { Text("Saved chats appear here.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Model", selection: $current.model) {
                    ForEach(app.textModels) { Text($0.name).tag($0.name) }
                }
                .frame(maxWidth: 380)
                TextField("System prompt (optional)", text: $current.system).textFieldStyle(.roundedBorder)
            }
            .padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if current.turns.isEmpty {
                            EmptyState(title: "Chat with a local model", systemImage: "bubble.left.and.bubble.right",
                                       message: "Pick a model and send a message. If it is not running, Ghost State starts it first. Chats are saved on this Mac.")
                                .padding(.top, 60)
                        }
                        ForEach(current.turns) { turn in
                            TurnView(turn: turn,
                                     onRetry: turn.id == current.turns.last?.id && turn.role == "assistant" && task == nil ? { retry() } : nil)
                                .id(turn.id)
                        }
                    }
                    .padding(16)
                }
                .onChange(of: current.turns.last?.text) { if let id = current.turns.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
            }
            Divider()
            HStack(alignment: .bottom) {
                TextField("Message", text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .onSubmit(send)
                    .padding(8)
                    .background(Spectral.inset, in: RoundedRectangle(cornerRadius: 8))
                if task != nil {
                    Button("Stop", systemImage: "stop.fill") { task?.cancel(); task = nil }
                } else {
                    Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || current.model.isEmpty)
                }
            }
            .padding(12)
        }
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, task == nil, !current.model.isEmpty else { return }
        input = ""
        if current.turns.isEmpty { current.title = String(text.prefix(60)) }
        current.turns.append(ChatTurn(role: "user", text: text))
        generate()
    }

    /// Asks again for the last answer.
    private func retry() {
        guard task == nil, current.turns.last?.role == "assistant" else { return }
        current.turns.removeLast()
        generate()
    }

    private func generate() {
        var history: [RouterChat.Message] = current.system.isEmpty ? [] : [.init(role: "system", content: current.system)]
        history += current.turns.filter { $0.error == nil }.map { .init(role: $0.role, content: $0.text) }
        current.turns.append(ChatTurn(role: "assistant", text: ""))
        let index = current.turns.count - 1
        let model = current.model, port = app.routerPort
        task = Task {
            do {
                for try await event in RouterChat.stream(model: model, messages: history, port: port) {
                    guard index < current.turns.count else { break }
                    switch event {
                    case .thinking(let t): current.turns[index].thinking += t
                    case .text(let t): current.turns[index].text += t
                    case .done(let s): current.turns[index].stats = s
                    }
                }
            } catch is CancellationError {
            } catch {
                if index < current.turns.count { current.turns[index].error = error.localizedDescription }
            }
            task = nil
            current.updated = Date()
            current.save()
            conversations.removeAll { $0.id == current.id }
            conversations.insert(current, at: 0)
            selection = current.id
        }
    }
}

struct TurnView: View {
    let turn: ChatTurn
    var onRetry: (() -> Void)? = nil
    @State private var showThinking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(turn.role == "user" ? "You" : "Model").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if turn.role == "assistant", !turn.text.isEmpty {
                    CopyButton(text: turn.text).help("Copy the answer")
                    if let onRetry {
                        Button(action: onRetry) { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).help("Ask again")
                    }
                }
            }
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
            ForEach(Array(MarkdownBlocks.split(turn.text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let t):
                    Text(LocalizedStringKey(t)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                case .code(let lang, let code):
                    CodeBlock(language: lang, code: code)
                }
            }
            if let e = turn.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(Spectral.danger).textSelection(.enabled) }
            if let s = turn.stats { StatsLine(stats: s) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(turn.role == "user" ? AnyShapeStyle(Spectral.cobalt.opacity(0.10)) : AnyShapeStyle(Spectral.inset),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Splits Markdown into prose and fenced code blocks (an unclosed fence, mid-stream, counts as code).
enum MarkdownBlocks {
    enum Block: Equatable { case text(String), code(String, String) }

    static func split(_ s: String) -> [Block] {
        var out: [Block] = []
        var prose: [Substring] = [], code: [Substring] = [], lang = "", inCode = false
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    out.append(.code(lang, code.joined(separator: "\n"))); code = []; inCode = false
                } else {
                    let p = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
                    if !p.isEmpty { out.append(.text(p)) }
                    prose = []; inCode = true
                    lang = line.trimmingCharacters(in: .whitespaces).dropFirst(3).trimmingCharacters(in: .whitespaces)
                }
            } else if inCode { code.append(line) } else { prose.append(line) }
        }
        if inCode { out.append(.code(lang, code.joined(separator: "\n"))) }
        let p = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if !p.isEmpty { out.append(.text(p)) }
        return out
    }
}

struct CodeBlock: View {
    let language: String
    let code: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: code).help("Copy the code")
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            Divider().opacity(0.5)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(.system(.callout, design: .monospaced)).textSelection(.enabled).padding(10)
            }
        }
        .background(Spectral.canvas.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Spectral.hairline))
    }
}
