import AVFoundation
import Foundation

/// A recording kept by the Transcribe screen, and what was heard in it.
public struct Transcript: Codable, Sendable, Hashable, Identifiable {
    public struct Line: Codable, Sendable, Hashable {
        /// Seconds from the start of the recording.
        public var start: Double
        public var end: Double
        public var text: String
        /// Whether it carries straight on from the line before, with no space (mid-word, or a language without spaces).
        public var glued: Bool?
        public init(start: Double, end: Double, text: String, glued: Bool? = nil) { self.start = start; self.end = end; self.text = text; self.glued = glued }
    }
    public var id: String
    public var title: String
    public var created: Date
    /// How long the recording is, in seconds.
    public var length: Double
    /// How loud it is from start to end, 0 to 255 against its loudest moment: the wave.
    public var levels: [UInt8]
    /// What was heard, in the short pieces the engine gives, which suit subtitles; empty until it has been transcribed.
    public var lines: [Line] = []
    /// The model that wrote it down, as the router knows it.
    public var model = ""
    /// The language heard, as a code ("en"), when the engine says.
    public var language = ""
    /// Whether the lines are an English translation.
    public var translated = false
    /// How long transcribing took, loading the model included; 0 until it has been done.
    public var took: Double = 0
    /// The recording's file name in the transcripts folder.
    public var file = ""

    public init(id: String = UUID().uuidString, title: String, created: Date = Date(), length: Double, levels: [UInt8]) {
        self.id = id; self.title = title; self.created = created; self.length = length; self.levels = levels
    }

    public var done: Bool { took > 0 }
    public var text: String { sentences.map(\.text).joined(separator: "\n") }

    /// The lines as they read best: pieces put together until a sentence ends, or it gets long.
    public var sentences: [Line] {
        var out: [Line] = []
        for l in lines {
            if var last = out.last, let end = last.text.last(where: { !"\"'”’»)]".contains($0) }), !".?!…。？！".contains(end), last.text.count + l.text.count < 240, l.start - last.end < 2 {
                last.text += (l.glued == true ? "" : " ") + l.text; last.end = l.end
                out[out.count - 1] = last
            } else { out.append(l) }
        }
        return out
    }

    /// The line being said at `time`: the last that has begun, so pauses keep the line before them.
    public static func line(at time: Double, in lines: [Line]) -> Int? { lines.lastIndex { $0.start <= time + 0.05 } }

