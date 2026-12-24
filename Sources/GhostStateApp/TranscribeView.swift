import AppKit
import GhostCore
import SwiftUI
import UniformTypeIdentifiers

/// Transcribe: drop in a recording or talk, then read it, play it and take the words with you. Everything
/// goes through the router, as it would from any other app, so what works here works there.
struct TranscribeView: View {
    @Environment(AppModel.self) private var app
    @State private var choosing = false
    @State private var dropping = false

    /// Speech models with an engine that is installed.
    private var usable: [ModelRecord] { app.models.filter { m in m.kind == .speech && m.engines.contains { e in app.engines.contains { $0.id == e && $0.installed } } } }

    var body: some View {
        let studio = app.transcribe
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                if studio.recorder.recording { RecordingCard(); Spacer(minLength: 0) }
                else if let t = studio.shown { TranscriptPage(transcript: t).id(t.id) }
                else { NewTranscript(models: usable, choosing: $choosing); Spacer(minLength: 0) }
                if !usable.isEmpty { TranscribeSettings(models: usable) }
            }
            .padding(Spectral.pageInset)
            .frame(maxWidth: Spectral.readableWidth, maxHeight: .infinity, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Transcribe")
        .onAppear { studio.reload(); chooseModel() }
        .onDisappear { studio.player.pause() }
        .onChange(of: usable.map(\.name)) { chooseModel() }
        .onChange(of: studio.model) { chooseModel() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.audiovisualContent], allowsMultipleSelection: true) { result in
            studio.add((try? result.get()) ?? [], port: app.routerPort)
        }
        .onDrop(of: [.fileURL, .audiovisualContent], isTargeted: $dropping) { drop($0) }
        .overlay { if dropping, !usable.isEmpty { RoundedRectangle(cornerRadius: 12).strokeBorder(Spectral.cobalt, style: StrokeStyle(lineWidth: 2, dash: [6])).padding(6).allowsHitTesting(false) } }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard !usable.isEmpty, !app.transcribe.recorder.recording else { return false }
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in app.transcribe.add([url], port: app.routerPort) } } }
            } else if let type = p.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .audiovisualContent) == true }) {
                // From an app that hands over the sound itself (Voice Memos): the file lasts only as long as this call.
                _ = p.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                    guard let url else { return }
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ghoststate-drop-" + UUID().uuidString)
                    let copy = folder.appendingPathComponent(url.lastPathComponent)
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return }
                    Task { @MainActor in app.transcribe.add([copy], port: app.routerPort) }
                }
            }
        }
        return !providers.isEmpty
    }

    private func chooseModel() {
        let studio = app.transcribe
        if !usable.contains(where: { $0.name == studio.model }) { studio.model = (usable.first { app.isRunning($0) } ?? usable.first { $0.engines.contains("whispercpp") } ?? usable.first)?.name ?? "" }
        let chosen = usable.first { $0.name == studio.model }
        studio.cannotTranslate = chosen.flatMap { $0.engines.contains("whispercpp") ? WhisperCppAdapter.cannotTranslate($0.name) : "\(ModelNames.title($0)) runs on MLX Audio, which writes down what is said. Whisper models on whisper.cpp can translate." }
    }

    private var sidebar: some View {
        let studio = app.transcribe
        return VStack(spacing: 0) {
            Button { studio.shownID = nil } label: { Label("New Transcript", systemImage: "waveform").frame(maxWidth: .infinity) }
                .disabled(studio.recorder.recording)
                .padding(.horizontal, Spectral.pageInset).padding(.vertical, 12)
            List(selection: Binding(get: { studio.shownID }, set: { studio.shownID = $0 })) {
                ForEach(studio.transcripts) { t in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).lineLimit(1)
                        Text(caption(t)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .tag(t.id)
                    .contextMenu {
                        Button("Show in Finder") { app.reveal(studio.store.url(t).path) }
                        Button("Move to Trash", role: .destructive) { studio.trash(t) }
                    }
                }
            }
            .listStyle(.sidebar)
            .disabled(studio.recorder.recording)
            .overlay { if studio.transcripts.isEmpty { Text("Transcripts are kept here.").font(.caption).foregroundStyle(.secondary) } }
        }
    }

    private func caption(_ t: Transcript) -> String {
        let studio = app.transcribe
        let state = studio.working == t.id ? "transcribing…" : studio.waiting.contains(t.id) ? "waiting" : studio.problems[t.id] != nil ? "failed" : !t.done ? "not transcribed"
            : t.translated ? "into English" : t.language.isEmpty ? nil : RouterSpeech.languageName(t.language)
        return [Transcript.clock(t.length), state, t.created.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Model, language and translation: for the next recording, or this one again.
private struct TranscribeSettings: View {
    @Environment(AppModel.self) private var app
    let models: [ModelRecord]

    private static let languages: [(String, String)] = [("", "Detect")] + RouterSpeech.languages.map { ($0, RouterSpeech.languageName($0)) }.sorted { $0.1 < $1.1 }

    var body: some View {
        @Bindable var studio = app.transcribe
        let englishOnly = WhisperCppAdapter.englishOnly(studio.model)
        HStack(alignment: .center, spacing: 12) {
            FlowRow(spacing: 14) {
                LabeledDropdown("Model", models.map { ($0.name, ModelNames.title($0) + ($0.quant.isEmpty ? "" : " · \($0.quant)")) }, selection: $studio.model, compact: true)
                Group {
                    if englishOnly { LabeledDropdown("Language", [("", "English")], selection: .constant(""), compact: true) }
                    else { LabeledDropdown("Language", Self.languages, selection: $studio.language, compact: true) }
                }
                .help("Detect listens to the start of the recording. Choose the language if it guesses wrong.")
                HStack(spacing: 8) {
                    Text("Into English").foregroundStyle(Spectral.inkSecondary)
                    Toggle("Into English", isOn: Binding(get: { studio.english && studio.cannotTranslate == nil }, set: { studio.english = $0 }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(studio.cannotTranslate != nil)
                }
                .padding(.vertical, 5).contentShape(Rectangle())
                .help(studio.cannotTranslate ?? "Writes what is said in English, whatever language it is in.")
            }
            Spacer(minLength: 0)
            if let t = studio.shown, !studio.recorder.recording {
                Button(t.done ? "Transcribe Again" : "Transcribe") { studio.transcribe(t, port: app.routerPort) }
                    .disabled(studio.waiting.contains(t.id)).fixedSize()
            }
        }
    }
}

/// Nothing chosen: somewhere to drop a recording, or what is missing before one can be.
private struct NewTranscript: View {
    @Environment(AppModel.self) private var app
    let models: [ModelRecord]
    @Binding var choosing: Bool
    @State private var installing = false

    private var studio: TranscribeStudio { app.transcribe }
    private var engine: EngineState? { app.engines.first { $0.id == "whispercpp" } }
    /// The model offered to start with: accurate, quick, and small enough to run beside others.
    private static let first = (name: "whisper-large-v3-turbo-q5_0", bytes: Int64(574_041_195))

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 6) {
                if studio.reading > 0 {
                    ProgressView().controlSize(.small)
                    Text(studio.reading == 1 ? "Reading the recording" : "Reading \(studio.reading) recordings").font(.headline)
                } else {
                    Text("Drop a recording here").font(.title3.weight(.semibold))
                    Text("MP3, M4A, WAV or a video").foregroundStyle(Spectral.inkSecondary)
                    HStack(spacing: 10) {
                        Button("Choose File…") { choosing = true }
                        Button { studio.record() } label: { Label("Record", systemImage: "record.circle") }
                            .buttonStyle(.borderedProminent).tint(Spectral.danger)
                            .help("Records from this Mac's microphone. It stays on this Mac.")
                    }
                    .controlSize(.large).padding(.top, 12)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 150).padding(.vertical, 26)
            .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous).strokeBorder(Spectral.inkTertiary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [6])))
            .disabled(models.isEmpty).opacity(models.isEmpty ? 0.5 : 1)
            if let p = studio.problems[""] { ProblemLine(text: p) }
            if studio.recorder.refused {
                HStack {
                    ProblemLine(text: "macOS isn't letting Ghost State use the microphone.")
                    Spacer()
                    Button("Open System Settings") { if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(u) } }
                }
            }
            if models.isEmpty { setup }
        }
        .spectralCard()
        .alert("Install whisper.cpp?", isPresented: $installing) {
            Button("Install") { app.install("whispercpp") }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Ghost State will run:\n\(engine?.install?.command?.joined(separator: " ") ?? "brew install whisper.cpp")\n\nIt runs only when something is transcribed.") }
    }

    /// What it takes to start, when there is nothing here to transcribe with.
    @ViewBuilder private var setup: some View {
        if let engine, !engine.installed {
            step("whisper.cpp (engine)", "Turns speech into text on this Mac. Installed with Homebrew.") {
                if app.runningJobs.contains(where: { $0.kind == "install" && $0.label.hasSuffix(engine.name) }) { ProgressView().controlSize(.small); Text("Installing…").foregroundStyle(Spectral.inkSecondary) }
                else { Button("Install…") { installing = true } }
            }
        }
        if !app.models.contains(where: { $0.kind == .speech && $0.engines.contains("whispercpp") }) {
            step("Whisper large v3 turbo (model)", "Knows 99 languages. From ggerganov/whisper.cpp on Hugging Face.") {
                if let job = app.downloadQueue.first(where: { $0.label.hasSuffix(" " + Self.first.name) }) {
                    HalftoneBar(segments: [.init(fraction: job.progress ?? 0, color: Spectral.cobalt)], height: 10).frame(width: 110)
                    Text("\(Int((job.progress ?? 0) * 100))%").monospacedDigit().foregroundStyle(Spectral.inkSecondary)
                    Button("Cancel") { app.cancel(job) }
                } else { Button("Download \(Fmt.disk(Self.first.bytes))") { app.download(repo: WhisperCppAdapter.repo, variant: Self.first.name) } }
            }
        }
    }
    private func step<V: View>(_ name: String, _ about: String, @ViewBuilder _ trailing: () -> V) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.callout.weight(.semibold))
                Text(about).font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(minWidth: 180, alignment: .leading)   // any narrower and the line under the name wraps taller than the window
            Spacer(minLength: 12)
            trailing()
        }
        .font(.callout)
    }
}

