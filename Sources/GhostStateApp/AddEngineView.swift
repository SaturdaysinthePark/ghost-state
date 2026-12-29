import GhostCore
import SwiftUI

/// Describes an engine of the person's own, tries it, and adds it (or changes one already added).
struct AddEngineView: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: CustomEngine
    /// A project already looked up (pictures only).
    var show: EngineLink?
    let done: (String?) -> Void
    @State private var kinds = ""
    @State private var modelID = ""
    @State private var saving = false
    @State private var link = ""
    @State private var found: EngineLink?
    @State private var looking = false
    /// The file being downloaded.
    @State private var fetching: String?
    @State private var linkProblem: String?
    /// What the server at the address said it has.
    @State private var look: ServerAddress.Look?
    @State private var checking = false

    private var isNew: Bool { draft.id.isEmpty }
    private var matches: [ModelRecord] {
        let adapter = CustomAdapter(draft)
        return app.models.filter { !$0.isPart && adapter.compatibility(with: $0).isCompatible }.sorted { $0.sizeBytes < $1.sizeBytes }
    }
    private var tryWith: ModelRecord? { matches.first { $0.id == modelID } ?? matches.first }

    var body: some View {
        let matches = draft.isServer ? [] : matches
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text(isNew ? "Add an engine" : "Edit \(draft.name)").font(.title2.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Button("Cancel") { app.stopEngineTest(); done(nil) }
                    Button(isNew ? "Add Engine" : "Save") { save() }
                        .buttonStyle(.borderedProminent).disabled(draft.problem != nil || saving)
                        .help(draft.problem ?? "You can add it before testing it")
                }
                if isNew { kindChoice }
                if draft.isServer { serverFields } else {
                    project
                    fields(matches)
                }
                test(matches)
                Text(draft.isServer ? "Chat, Compare and your tools can send it your prompts. Ghost State hasn't checked what it does with them." : "This program runs with your permissions, like any app you open. Ghost State hasn't checked what it does.")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(Spectral.pageInset)
            .frame(maxWidth: Spectral.readableWidth, alignment: .leading)
        }
        .solidHeader()
        .onAppear {
            kinds = draft.kinds.joined(separator: ", ")
            if found == nil { found = show }
            if link.isEmpty, let s = draft.source { link = "https://github.com/" + s }
        }
        // Ticked for a program in Downloads, which people clear out.
        .onChange(of: draft.program) { if !EngineFolder().keeps(draft), !EngineFolder().isDownloaded(draft.program) { draft.copied = EngineFolder.isPassing(draft.program) ? true : nil } }
        .onChange(of: kinds) {
            draft.kinds = kinds.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map { $0.lowercased() }
        }
    }

    // MARK: a program, or a server

    private var kindChoice: some View {
        HStack(spacing: 10) {
            choice("A program on this Mac", "Ghost State starts, stops and measures it.", on: !draft.isServer) { draft = CustomEngine() }
            choice("A server that's already running", "You start and stop it. Ghost State only connects.", on: draft.isServer) { draft = .server(); look = nil }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func choice(_ title: String, _ detail: String, on: Bool, pick: @escaping () -> Void) -> some View {
        Button { if !on { app.stopEngineTest(); pick() } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Spectral.cobalt : Spectral.inkTertiary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.callout.weight(.semibold)).foregroundStyle(Spectral.ink)
                    Text(detail).font(.caption).foregroundStyle(Spectral.inkSecondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Spectral.surface, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous).strokeBorder(on ? Spectral.cobalt : Spectral.hairline, lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityHint(detail).accessibilityAddTraits(on ? .isSelected : [])
    }

    private var address: Binding<String> {
        Binding { draft.address ?? "" } set: { new in
            guard new != draft.address else { return }
            draft.address = new; draft.serves = nil; look = nil
        }
    }

    private var serverFields: some View {
        let models = look?.models ?? draft.serves.map { $0.isEmpty ? [] : [$0] } ?? []
        return VStack(alignment: .leading, spacing: 12) {
            row("Address") {
                HStack(spacing: 8) {
                    TextField("Address", text: address, prompt: Text("http://127.0.0.1:8080/v1")).font(.callout.monospaced()).onSubmit { check() }
                    if checking { ProgressView().controlSize(.small).accessibilityLabel("Checking") }
                    Button("Check") { check() }.disabled(checking || (draft.address ?? "").isEmpty)
                }
                if let why = look?.problem {
                    Text(why).font(.caption).foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true)
                } else if let n = look?.models?.count {
                    Text(n == 0 ? "It answers, but has no models loaded." : n == 1 ? "It answers, with 1 model." : "It answers, with \(n) models.")
                        .font(.caption).foregroundStyle(n == 0 ? Spectral.amber : Spectral.ok)
                } else {
                    Text("A server on this Mac with an API like OpenAI's. Its own window or instructions say which address it uses.")
                        .font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            row("Name") { TextField("Name", text: $draft.name, prompt: Text("My server")) }
            Divider()
            row("Model") {
                if models.isEmpty {
                    Text("Read from the server when you press Check.").font(.callout).foregroundStyle(Spectral.inkTertiary)
                } else {
                    Dropdown(models.map { ($0, $0) }, selection: Binding(get: { draft.serves ?? "" }, set: { draft.serves = $0 }), placeholder: "Choose a model")
                }
                Text("Works in Chat, Compare and Connect. Its memory isn't measured.").font(.caption).foregroundStyle(Spectral.inkTertiary)
            }
        }
        .textFieldStyle(.roundedBorder)
        .spectralCard(padding: 16)
    }

    /// Asks the server for its models, and picks one when it can.
    private func check() {
        guard !checking, let typed = draft.address else { return }
        let at: ServerAddress
        do { at = try ServerAddress.read(typed) } catch { look = .init(problem: error.localizedDescription); return }
        checking = true
        Task {
            let l = await at.look()
            checking = false
            guard draft.address == typed else { return }
            look = l
            guard let models = l.models else { return }
            if !models.contains(draft.serves ?? "") { draft.serves = models.first { !$0.lowercased().contains("embed") } ?? models.first }
            if draft.name.isEmpty { draft.name = "Server \(at.port)" }
        }
    }

    // MARK: from GitHub

    private var project: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("GitHub link") {
                HStack(spacing: 8) {
                    TextField("GitHub link", text: $link, prompt: Text("https://github.com/owner/engine")).onSubmit { find() }
                    if looking { ProgressView().controlSize(.small).accessibilityLabel("Looking") }
                    Button("Find") { find() }.disabled(EngineLink.repo(link) == nil || looking || fetching != nil)
                }
                if let linkProblem {
                    Text(linkProblem).font(.caption).foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true)
                } else if let found {
                    Text("\(found.repo) \(found.tag)" + (found.published.map { ", published \($0.formatted(.relative(presentation: .named)))" } ?? "") + ". Files for this Mac:")
                        .font(.caption).foregroundStyle(Spectral.inkSecondary)
                    ForEach(found.files.prefix(8)) { f in file(f, in: found) }
                } else {
                    Text("Ghost State finds the Mac download and fills in the rest. Or choose a program you already have below.").font(.caption).foregroundStyle(Spectral.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .spectralCard(padding: 16)
    }

    private func file(_ f: EngineLink.File, in found: EngineLink) -> some View {
        let have = draft.source == found.repo && draft.release == found.tag && (draft.program as NSString).pathComponents.contains(f.name)
        return HStack(spacing: 8) {
            Text(f.name).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).help(f.url.absoluteString)
            Text(ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file)).font(.caption).foregroundStyle(Spectral.inkSecondary)
            Spacer(minLength: 8)
            if fetching == f.name { ProgressView().controlSize(.small); Text("Downloading…").font(.caption).foregroundStyle(Spectral.inkSecondary) }
            else if have { Label("Downloaded", systemImage: "checkmark").font(.caption).foregroundStyle(Spectral.ok) }
            else { Button("Download") { fetch(f) }.disabled(fetching != nil).accessibilityLabel("Download \(f.name)") }
        }
    }

    private func find() {
        guard EngineLink.repo(link) != nil, !looking else { return }
        looking = true; linkProblem = nil; found = nil
        Task {
            do { found = try await app.findEngine(link) } catch { linkProblem = error.localizedDescription }
            looking = false
        }
    }

    private func fetch(_ f: EngineLink.File) {
        fetching = f.name; linkProblem = nil
        let asked = link
        Task {
            do {
                var e = try await app.fetchEngine(asked, file: f.name)
                // A newer copy of one already set up keeps what was set.
                if !isNew { e.id = draft.id; e.port = draft.port; e.name = draft.name; e.arguments = draft.arguments; e.formats = draft.formats; e.kinds = draft.kinds }
                draft = e
                kinds = e.kinds.joined(separator: ", ")
            } catch { linkProblem = error.localizedDescription }
            fetching = nil
        }
    }

    // MARK: fields

    private func fields(_ matches: [ModelRecord]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            row("Program") {
                HStack(spacing: 8) {
                    TextField("Program", text: $draft.program, prompt: Text("/path/to/my-engine")).font(.callout.monospaced())
                    Button("Choose…") { choose() }
                }
                Text(programNote).font(.caption).foregroundStyle(programWrong ? Spectral.amber : Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
                if EngineFolder().keeps(draft) || EngineFolder().isDownloaded(draft.program) {
                    Label(isNew ? "Kept in Ghost State's engines folder once you add it" : "Ghost State's own copy, in its engines folder", systemImage: "checkmark.circle").font(.caption).foregroundStyle(Spectral.inkSecondary)
                } else {
                    Toggle("Copy it to Ghost State's engines folder", isOn: Binding(get: { draft.copied == true }, set: { draft.copied = $0 ? true : nil }))
                        .toggleStyle(.checkbox)
                        .help("Ghost State runs its own copy, so you can delete the download. Leave this off for a program that needs the files beside it, or one that updates itself, such as from Homebrew.")
                }
            }
            Divider()
            row("Name") { TextField("Name", text: $draft.name, prompt: Text("My engine")) }
            Divider()
            row("Start options") {
                TextField("Start options", text: $draft.arguments, prompt: Text("-m {model} --port {port} -c {context}"), axis: .vertical).font(.callout.monospaced())
                FlowRow(spacing: 6) {
                    Text("Fill in").font(.caption).foregroundStyle(Spectral.inkTertiary).padding(.vertical, 6)
                    ForEach(CustomEngine.presets, id: \.name) { p in
                        Chip(title: p.name, on: draft.arguments == p.arguments) { draft.arguments = p.arguments }.help(p.arguments)
                    }
                }
                if let command = command(matches.first { $0.id == modelID } ?? matches.first) {
                    Text("Ghost State fills in the purple parts. It will run:").font(.caption).foregroundStyle(Spectral.inkTertiary)
                    Text(command).font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            Divider()
            row("Models it reads") {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    format("GGUF", "gguf"); format("MLX", "mlx")
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Only these kinds").foregroundStyle(Spectral.inkSecondary)
                        TextField("Only these kinds", text: $kinds, prompt: Text("any")).frame(width: 190)
                            .help("As model files name them, with commas between: llama, qwen3. Leave it empty for any.")
                    }
                }
                if isNew, draft.source != nil || !draft.kinds.isEmpty {
                    Text("Filled in from the project. Check it, then press Test.").font(.caption).foregroundStyle(Spectral.inkTertiary)
                }
                Text(matches.isEmpty ? "None of your models match." : (matches.count == 1 ? "1 of your models matches: " : "\(matches.count) of your models match: ") + matches.prefix(4).map(\.name).joined(separator: ", ") + (matches.count > 4 ? "…" : ""))
                    .font(.caption).foregroundStyle(matches.isEmpty ? Spectral.amber : Spectral.ok).lineLimit(2)
                    .help(matches.map(\.name).joined(separator: "\n"))
            }
        }
        .textFieldStyle(.roundedBorder)
        .spectralCard(padding: 16)
    }

    private func row(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).font(.callout.weight(.semibold)).frame(width: 110, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) { content() }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func format(_ title: String, _ value: String) -> some View {
        Toggle(title, isOn: Binding(get: { draft.formats.contains(value) }, set: { on in
            draft.formats.removeAll { $0 == value }
            if on { draft.formats.append(value) }
        })).toggleStyle(.checkbox)
    }

    private var programWrong: Bool { !draft.program.isEmpty && draft.programProblem != nil }

    private var programNote: String {
        guard !draft.program.isEmpty else { return "The engine's server program, not a Terminal-only one." }
        if let why = draft.programProblem { return why }
        if let size = try? FileManager.default.attributesOfItem(atPath: (draft.program as NSString).resolvingSymlinksInPath)[.size] as? Int64 {
            return "\((draft.program as NSString).lastPathComponent) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
        }
        return ""
    }

    /// The command as it will run, with what Ghost State fills in coloured.
    private func command(_ model: ModelRecord?) -> AttributedString? {
        guard !draft.program.isEmpty, let words = CustomEngine.words(draft.arguments), !words.isEmpty else { return nil }
        var out = AttributedString((draft.program as NSString).lastPathComponent)
        for (word, filled) in zip(words, draft.expand(model: model.map { Fmt.path($0.path) } ?? "MODEL", port: draft.port == 0 ? 8400 : draft.port, context: 8192)) {
            var part = AttributedString(filled.contains(" ") ? "\"\(filled)\"" : filled)
            if word != filled { part.foregroundColor = Spectral.lilac }
            out += AttributedString(" ") + part
        }
        return out
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.program = url.path
        draft.source = nil; draft.release = nil
        if draft.name.isEmpty { draft.name = EngineHints.plain(url.lastPathComponent) }
        guard draft.arguments.isEmpty, draft.programProblem == nil else { return }
        // What the program says about itself, read from the file without running it.
        let path = url.path, known = app.models.filter { $0.format == .gguf }.map(\.architecture)
        Task {
            let h = await Task.detached { EngineHints.read(program: path, known: known) }.value
            guard draft.program == path, draft.arguments.isEmpty else { return }
            draft.arguments = h.arguments; draft.formats = h.formats
            kinds = h.kinds.joined(separator: ", ")
        }
    }

    // MARK: test

    /// The last try, when it was of what the form says now.
    private var result: EngineTest? {
        if draft.isServer {
            guard let t = app.engineTest, t.engine.isServer, t.engine.serves == draft.serves, t.engine.address == (try? ServerAddress.read(draft.address ?? ""))?.url else { return nil }
            return t
        }
        guard let t = app.engineTest, !t.engine.isServer, t.engine.program == draft.program, t.engine.copied == draft.copied, t.engine.arguments == draft.arguments.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return t
    }

    private func test(_ matches: [ModelRecord]) -> some View {
        let r = result, busy = app.engineTest?.finished == false
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Test").font(.headline)
                if !draft.isServer {
                Text("with").foregroundStyle(Spectral.inkSecondary)
                Dropdown(matches.map { ($0.id, $0.name) }, selection: Binding(get: { tryWith?.id ?? "" }, set: { modelID = $0 }), placeholder: "No model matches", compact: true)
                    .disabled(matches.isEmpty || busy)
                }
                Spacer(minLength: 8)
                if busy {
                    Button("Stop") { app.stopEngineTest() }
                } else {
                    Button(r == nil ? "Test" : "Test Again") {
                        if draft.isServer { app.testEngine(draft, modelID: "") } else if let m = tryWith { app.testEngine(draft, modelID: m.id) }
                    }
                    .disabled(draft.problem != nil || (!draft.isServer && tryWith == nil))
                }
            }
            if let r {
                ForEach(Array(r.steps.enumerated()), id: \.offset) { _, s in step(s) }
                if r.blockedByMac {
                    HStack(spacing: 8) {
                        Button("Open Privacy & Security") {
                            if let u = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") { NSWorkspace.shared.open(u) }
                        }
                        Text("Allow it there if you trust it, then test again.").font(.caption).foregroundStyle(Spectral.inkSecondary)
                    }
                }
                if !draft.isServer, r.finished, !r.passed || !r.output.isEmpty { output(r.output) }
            } else {
                Text(draft.problem ?? (draft.isServer ? "Asks it one question and measures its speed." : "Starts it, asks one question, measures its speed and stops it."))
                    .font(.callout).foregroundStyle(Spectral.inkSecondary)
            }
        }
        .spectralCard(padding: 16)
    }

    private func step(_ s: EngineTest.Step) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                switch s.mark {
                case .doing: ProgressView().controlSize(.mini).accessibilityLabel("Working")
                case .done: Image(systemName: "checkmark").foregroundStyle(Spectral.ok).accessibilityLabel("Done")
                case .warning: Image(systemName: "exclamationmark.triangle").foregroundStyle(Spectral.amber).accessibilityLabel("Warning")
                case .failed: Image(systemName: "xmark").foregroundStyle(Spectral.danger).accessibilityLabel("Failed")
                }
            }
            .frame(width: 16)
            Text(s.title).fontWeight(s.mark == .failed ? .semibold : .regular).frame(width: 190, alignment: .leading)
            Text(s.detail).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .font(.callout)
    }

    private func output(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("What it printed").font(.caption).foregroundStyle(Spectral.inkTertiary)
                Spacer()
                if !text.isEmpty { CopyButton(text: text).help("Copy what it printed") }
            }
            ScrollView {
                Text(text.isEmpty ? "Nothing." : text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .frame(height: text.isEmpty ? 34 : 150)
            .background(Spectral.inset, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func save() {
        saving = true
        Task {
            if let id = await app.saveEngine(draft) { done(id) }
            saving = false
        }
    }
}