    /// Subtitles, as video players (SRT) and web pages (VTT) read them.
    public var srt: String { lines.enumerated().map { "\($0 + 1)\n\(Self.stamp($1.start, ",")) --> \(Self.stamp($1.end, ","))\n\($1.text)\n" }.joined(separator: "\n") }
    public var vtt: String { "WEBVTT\n\n" + lines.map { "\(Self.stamp($0.start, ".")) --> \(Self.stamp($0.end, "."))\n\($0.text)\n" }.joined(separator: "\n") }
    static func stamp(_ s: Double, _ point: String) -> String {
        let ms = Int((max(0, s) * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, point, ms % 1000)
    }
    /// "5:09", or "1:02:03" from an hour up.
    public static func clock(_ s: Double) -> String {
        let t = max(0, Int(s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Where transcripts are kept: each recording as an ordinary M4A file with a readable name, and a small JSON
/// file beside it with the words. Taking either away in Finder is fine.
public struct TranscriptStore: Sendable {
    public let folder: URL
    public init(folder: URL = GhostPaths.defaultStateDirectory.appendingPathComponent("transcripts", isDirectory: true)) { self.folder = folder }

    public func url(_ t: Transcript) -> URL { folder.appendingPathComponent(t.file) }
    private func details(_ t: Transcript) -> URL { folder.appendingPathComponent((t.file as NSString).deletingPathExtension + ".json") }

    /// Newest first; one whose recording is gone is left out.
    public func all() -> [Transcript] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { u in
                guard var t = (try? Data(contentsOf: u)).flatMap({ try? GhostJSON.decoder().decode(Transcript.self, from: $0) }) else { return nil }
                t.file = u.deletingPathExtension().lastPathComponent + ".m4a"   // never a path from inside the file
                return Files.isFile(atPath: url(t).path) ? t : nil
            }
            .sorted { $0.created > $1.created }
    }

    /// Keeps the sound of a recording or a video, before anything is done with it.
    public func add(_ source: URL, title: String, created: Date = Date()) async throws -> Transcript {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let part = folder.appendingPathComponent(".\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: part) }
        let (length, levels) = try await SoundFile.keep(source, as: part)
        var t = Transcript(title: title, created: created, length: length, levels: levels)
        let stem = FileNames.stem(created, title)
        var name = stem, n = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + ".m4a").path) { name = "\(stem) \(n)"; n += 1 }
        t.file = name + ".m4a"
        try FileManager.default.moveItem(at: part, to: url(t))
        try save(t)
        return t
    }

    /// Writes the words and title; nothing when the recording has gone, so a late answer never brings one back.
    public func save(_ t: Transcript) throws {
        guard Files.isFile(atPath: url(t).path) else { return }
        try GhostJSON.encoder().encode(t).write(to: details(t), options: .atomic)
    }

    /// Moves the recording to the Trash, and its words with it.
    public func trash(_ t: Transcript) throws {
        try FileManager.default.trashItem(at: url(t), resultingItemURL: nil)
        try? FileManager.default.trashItem(at: details(t), resultingItemURL: nil)
    }
}

/// "2026-12-21 14.05 A fox reading a newspaper": sorts by time in Finder and says what it is.
enum FileNames {
    static func stem(_ date: Date, _ words: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm"
        var title = ""
        for w in words.map({ $0.isLetter || $0.isNumber || $0 == "-" ? String($0) : " " }).joined().split(separator: " ") {
            if title.count + w.count > 40 { break }
            title += (title.isEmpty ? "" : " ") + w
        }
        return f.string(from: date) + (title.isEmpty ? "" : " " + title)
    }
}

/// Reads any recording or video macOS can, and keeps its sound as a small mono M4A.
public enum SoundFile {
    static let rate = 24_000.0
    /// How many levels a wave has: more than the widest card has room for.
    static let waveSteps = 400

    public static func keep(_ source: URL, as out: URL) async throws -> (length: Double, levels: [UInt8]) {
        let asset = AVURLAsset(url: source)
        let tracks: [AVAssetTrack], expected: Double
        do { tracks = try await asset.loadTracks(withMediaType: .audio); expected = try await asset.load(.duration).seconds }
        catch { throw EngineError.requestFailed("macOS can't read \(source.lastPathComponent). MP3, M4A, WAV, FLAC and most videos work.") }
        guard !tracks.isEmpty else { throw EngineError.requestFailed("\(source.lastPathComponent) has no sound in it.") }
        return try await Task.detached(priority: .userInitiated) { try write(asset, tracks, expected: expected, to: out) }.value
    }

    private static func write(_ asset: AVAsset, _ tracks: [AVAssetTrack], expected: Double, to out: URL) throws -> (Double, [UInt8]) {
        let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                  AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcm)
        reader.add(output)
        // Half the size for very long recordings: the router takes 64 MB at once, about four hours this way.
        let file = try AVAudioFile(forWriting: out, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                                               AVEncoderBitRateKey: expected > 5400 ? 32_000 : 64_000], commonFormat: .pcmFormatFloat32, interleaved: false)
        guard reader.startReading() else { throw EngineError.requestFailed("The recording could not be read: \(reader.error?.localizedDescription ?? "unknown reason").") }
        var frames = 0, loud: [Float] = [], energy: Float = 0, filled = 0
        let block = 2400   // a tenth of a second
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let n = CMSampleBufferGetNumSamples(sample)
            guard n > 0, let data = CMSampleBufferGetDataBuffer(sample), let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n)), let to = buffer.floatChannelData?[0] else { continue }
            guard CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: n * 4, destination: to) == kCMBlockBufferNoErr else { continue }
            buffer.frameLength = AVAudioFrameCount(n)
            try file.write(from: buffer)
            for i in 0..<n {
                energy += to[i] * to[i]; filled += 1
                if filled == block { loud.append(sqrt(energy / Float(block))); energy = 0; filled = 0 }
            }
            frames += n
        }
        if filled > 0 { loud.append(sqrt(energy / Float(filled))) }
        if reader.status == .failed { throw EngineError.requestFailed("The recording could not be read to its end: \(reader.error?.localizedDescription ?? "unknown reason").") }
        guard frames > 0 else { throw EngineError.requestFailed("The recording is empty.") }
        return (Double(frames) / rate, wave(loud))
    }

    /// How loud each step is, against the loudest of all, with quiet speech lifted a little.
    static func wave(_ loud: [Float]) -> [UInt8] {
        guard let top = loud.max(), top > 0 else { return loud.isEmpty ? [] : Array(repeating: 0, count: min(waveSteps, loud.count)) }
        let n = min(waveSteps, loud.count)
        return (0..<n).map { i in
            let a = i * loud.count / n, b = max(a + 1, (i + 1) * loud.count / n)
            return UInt8((min(1, pow(loud[a..<b].reduce(0, +) / Float(b - a) / top, 0.8)) * 255).rounded())
        }
    }
}