private struct ProblemLine: View {
    let text: String
    var body: some View { Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(Spectral.danger).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
}

private struct RecordingCard: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        let recorder = app.transcribe.recorder
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Circle().fill(Spectral.danger).frame(width: 10, height: 10).accessibilityHidden(true)
                Text("Recording").font(.headline)
                Spacer()
                Text(Transcript.clock(recorder.seconds)).font(Spectral.number(24)).monospacedDigit()
            }
            DotWave(levels: recorder.levels, live: true, color: Spectral.danger).frame(height: 76).accessibilityHidden(true)
            HStack(spacing: 10) {
                Button("Stop and Transcribe") { app.transcribe.finishRecording(port: app.routerPort) }
                    .buttonStyle(.borderedProminent).tint(Spectral.cobalt).keyboardShortcut(.return, modifiers: .command)
                Button("Cancel") { recorder.cancel() }.help("Throws this recording away.")
                Spacer()
                if recorder.silent { Text("Only silence from \(recorder.microphone)").font(.callout).foregroundStyle(Spectral.amber).help("Choose another microphone in System Settings, Sound, Input.") }
                else { Text(recorder.microphone).font(.callout).foregroundStyle(Spectral.inkTertiary).lineLimit(1) }
            }
        }
        .spectralCard()
    }
}

