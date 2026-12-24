import AVFoundation
import AppKit
import GhostCore
import Observation

/// What the Transcribe screen keeps, hears, plays and writes down.
@MainActor @Observable
final class TranscribeStudio {
    /// Everything kept, newest first, and the one on show (nil: ready for a new one).
    private(set) var transcripts: [Transcript] = []
    var shownID: String? { didSet { if shownID != oldValue { player.load(shown.map(store.url)) } } }
    var shown: Transcript? { transcripts.first { $0.id == shownID } }

    var model = ""
    /// A language's code; empty to let the model listen for it.
    var language = ""
    var english = false

    /// The recordings waiting for their words, the first one being heard now.
    private(set) var waiting: [String] = []
    var working: String? { waiting.first }
    private(set) var began = Date()
    /// Roughly how long the one being heard will take: whisper.cpp doesn't say how far along it is.
    private(set) var expected: Double = 1
    /// How many files are being read in.
    private(set) var reading = 0
    /// What went wrong with a recording, by its id; "" for one that could not be kept at all.
    var problems: [String: String] = [:]

    let recorder = Recorder()
    let player = Player()
    @ObservationIgnored let store = TranscriptStore()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var recovered = false

    /// Only reads what is kept, for the sidebar's count.
    func loadList() {
        transcripts = store.all()
        if shownID != nil, shown == nil { shownID = nil }
    }

    func reload() {
        loadList()
        // A recording cut short by quitting: kept as it was, to be transcribed when asked.
        if !recovered {
            recovered = true
            for url in Recorder.leftovers(in: store.folder) where url != recorder.file { take(url, title: "Recovered recording", port: nil, remove: true) }
        }
    }

    // MARK: recordings in

    func add(_ urls: [URL], port: Int) {
        for u in urls { take(u, title: u.deletingPathExtension().lastPathComponent, port: port, remove: false) }
    }

    /// Keeps the sound first, so nothing that goes wrong later loses it; then has it transcribed (given a port).
    private func take(_ url: URL, title: String, port: Int?, remove: Bool) {
        problems[""] = nil; reading += 1
        Task {
            defer { reading -= 1 }
            let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let t = try await store.add(url, title: title)
                if remove { try? FileManager.default.removeItem(at: url) }
                transcripts.insert(t, at: 0)
                if let port { shownID = t.id; transcribe(t, port: port) }
            } catch { problems[""] = error.localizedDescription }
        }
    }

    func record() {
        problems[""] = nil; player.pause()
        Task { do { try await recorder.start(in: store.folder) } catch { problems[""] = error.localizedDescription } }
    }
    func finishRecording(port: Int) {
        guard let url = recorder.stop() else { return }
        take(url, title: "Recording, \(Date().formatted(date: .abbreviated, time: .shortened))", port: port, remove: true)
    }

    // MARK: words out

    func transcribe(_ t: Transcript, port: Int) {
        guard !waiting.contains(t.id), !model.isEmpty else { return }
        problems[t.id] = nil; waiting.append(t.id)
        if task == nil { task = Task { await work(port: port) } }
    }

    private func work(port: Int) async {
        while let id = waiting.first {
            if let t = transcripts.first(where: { $0.id == id }) {
                let model = self.model
                // By this model's last one, else by how fast Whisper usually is; loading takes a moment.
                let pace = transcripts.first { $0.done && $0.model == model && $0.length > 20 }.map { $0.took / $0.length } ?? 0.05
                began = Date(); expected = 1.5 + t.length * pace
                let ask = Task { try await RouterSpeech.transcribe(t, in: store, model: model, language: WhisperCppAdapter.englishOnly(model) ? "" : language, english: english && cannotTranslate == nil, port: port) }
                asking = ask
                do {
                    var done = try await ask.value
                    if let i = transcripts.firstIndex(where: { $0.id == id }) {
                        done.title = transcripts[i].title   // it may have been renamed meanwhile
                        transcripts[i] = done
                        try store.save(done)
                    }
                } catch { if !ask.isCancelled { problems[id] = error.localizedDescription } }
                asking = nil
            }
            waiting.removeAll { $0 == id }
        }
        task = nil
    }
    @ObservationIgnored private var asking: Task<Transcript, Error>?

    /// Stops the one being heard, or takes one out of the queue. Its recording stays.
    func stop(_ id: String) { if id == working { asking?.cancel() } else { waiting.removeAll { $0 == id } } }

    /// Why the chosen model can't put speech into English; nil when it can. Set by the screen, which knows the engines.
    var cannotTranslate: String?

    func rename(_ id: String, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let i = transcripts.firstIndex(where: { $0.id == id }), transcripts[i].title != title else { return }
        transcripts[i].title = title
        do { try store.save(transcripts[i]) } catch { problems[id] = error.localizedDescription }
    }

    func trash(_ t: Transcript) {
        stop(t.id)
        if shownID == t.id { shownID = nil }
        do { try store.trash(t); transcripts.removeAll { $0.id == t.id } } catch { problems[t.id] = error.localizedDescription }
    }
}