/// The Transcribe screen's way to the router: the same address and API any other app uses.
public enum RouterSpeech {
    public static let clientName = "Ghost State Transcribe"

    /// The languages Whisper knows, as codes.
    public static let languages = ["af", "am", "ar", "as", "az", "ba", "be", "bg", "bn", "bo", "br", "bs", "ca", "cs", "cy", "da", "de", "el", "en", "es", "et", "eu", "fa", "fi", "fo", "fr", "gl", "gu", "ha", "haw", "he", "hi", "hr", "ht", "hu", "hy", "id", "is", "it", "ja", "jw", "ka", "kk", "km", "kn", "ko", "la", "lb", "ln", "lo", "lt", "lv", "mg", "mi", "mk", "ml", "mn", "mr", "ms", "mt", "my", "ne", "nl", "nn", "no", "oc", "pa", "pl", "ps", "pt", "ro", "ru", "sa", "sd", "si", "sk", "sl", "sn", "so", "sq", "sr", "su", "sv", "sw", "ta", "te", "tg", "th", "tk", "tl", "tr", "tt", "uk", "ur", "uz", "vi", "yi", "yo", "yue", "zh"]
    /// "French" for "fr". (Whisper writes Javanese its own way.)
    public static func languageName(_ code: String) -> String { Locale(identifier: "en").localizedString(forLanguageCode: code == "jw" ? "jv" : code) ?? code }
    /// The code for a language given as a code or, as Whisper's servers do, by its English name.
    static func languageCode(_ said: String) -> String {
        let s = said.lowercased()
        return languages.contains(s) ? s : languages.first { languageName($0).lowercased() == s } ?? ["castilian": "es", "mandarin": "zh", "burmese": "my", "myanmar": "my", "nynorsk": "nn"][s] ?? ""
    }