/// One recording: its wave to play from, its lines, and ways to take them elsewhere.
private struct TranscriptPage: View {
    @Environment(AppModel.self) private var app
    let transcript: Transcript
    @State private var title = ""
    @State private var copied = ""
    @FocusState private var naming: Bool

    private var studio: TranscribeStudio { app.transcribe }
    private var hearing: Bool { studio.waiting.contains(transcript.id) }

    var body: some View {
        heading
        VStack(alignment: .leading, spacing: 12) {
            if let p = studio.problems[transcript.id] { ProblemLine(text: p) }
            if hearing { progress }
            else if transcript.lines.isEmpty {
                EmptyState(title: transcript.done ? "No speech heard" : "Not transcribed yet", systemImage: "waveform", message: transcript.done ? "Try another language or model below." : "The recording is kept. Press Transcribe below when you're ready.")
                    .frame(maxHeight: .infinity)
            } else { lines }
            Rectangle().fill(Spectral.hairline).frame(height: 1)
            actions
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .spectralCard()
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                TextField("Title", text: $title).textFieldStyle(.plain).font(.title3.weight(.semibold)).focused($naming)
                    .onAppear { title = transcript.title }
                    .onSubmit { naming = false }
                    .onChange(of: naming) { if !naming { rename() } }
                    .onDisappear(perform: rename)
                    .help("Click to rename.")
                Text(Transcript.clock(transcript.length)).font(Spectral.number(26)).fixedSize()
                if transcript.done, !hearing { Text(outcome).font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize().help("Transcribed by \(ModelNames.title(name: transcript.model)), loading it included.") }
            }
            HStack(spacing: 12) {
                Button { studio.player.toggle() } label: {
                    Image(systemName: studio.player.playing ? "pause.fill" : "play.fill").font(.system(size: 14)).foregroundStyle(.white)
                        .frame(width: 34, height: 34).background(Spectral.cobalt, in: Circle())
                }
                .buttonStyle(.plain).accessibilityLabel(studio.player.playing ? "Pause" : "Play")
                PlayedWave(transcript: transcript)
            }
        }
        .spectralCard()
    }
    private func rename() {
        studio.rename(transcript.id, to: title)
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { title = transcript.title }
    }
    private var outcome: String {
        let language = transcript.language.isEmpty ? nil : RouterSpeech.languageName(transcript.language)
        let what = transcript.translated ? (language == nil || language == "English" ? "Into English" : "\(language!) into English") : language
        return [what, "done in \(Fmt.duration(transcript.took))"].compactMap { $0 }.joined(separator: ", ")
    }

    private var progress: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { t in
            let first = studio.working == transcript.id, ran = max(0, t.date.timeIntervalSince(studio.began))
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(first ? "Transcribing" : "Waiting for another recording to finish").font(.headline)
                    Spacer()
                    if first { Text("\(Int(ran)) s of about \(max(Int(ran) + 1, Int(studio.expected.rounded(.up)))) s").monospacedDigit().foregroundStyle(Spectral.inkSecondary).help("An estimate from the recording's length: the engine doesn't say how far along it is.") }
                    Button("Stop", systemImage: "stop.fill") { studio.stop(transcript.id) }
                }
                HalftoneBar(segments: [.init(fraction: first ? min(0.95, ran / studio.expected) : 0, color: Spectral.cobalt)], height: 12)
                    .accessibilityLabel("Progress, estimated")
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var lines: some View {
        TranscriptLines(lines: transcript.sentences, long: transcript.length >= 3600, player: studio.player)
    }

    private var actions: some View {
        HStack(alignment: .top) {
            FlowRow(spacing: 8) {
                Button(copied == "text" ? "Copied" : "Copy Text", systemImage: copied == "text" ? "checkmark" : "doc.on.doc") { copy(transcript.text, "text") }
                    .buttonStyle(.borderedProminent).tint(Spectral.cobalt)
                Button("Save Text…", systemImage: "square.and.arrow.down") { TranscriptFiles.saveText(transcript, studio) }
                Button("Save Subtitles…", systemImage: "captions.bubble") { TranscriptFiles.saveSubtitles(transcript, studio) }
                Button(copied == "curl" ? "Copied" : "Copy as curl", systemImage: copied == "curl" ? "checkmark" : "terminal") {
                    copy(RouterSpeech.curl(file: studio.store.url(transcript).path, model: transcript.model, language: studio.language, english: transcript.translated, port: app.routerPort), "curl")
                }
                .help("A line for Terminal that transcribes this recording through your address, the way another app would.")
            }
            .disabled(transcript.lines.isEmpty || hearing)
            Spacer(minLength: 8)
            Button("Move to Trash", systemImage: "trash") { studio.trash(transcript) }.help("Moves the recording and its words to the Trash.").fixedSize()
        }
    }
    private func copy(_ s: String, _ what: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string); copied = what }
}

