import AppKit
import GhostCore
import SwiftUI
import UniformTypeIdentifiers

struct ChatTurn: Identifiable, Hashable, Codable {
    var id = UUID()
    var role: String
    var text: String
    var thinking = ""
    var stats: RouterChat.Stats?
    var error: String?
    /// Pictures sent with the message (JPEG). Kept in the chat's own file, so they go when it does.
    var images: [Data]?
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
/// An empty chat: whether its model is ready, and three things to try.
/// The credit a model's licence asks for while it is in use. Loyal's Puli models ask for one.
private enum ModelCredit {
    static func of(_ model: String) -> String? {
        guard model.lowercased().contains("puli") else { return nil }
        return "Powered by Loyal Puli\(model.contains("1.5") ? " 1.5" : "") by Loyal"
    }
}

private struct ChatStart: View {
    @Environment(AppModel.self) private var app
    let model: String
    let use: (String) -> Void
    private static let examples = [("Explain something", "What is a local AI model? Explain it in plain words."),
                                   ("Rewrite something", "Make this friendlier and shorter: \"Please be advised that the meeting scheduled for Tuesday has been moved to Thursday.\""),
                                   ("Write some code", "Write a Python script that renames the photos in a folder by the date they were taken.")]
    var body: some View {
        let running = app.runningEngines.contains { $0.run?.modelName == model }
        VStack(spacing: 18) {
            GhostOrb(mode: .idle, size: 96)
            VStack(spacing: 4) {
                Text(model.isEmpty ? "Chat with a local model" : running ? "\(ModelNames.title(name: model)) is running on your Mac" : ModelNames.title(name: model))
                    .font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                Text(model.isEmpty ? "Choose a model above to start." : running ? "Ask anything, or try one of these." : "It starts when you send a message. Try one of these.")
                    .foregroundStyle(Spectral.inkSecondary)
            }
            HStack(alignment: .top, spacing: 10) {
                ForEach(Self.examples, id: \.0) { title, text in
                    Button { use(text) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(title).font(.callout.weight(.semibold))
                            Text(text).font(.caption).foregroundStyle(Spectral.inkSecondary).multilineTextAlignment(.leading).lineLimit(4)
                        }
                        .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
                        .spectralCard(padding: 13).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Puts this in the message box")
                }
            }
            HStack(spacing: 14) {
                Button("Connect a Tool") { app.linkScreen = .connect }
                Button("Find More Models") { app.linkScreen = .discover }
            }
            .buttonStyle(.link).font(.callout)
        }
        .frame(maxWidth: 680).frame(maxWidth: .infinity)
    }
}

struct ChatView: View {
    @Environment(AppModel.self) private var app
    @State private var conversations: [Conversation] = []
    @State private var current = Conversation(title: "New chat", model: "", system: "", turns: [], updated: Date())
    @State private var input = ""
    /// Pictures to send with the next message.
    @State private var pictures: [Data] = []
    @State private var pictureProblem: String?
    @State private var choosing = false
    @State private var dropping = false
    @State private var task: Task<Void, Never>?
    @State private var selection: UUID?
    /// The conversation being answered, which may no longer be the one on screen.
    @State private var streamingID: UUID?
    /// Conversations deleted here: an answer still finishing never saves one back.
    @State private var deletedIDs: Set<UUID> = []

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            conversation
        }
        .navigationTitle("Chat")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            for url in (try? result.get()) ?? [] {
                let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                add(try? Data(contentsOf: url))
            }
        }
        .onDrop(of: [.image, .fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    _ = p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in Task { @MainActor in add(data) } }
                } else {
                    _ = p.loadObject(ofClass: URL.self) { url, _ in let data = url.flatMap { try? Data(contentsOf: $0) }; Task { @MainActor in add(data) } }
                }
            }
            return !providers.isEmpty
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 12).strokeBorder(Spectral.cobalt, style: StrokeStyle(lineWidth: 2, dash: [6])).padding(6).allowsHitTesting(false) } }
        // Text pastes into the message as usual; a picture on the clipboard is added.
        .onPasteCommand(of: [.png, .tiff, .jpeg]) { providers in
            for p in providers {
                guard let type = p.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { continue }
                _ = p.loadDataRepresentation(forTypeIdentifier: type) { data, _ in Task { @MainActor in add(data) } }
            }
        }
        .onAppear {
            conversations = Conversation.loadAll()
            if current.model.isEmpty { current.model = app.defaultChatModel }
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
            .padding(.horizontal, Spectral.pageInset).padding(.vertical, 12)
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
                            // An answer still streaming into it stops, and is not saved back.
                            deletedIDs.insert(c.id)
                            if streamingID == c.id { task?.cancel(); task = nil }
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
                Dropdown(app.modelPickerOptions(), selection: $current.model, placeholder: "Choose a model")
                    .frame(maxWidth: 380)
                TextField("System prompt (optional)", text: $current.system).textFieldStyle(.roundedBorder)
            }
            .padding(12)
            if let credit = ModelCredit.of(current.model) {
                Link(credit, destination: URL(string: "https://loyal.ai")!).font(.caption).padding(.bottom, 8)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if current.turns.isEmpty {
                            ChatStart(model: current.model) { input = $0 }.padding(.top, 40)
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
            if !pictures.isEmpty || pictureProblem != nil { pictureStrip }
            HStack(alignment: .bottom) {
                Button { choosing = true } label: { Label("Add Picture", systemImage: "photo.badge.plus") }
                    .disabled(cannotSee != nil)
                    .help(cannotSee ?? "Add a picture. You can also drop one here or paste it.")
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
                        .disabled((input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pictures.isEmpty) || current.model.isEmpty || (!pictures.isEmpty && cannotSee != nil))
                }
            }
            .padding(12)
        }
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pictures.isEmpty, pictures.isEmpty || cannotSee == nil, task == nil, !current.model.isEmpty else { return }
        input = ""
        if current.turns.isEmpty { current.title = text.isEmpty ? "Picture" : String(text.prefix(60)) }
        current.turns.append(ChatTurn(role: "user", text: text, images: pictures.isEmpty ? nil : pictures))
        pictures = []; pictureProblem = nil
        // Kept before the answer starts: switching away or quitting mid-answer never loses the question.
        current.updated = Date()
        store(current)
        generate()
    }

    /// Saves `c` and puts it at the top of the list, unless it was deleted.
    private func store(_ c: Conversation) {
        guard !deletedIDs.contains(c.id) else { return }
        c.save()
        conversations.removeAll { $0.id == c.id }
        conversations.insert(c, at: 0)
    }

    /// Asks again for the last answer.
    private func retry() {
        guard task == nil, current.turns.last?.role == "assistant" else { return }
        current.turns.removeLast()
        generate()
    }

    /// The chosen model, and why it can't be sent a picture (nil: it can).
    private var chosen: ModelRecord? { app.textModels.first { $0.name == current.model } }
    private var cannotSee: String? {
        guard let m = chosen else { return "Choose a model first." }
        let able = ChatImage.engines(for: m)
        // The engine it runs on, else the one it would start on.
        let engine = app.engines.first { $0.run?.modelID == m.id }.map { EngineCopy.base($0.id) } ?? app.preferredEngine(m)
        if let engine, able.contains(engine) { return nil }
        if let other = able.first { return "\(ModelNames.title(m)) can see pictures on \(app.engineName(other)), not on \(engine.map(app.engineName) ?? "this engine"). Choose the engine in Models." }
        let others = app.textModels.filter { m in !(app.preferredEngine(m).map { !ChatImage.engines(for: m).contains($0) } ?? true) }
        return "\(ModelNames.title(m)) reads text only." + (others.first.map { " \(ModelNames.title($0)) can see pictures." } ?? "")
    }

    private func add(_ data: Data?) {
        guard cannotSee == nil else { pictureProblem = cannotSee; return }
        guard pictures.count < 8 else { pictureProblem = "Up to 8 pictures go with one message."; return }
        guard let data, let ready = ChatImage.prepared(data) else { pictureProblem = "That isn't a picture Ghost State can read."; return }
        pictures.append(ready); pictureProblem = nil
    }

    private var pictureStrip: some View {
        HStack(spacing: 10) {
            ForEach(Array(pictures.enumerated()), id: \.offset) { i, data in
                Picture(data: data, height: 52).overlay(alignment: .topTrailing) {
                    Button { pictures.remove(at: i) } label: { Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.7)) }
                        .buttonStyle(.plain).padding(3).help("Remove").accessibilityLabel("Remove picture \(i + 1)")
                }
            }
            if let pictureProblem { Text(pictureProblem).font(.callout).foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true) }
            else if let cannotSee { Text(cannotSee).font(.callout).foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true) }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.top, 10)
    }

    private func generate() {
        let sees = cannotSee == nil   // a model that reads text only gets the chat without its pictures
        var history: [RouterChat.Message] = current.system.isEmpty ? [] : [.init(role: "system", content: current.system)]
        history += current.turns.filter { $0.error == nil }.map { .init(role: $0.role, content: $0.text, images: sees ? $0.images ?? [] : []) }
        current.turns.append(ChatTurn(role: "assistant", text: ""))
        // The answer goes into this conversation, by its own copy: New Chat, another chat or Delete
        // while it streams never sends it (or its save) to whatever is open by then.
        var convo = current
        let index = convo.turns.count - 1
        let model = convo.model, port = app.routerPort
        let id = convo.id
        streamingID = id
        task = Task {
            @MainActor func show() { if current.id == id { current.turns = convo.turns } }
            do {
                for try await event in RouterChat.stream(model: model, messages: history, port: port) {
                    switch event {
                    case .thinking(let t): convo.turns[index].thinking += t
                    case .text(let t): convo.turns[index].text += t
                    case .done(let s): convo.turns[index].stats = s
                    }
                    show()
                }
            } catch is CancellationError {
            } catch {
                convo.turns[index].error = error.localizedDescription
                show()
            }
            // Only this answer's own bookkeeping: a newer one may have started meanwhile.
            if streamingID == id { task = nil; streamingID = nil }
            convo.updated = Date()
            store(convo)
            if current.id == id { current.updated = convo.updated; selection = id }
        }
    }
}

/// A picture in a chat.
struct Picture: View {
    let data: Data
    let height: CGFloat
    var body: some View {
        if let image = NSImage(data: data) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: height * 2.4, maxHeight: height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)).accessibilityLabel("Picture")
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
            if let images = turn.images, !images.isEmpty {
                FlowRow(spacing: 8) { ForEach(Array(images.enumerated()), id: \.offset) { _, data in Picture(data: data, height: 160) } }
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
            if turn.stats?.stoppedAtLimit == true {
                Label("Stopped at the length limit: the model may not have finished.", systemImage: "scissors")
                    .font(.caption).foregroundStyle(Spectral.amber)
            }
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