    /// Writes down `t`'s recording. Cancelling hangs up, which stops the engine.
    public static func transcribe(_ t: Transcript, in store: TranscriptStore, model: String, language: String = "", english: Bool = false, port: Int) async throws -> Transcript {
        let began = Date(), boundary = "ghoststate-\(UUID().uuidString)"
        let sound = try Data(contentsOf: store.url(t))
        var form: [Multipart.Part] = [.init(name: "file", headers: "Content-Disposition: form-data; name=\"file\"; filename=\"recording.m4a\"\r\nContent-Type: audio/mp4", data: sound)]
        Multipart.set(&form, "model", model)
        Multipart.set(&form, "response_format", "verbose_json")
        if !language.isEmpty { Multipart.set(&form, "language", language) }
        let r = try await HTTPClient.post(URL(string: address(english: english, port: port))!, body: Multipart.encode(form, boundary: boundary),
                                          contentType: "multipart/form-data; boundary=\(boundary)", timeout: 7200, headers: ["X-GhostState-Client": clientName])
        try Task.checkCancellation()
        let j = try? JSONDecoder().decode(JSONValue.self, from: r.body)
        guard r.status == 200 else {
            throw EngineError.requestFailed(r.status == 413 ? "This recording is too long to send at once. Split it into parts of up to four hours." : j?["error"]?["message"]?.stringValue ?? "The router answered with HTTP \(r.status).")
        }
        var out = t
        out.lines = lines(j, length: t.length)
        out.model = model; out.translated = english
        out.language = languageCode(j?["detected_language"]?.stringValue ?? j?["language"]?.stringValue ?? "")
        if out.language.isEmpty { out.language = language }
        out.took = max(0.01, Date().timeIntervalSince(began))
        return out
    }

    /// The engine's timed pieces, or everything as one line when it gives no times.
    static func lines(_ j: JSONValue?, length: Double) -> [Transcript.Line] {
        func trim(_ s: String?) -> String { (s ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        if case .array(let parts)? = j?["segments"] {
            // Whisper starts each new word with a space, so a piece without one belongs to the word before it.
            // An engine that trims its pieces says nothing either way.
            let spaced = parts.contains { $0["text"]?.stringValue?.hasPrefix(" ") == true }
            var lines: [Transcript.Line] = []
            for p in parts {
                let raw = p["text"]?.stringValue ?? ""
                var text = trim(raw)
                guard !text.isEmpty, let start = p["start"]?.numberValue else { continue }
                let glued = !lines.isEmpty && (spaced ? !raw.hasPrefix(" ") : unspaced(text.first) )
                // A comma never starts a line.
                if glued, let i = text.firstIndex(where: { !$0.isPunctuation }), i > text.startIndex, ",.;:!?、。，".contains(text[text.startIndex]) {
                    lines[lines.count - 1].text += text[..<i]
                    let spaceAfter = text[i] == " "
                    text = trim(String(text[i...]))
                    if text.isEmpty { continue }
                    lines.append(.init(start: start, end: max(start, p["end"]?.numberValue ?? start), text: text, glued: spaceAfter ? nil : true))
                } else { lines.append(.init(start: start, end: max(start, p["end"]?.numberValue ?? start), text: text, glued: glued ? true : nil)) }
            }
            if !lines.isEmpty { return lines }
        }
        let all = trim(j?["text"]?.stringValue)
        return all.isEmpty ? [] : [.init(start: 0, end: length, text: all)]
    }

    /// Chinese, Japanese and Thai are written without spaces between words.
    private static func unspaced(_ c: Character?) -> Bool {
        guard let v = c?.unicodeScalars.first?.value else { return false }
        return (0x0E00...0x0E7F).contains(v) || (0x3000...0x30FF).contains(v) || (0x3400...0x9FFF).contains(v) || (0xFF00...0xFFEF).contains(v)
    }

    static func address(english: Bool, port: Int) -> String { ConnectGuide.baseURL(port: port) + "/v1/audio/" + (english ? "translations" : "transcriptions") }

    /// The same request as a line for Terminal.
    public static func curl(file: String, model: String, language: String, english: Bool, port: Int) -> String {
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return "curl -s \(address(english: english, port: port)) -F " + quoted("file=@\"\(file)\"") + " --form-string " + quoted("model=\(model)")
            + (language.isEmpty ? "" : " --form-string language=\(language)") + " --form-string response_format=text"
    }
}