/// The wave, filled as far as it has played. In a view of its own: only this redraws while it plays.
private struct PlayedWave: View {
    @Environment(AppModel.self) private var app
    let transcript: Transcript
    var body: some View {
        let player = app.transcribe.player, length = max(0.1, transcript.length)
        HStack(spacing: 12) {
            GeometryReader { g in
                DotWave(levels: transcript.levels.map { Double($0) / 255 }, played: player.time / length, color: Spectral.cobalt)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { player.seek(Double($0.location.x / max(1, g.size.width)) * length) })
            }
            .frame(height: 52)
            .accessibilityElement().accessibilityLabel("Position").accessibilityValue(Transcript.clock(player.time))
            .accessibilityAdjustableAction { player.seek(player.time + ($0 == .increment ? 5 : -5)) }
            Text(Transcript.clock(player.time)).font(.callout.monospacedDigit()).foregroundStyle(Spectral.inkTertiary).frame(minWidth: 34, alignment: .trailing)
        }
    }
}

private struct TranscriptLines: View {
    let lines: [Transcript.Line]
    /// An hour or more, so times need more room.
    let long: Bool
    let player: Player
    @State private var hovered: Int?

    var body: some View {
        // No line stands out until something has been played.
        let now = player.playing || player.time > 0 ? Transcript.line(at: player.time, in: lines) : nil
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { i in
                        let line = lines[i]
                        Button { player.play(from: line.start) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                Text(Transcript.clock(line.start)).font(.callout.monospaced()).foregroundStyle(i == now ? Spectral.cobalt : Spectral.inkTertiary)
                                    .frame(minWidth: long ? 62 : 44, alignment: .leading)
                                Text(line.text).foregroundStyle(Spectral.ink).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(i == now ? Spectral.cobalt.opacity(0.12) : i == hovered ? Spectral.inset : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).id(i)
                        .onHover { hovered = $0 ? i : hovered == i ? nil : hovered }
                        .accessibilityHint("Plays from here")
                        .contextMenu { Button("Copy Line") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(line.text, forType: .string) } }
                    }
                }
            }
            .padding(.horizontal, -10)
            .onChange(of: now) { if let now, player.playing { withAnimation(Spectral.quick) { proxy.scrollTo(now, anchor: .center) } } }
        }
    }
}

