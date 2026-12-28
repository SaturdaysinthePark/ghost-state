import GhostCore
import SwiftUI

/// Describes an engine of the person's own, tries it, and adds it (or changes one already added).
struct AddEngineView: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: CustomEngine
    let done: (String?) -> Void
    @State private var kinds = ""
    @State private var modelID = ""
    @State private var saving = false

    private var isNew: Bool { draft.id.isEmpty }
    private var matches: [ModelRecord] {
        let adapter = CustomAdapter(draft)
        return app.models.filter { !$0.isPart && adapter.compatibility(with: $0).isCompatible }.sorted { $0.sizeBytes < $1.sizeBytes }
    }
    private var tryWith: ModelRecord? { matches.first { $0.id == modelID } ?? matches.first }

    var body: some View {
        let matches = matches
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
                Text("A program on this Mac that loads a model and answers at an address like OpenAI's. Ghost State starts, stops and measures it.")
                    .font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                fields(matches)
                test(matches)
                Text("This program runs with your permissions, like any app you open. Ghost State hasn't checked what it does.")
                    .font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(Spectral.pageInset)
            .frame(maxWidth: Spectral.readableWidth, alignment: .leading)
        }
        .solidHeader()
        .onAppear { kinds = draft.kinds.joined(separator: ", ") }
        // Ticked for a program in Downloads, which people clear out.
        .onChange(of: draft.program) { if !EngineFolder().keeps(draft) { draft.copied = EngineFolder.isPassing(draft.program) ? true : nil } }
        .onChange(of: kinds) {
            draft.kinds = kinds.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map { $0.lowercased() }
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
                if EngineFolder().keeps(draft) {
                    Label("Ghost State's own copy, in its engines folder", systemImage: "checkmark.circle").font(.caption).foregroundStyle(Spectral.inkSecondary)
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
        if draft.name.isEmpty { draft.name = url.lastPathComponent }
    }

    // MARK: test

    /// The last try, when it was of what the form says now.
    private var result: EngineTest? {
        guard let t = app.engineTest, t.engine.program == draft.program, t.engine.copied == draft.copied, t.engine.arguments == draft.arguments.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return t
    }

    private func test(_ matches: [ModelRecord]) -> some View {
        let r = result, busy = app.engineTest?.finished == false
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Test").font(.headline)
                Text("with").foregroundStyle(Spectral.inkSecondary)
                Dropdown(matches.map { ($0.id, $0.name) }, selection: Binding(get: { tryWith?.id ?? "" }, set: { modelID = $0 }), placeholder: "No model matches", compact: true)
                    .disabled(matches.isEmpty || busy)
                Spacer(minLength: 8)
                if busy {
                    Button("Stop") { app.stopEngineTest() }
                } else {
                    Button(r == nil ? "Test" : "Test Again") { if let m = tryWith { app.testEngine(draft, modelID: m.id) } }
                        .disabled(draft.problem != nil || tryWith == nil)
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
                if r.finished, !r.passed || !r.output.isEmpty { output(r.output) }
            } else {
                Text(draft.problem ?? "Starts it, asks one question, measures its speed and stops it.")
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