/// Records from the Mac's chosen microphone, straight to a file, so a crash or quitting loses nothing.
@MainActor @Observable
final class Recorder {
    private(set) var recording = false
    private(set) var seconds: Double = 0
    /// How loud the last moments were, 0 to 1, oldest first.
    private(set) var levels: [Double] = []
    /// Nothing but silence so far: most likely the wrong microphone, or a muted one.
    private(set) var silent = false
    private(set) var microphone = ""
    /// macOS was told not to let Ghost State listen.
    private(set) var refused = false

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var loudest: Double = 0
    @ObservationIgnored private(set) var file: URL?

    private static let prefix = ".recording-"
    static func leftovers(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix(prefix) }
    }

    func start(in folder: URL) async throws {
        guard !recording else { return }
        // Without this line in its Info.plist macOS ends an app that asks (a build run outside its bundle).
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else { throw EngineError.requestFailed("Recording works in the Ghost State app, not in this development build.") }
        refused = await !AVCaptureDevice.requestAccess(for: .audio)
        if refused { return }
        guard let mic = AVCaptureDevice.default(for: .audio) else { throw EngineError.requestFailed("This Mac has no microphone connected.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(Self.prefix + UUID().uuidString + ".caf")
        let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false])
        r.isMeteringEnabled = true
        guard r.record() else { try? FileManager.default.removeItem(at: url); throw EngineError.requestFailed("The microphone could not be started.") }
        recorder = r; file = url; microphone = mic.localizedName
        seconds = 0; levels = []; silent = false; loudest = 0; recording = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }

    private func tick() {
        guard let r = recorder else { return }
        r.updateMeters()
        // Speech sits between about -50 and -10 dB.
        heard(min(1, max(0, (Double(r.averagePower(forChannel: 0)) + 50) / 42)), at: r.currentTime)
    }
    /// Takes in one moment's loudness. (Also how the renderer shows a recording without a microphone.)
    func heard(_ level: Double, at time: Double) {
        recording = true; seconds = time
        levels.append(level)
        if levels.count > 400 { levels.removeFirst(levels.count - 400) }
        loudest = max(loudest, level)
        silent = time > 4 && loudest < 0.02
    }

    /// Ends the recording and hands over its file.
    func stop() -> URL? {
        recorder?.stop(); end()
        defer { file = nil }
        return file
    }
    func cancel() { if let url = stop() { try? FileManager.default.removeItem(at: url) } }
    private func end() { timer?.invalidate(); timer = nil; recorder = nil; recording = false }
}

/// Plays a kept recording.
@MainActor @Observable
final class Player: NSObject, AVAudioPlayerDelegate {
    private(set) var playing = false
    private(set) var time: Double = 0
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var timer: Timer?

    func load(_ url: URL?) { pause(); self.url = url; player = nil; time = 0 }

    func toggle() { playing ? pause() : play() }
    func play(from start: Double? = nil) {
        if let start { seek(start) }
        guard let p = ready(), p.play() else { return }
        playing = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { if let s = self, let p = s.player { s.time = p.currentTime } } }
    }
    func pause() { player?.pause(); playing = false; timer?.invalidate(); timer = nil }
    func seek(_ to: Double) {
        guard let p = ready() else { return }
        p.currentTime = min(max(0, to), max(0, p.duration - 0.05)); time = p.currentTime
    }
    /// Opened on first use: looking through a list opens no files.
    private func ready() -> AVAudioPlayer? {
        if player == nil, let url { player = try? AVAudioPlayer(contentsOf: url); player?.delegate = self }
        return player
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.pause(); self.time = 0 }
    }
}