/// Loudness as columns of dots around a middle line.
struct DotWave: View {
    let levels: [Double]
    /// How much of it has been played, 0 to 1.
    var played: Double = 1
    /// A recording under way: one column a moment, the newest at the right.
    var live = false
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 4, dot: CGFloat = 2.7, columns = Int(size.width / step), half = max(1, Int(size.height / step / 2)), mid = size.height / 2 - dot / 2
            guard columns > 0 else { return }
            var on = Path(), off = Path()
            for c in 0..<columns {
                let level: Double
                if live { let i = levels.count - columns + c; level = i >= 0 ? levels[i] : -1 }
                else if levels.isEmpty { level = 0 }
                else {
                    let a = c * levels.count / columns, b = max(a + 1, (c + 1) * levels.count / columns)
                    let part = levels[a..<min(b, levels.count)]
                    level = part.reduce(0, +) / Double(max(1, part.count))
                }
                let n = Int((max(0, level) * Double(half - 1)).rounded())
                var column = Path()
                for r in -n...n { column.addRect(CGRect(x: CGFloat(c) * step, y: mid + CGFloat(r) * step, width: dot, height: dot)) }
                if live ? level >= 0 : Double(c) < played * Double(columns) { on.addPath(column) } else { off.addPath(column) }
            }
            ctx.fill(off, with: .color(Spectral.inkTertiary.opacity(live ? 0.25 : 0.45)))
            ctx.fill(on, with: .color(color))
        }
    }
}

@MainActor private enum TranscriptFiles {
    static func saveText(_ t: Transcript, _ studio: TranscribeStudio) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]; panel.nameFieldStringValue = name(t) + ".txt"
        guard panel.runModal() == .OK, let to = panel.url else { return }
        write(t.text + "\n", to, t, studio)
    }

    static func saveSubtitles(_ t: Transcript, _ studio: TranscribeStudio) {
        let panel = NSSavePanel(), kind = SubtitleKind(panel)
        panel.nameFieldStringValue = name(t)
        panel.accessoryView = kind.view
        kind.change()
        guard panel.runModal() == .OK, let to = panel.url else { return }
        write(kind.isWeb ? t.vtt : t.srt, to, t, studio)
    }

    private static func name(_ t: Transcript) -> String { t.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".") }
    private static func write(_ s: String, _ to: URL, _ t: Transcript, _ studio: TranscribeStudio) {
        do { try Data(s.utf8).write(to: to, options: .atomic) } catch { studio.problems[t.id] = error.localizedDescription }
    }

    /// The save panel's choice between the two kinds of subtitle file.
    @MainActor private final class SubtitleKind: NSObject {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        let view = NSStackView()
        weak var panel: NSSavePanel?
        var isWeb: Bool { popup.indexOfSelectedItem == 1 }
        init(_ panel: NSSavePanel) {
            self.panel = panel
            super.init()
            popup.addItems(withTitles: ["SRT, for video players and editors", "VTT, for web pages"])
            popup.target = self; popup.action = #selector(change)
            view.addArrangedSubview(NSTextField(labelWithString: "Format:")); view.addArrangedSubview(popup)
            view.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        }
        @objc func change() { if let type = UTType(filenameExtension: isWeb ? "vtt" : "srt") { panel?.allowedContentTypes = [type] } }
    }
}
