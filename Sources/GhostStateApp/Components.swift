import GhostCore
import SwiftUI

// MARK: formatting

enum Fmt {
    static func bytes(_ b: Int64) -> String {
        let gb = Double(b) / 1e9
        if gb >= 100 { return String(format: "%.0f GB", gb) }
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(b) / 1e6)
    }
    static func bytes(_ b: UInt64) -> String { bytes(Int64(clamping: b)) }
    static func gb(_ v: Double) -> String { String(format: "%.1f GB", v) }
    static func tokens(_ n: Int) -> String { n >= 1024 ? "\(n / 1024)K" : "\(n)" }
    static func duration(_ t: TimeInterval) -> String {
        if t < 60 { return String(format: "%.0f s", t) }
        if t < 3600 { return "\(Int(t) / 60) min" }
        return "\(Int(t) / 3600) h \(Int(t) % 3600 / 60) min"
    }
    static func tps(_ v: Double) -> String { String(format: "%.0f tok/s", v) }
}

// MARK: glass

extension View {
    /// The app's card surface: Liquid Glass where available, a material otherwise.
    @ViewBuilder func glassCard(cornerRadius: CGFloat = 18, padding: CGFloat = 16) -> some View {
        let shaped = self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
        #if compiler(>=6.2)   // Liquid Glass needs the macOS 26 SDK (Xcode 26); older toolchains get the material.
        if #available(macOS 26, *) {
            shaped.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            shaped.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.white.opacity(0.08)))
        }
        #else
        shaped.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.white.opacity(0.08)))
        #endif
    }
}

struct CardTitle: View {
    let title: String
    var systemImage: String? = nil
    var body: some View {
        Label {
            Text(title).font(.headline)
        } icon: {
            if let systemImage { Image(systemName: systemImage).foregroundStyle(.secondary) }
        }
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
        case .external: return "Running outside Ghost State"
        }
    }
    var color: Color {
        switch self {
        case .running: return .green
        case .starting, .stopping: return .orange
        case .external: return .purple
        case .stopped: return .secondary
        }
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
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        case .unknown: return .secondary
        }
    }
}

extension ModelKind {
    var symbol: String {
        switch self {
        case .text: return "text.bubble"
        case .image: return "photo"
        case .speech: return "waveform"
        case .embedding: return "point.3.connected.trianglepath.dotted"
        case .draft: return "hare"
        case .component: return "puzzlepiece"
        case .unknown: return "questionmark.square.dashed"
        }
    }
    var tint: Color {
        switch self {
        case .text: return .blue
        case .image: return .pink
        case .speech: return .teal
        case .embedding: return .indigo
        case .draft: return .orange
        case .component: return .gray
        case .unknown: return .secondary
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

/// Unified memory as one bar: wired, other used, available.
struct MemoryBar: View {
    let memory: MemoryInfo
    var height: CGFloat = 10
    var body: some View {
        GeometryReader { geo in
            let total = max(Double(memory.totalBytes), 1)
            let wired = Double(memory.wiredBytes) / total
            let used = max(0, 1 - Double(memory.availableBytes) / total - wired)
            HStack(spacing: 2) {
                Capsule().fill(memory.pressure.color.gradient).frame(width: geo.size.width * wired)
                Capsule().fill(memory.pressure.color.opacity(0.45)).frame(width: geo.size.width * used)
                Capsule().fill(.quaternary)
            }
        }
        .frame(height: height)
        .animation(.smooth, value: memory.availableBytes)
        .accessibilityElement()
        .accessibilityLabel("Memory: \(Fmt.gb(memory.availableGB)) available of \(Fmt.gb(memory.totalGB))")
    }
}

/// A small line chart of recent values.
struct Sparkline: View {
    let values: [Double]
    let maxValue: Double
    var color: Color = .accentColor
    var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            ZStack {
                if pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                        pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height))
                    }.fill(color.opacity(0.15).gradient)
                    Path { p in p.addLines(pts) }.stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }
            }
        }
    }
    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1, maxValue > 0 else { return [] }
        let step = size.width / CGFloat(max(values.count - 1, 1))
        return values.enumerated().map { i, v in
            CGPoint(x: CGFloat(i) * step, y: size.height * (1 - CGFloat(min(v / maxValue, 1))))
        }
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
        }
        .buttonStyle(.borderless)
        .help("Copy")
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
