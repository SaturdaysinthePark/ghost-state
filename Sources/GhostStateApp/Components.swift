import GhostCore
import SwiftUI

// MARK: formatting

enum Fmt {
    /// A path with the home folder shown as ~, so screens (and screenshots of them) never show the user's name.
    static func path(_ p: String) -> String {
        let home = NSHomeDirectory()
        return p == home ? "~" : p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }
    /// Memory, as Activity Monitor counts it (see ByteFormat).
    static func memory(_ b: Int64) -> String { ByteFormat.memory(b) }
    static func memory(_ b: UInt64) -> String { ByteFormat.memory(b) }
    /// Disk and download sizes, as Finder counts them (see ByteFormat).
    static func disk(_ b: Int64) -> String { ByteFormat.disk(b) }
    static func disk(_ b: UInt64) -> String { ByteFormat.disk(b) }
    static func tokens(_ n: Int) -> String {
        n >= 1_048_576 && n % 1_048_576 == 0 ? "\(n / 1_048_576)M" : n >= 1024 ? "\(n / 1024)K" : "\(n)"
    }
    /// Context sizes to choose from, up to a million tokens.
    static let contextChoices = [4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1_048_576]
    /// Those a model holds: up to its own longest context.
    static func contextChoices(for model: ModelRecord) -> [Int] {
        contextChoices.filter { $0 <= (model.contextLength ?? 131072) }
    }
    static func duration(_ t: TimeInterval) -> String {
        if t < 60 { return String(format: "%.0f s", t) }
        if t < 3600 { return "\(Int(t) / 60) min" }
        return "\(Int(t) / 3600) h \(Int(t) % 3600 / 60) min"
    }
    static func tps(_ v: Double) -> String { String(format: "%.0f tok/s", v) }
}

// MARK: glass

extension View {
    /// The app's card surface: the Spectral card (one look everywhere, light and dark).
    func glassCard(cornerRadius: CGFloat = Spectral.Radius.card, padding: CGFloat = 20) -> some View {
        spectralCard(padding: padding, radius: cornerRadius)
    }
}

struct CardTitle: View {
    let title: String
    var systemImage: String? = nil
    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage).font(.callout.weight(.semibold)).foregroundStyle(Spectral.inkTertiary)
            }
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(Spectral.ink)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: status

extension EngineRunStatus {
    var label: String {
        switch self {
        case .stopped: return "Stopped"
        case .starting: return "Starting"
        case .running: return "Running"
        case .stopping: return "Stopping"
        case .external: return "Port in use"
        }
    }
    var color: Color {
        switch self {
        case .running: return Spectral.ok
        case .starting, .stopping: return Spectral.amber
        case .external: return Spectral.lilac
        case .stopped: return Spectral.inkTertiary
        }
    }
}

extension EngineState {
    /// The status in words. "External" is two things: an app like Ollama running on its own, which Ghost
    /// State uses, and some other program on the port an engine needs.
    var statusLabel: String { status == .external && isService ? "Already running" : status.label }
    /// What that means for the person; nil when the status says it all.
    var statusNote: String? {
        guard status == .external else { return nil }
        return isService ? "\(name) is running on its own, with no model Ghost State started. Starting one of its models uses it as it is."
            : "Another program is using the port \(name) needs, so a model can't start on it until that program quits. Other engines aren't affected."
    }
}

struct StatusPill: View {
    let text: String
    let color: Color
    var pulsing = false
    @State private var dim = false
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
                .opacity(pulsing && dim ? 0.3 : 1)
                .animation(pulsing ? .easeInOut(duration: 0.8).repeatForever() : .default, value: dim)
            Text(text).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
        .onAppear { dim = true }
    }
}

extension MemoryPressure {
    var label: String {
        switch self {
        case .normal: return "Normal"
        case .warning: return "Elevated"
        case .critical: return "Critical"
        case .unknown: return "Unknown"
        }
    }
    var color: Color {
        switch self {
        case .normal: return Spectral.ok
        case .warning: return Spectral.amber
        case .critical: return Spectral.danger
        case .unknown: return Spectral.inkTertiary
        }
    }
}

extension ModelKind {
    var symbol: String {
        switch self {
        case .text: return "text.bubble"
        case .image: return "photo"
        case .speech: return "waveform"
        case .voice: return "speaker.wave.2"
        case .embedding: return "point.3.connected.trianglepath.dotted"
        case .draft: return "hare"
        case .component: return "puzzlepiece"
        case .threeD: return "cube.transparent"
        case .unknown: return "questionmark.square.dashed"
        }
    }
    var tint: Color {
        switch self {
        case .text: return Spectral.cobalt
        case .image: return Spectral.rose
        case .speech, .voice: return Spectral.cyan
        case .embedding: return Spectral.lilac
        case .draft: return Spectral.amber
        case .component: return Spectral.inkSecondary
        case .threeD: return Spectral.mint
        case .unknown: return Spectral.inkTertiary
        }
    }
}

struct KindBadge: View {
    let kind: ModelKind
    var body: some View {
        Label(kind.label, systemImage: kind.symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(kind.tint)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(kind.tint.opacity(0.12), in: Capsule())
            .labelStyle(.titleAndIcon)
            .fixedSize()
    }
}

// MARK: memory

/// Unified memory as one dot bar: wired, compressed, other used; the faint floor is what is free.
struct MemoryBar: View {
    let memory: MemoryInfo
    var height: CGFloat = 14
    var body: some View {
        HalftoneBar(segments: MemoryBar.segments(memory), height: height)
            .accessibilityElement()
            .accessibilityLabel("Memory: \(Fmt.memory(memory.availableBytes)) available of \(ByteFormat.macMemory(memory.totalBytes))")
    }
    static func segments(_ m: MemoryInfo) -> [HalftoneBar.Segment] {
        let total = max(Double(m.totalBytes), 1)
        let wired = Double(m.wiredBytes) / total, compressed = Double(m.compressedBytes) / total
        let other = max(0, 1 - Double(m.availableBytes) / total - wired - compressed)
        // Compressed memory is app memory squeezed: the apps colour, half the dots, next to the apps.
        return [.init(fraction: wired, color: Spectral.lilac), .init(fraction: other, color: Spectral.cobalt),
                .init(fraction: compressed, color: Spectral.cobalt, sparse: true)]
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())   // a target you can hit, not the 15 pt glyph (UI-07)
        }
        .buttonStyle(.borderless)
        .help("Copy")
        .accessibilityLabel(copied ? "Copied" : "Copy \(text)")
    }
}

struct EmptyState: View {
    let title: String
    let systemImage: String
    let message: String
    var body: some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(message))
    }
}

/// A small "?" that explains one or more terms in plain words (UX W2, O3).
struct TermHelp: View {
    let terms: [Glossary.Term]
    init(_ terms: Glossary.Term...) { self.terms = terms }
    @State private var open = false
    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "questionmark.circle").foregroundStyle(Spectral.inkTertiary)
                .frame(minWidth: 20, minHeight: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("What does \(terms.map(\.title).joined(separator: ", ")) mean?")
        .accessibilityLabel("Explain \(terms.map(\.title).joined(separator: ", "))")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(terms, id: \.self) { t in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.title).font(.callout.weight(.semibold))
                        Text(t.explanation).font(.callout).foregroundStyle(Spectral.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
            .frame(width: 320)
        }
    }
}
