import GhostCore
import SwiftUI

/// The GPU memory limit, always visible on Overview's Memory card: what it is, who set it, and what it leaves.
struct GPULimitLine: View {
    let memory: MemoryInfo
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if let limit = memory.gpuLimitBytes {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "cpu").foregroundStyle(Spectral.inkTertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("GPU memory limit").font(.callout.weight(.semibold))
                    Text(GPULimitText.detail(memory)).font(.caption).foregroundStyle(GPULimitText.left(limit, memory) < GPUMemory.comfortable ? Spectral.amber : Spectral.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .help("The most macOS lets models hold on the GPU at once, however much memory is free.")
                Spacer(minLength: 4)
                Text("\(GPULimitText.gb(limit)) of \(GPULimitText.gb(memory.totalBytes))").font(.callout.monospaced()).fixedSize().layoutPriority(1)
                Button("Change…") { openSettings() }.controlSize(.small).help("Opens Settings, where the limit can be changed")
            }
        }
    }
}

enum GPULimitText {
    /// Limits are whole gigabytes nearly always: "32 GB", not "32.0 GB".
    static func gb(_ b: UInt64) -> String { b % (1 << 30) == 0 ? "\(b >> 30) GB" : Fmt.memory(b) }
    static func left(_ limit: UInt64, _ m: MemoryInfo) -> UInt64 { m.totalBytes - min(limit, m.totalBytes) }

    static func detail(_ m: MemoryInfo) -> String {
        guard let limit = m.gpuLimitBytes else { return "" }
        let usual = GPUMemory.usual(totalBytes: m.totalBytes)
        let set = m.gpuLimitChosen != true ? "Set by macOS" : limit > usual ? "Raised from about \(GPULimitText.gb(usual))" : limit < usual ? "Lowered from about \(GPULimitText.gb(usual))" : "Set by hand"
        return "\(set). A full GPU leaves \(GPULimitText.gb(left(limit, m))) for macOS and apps."
    }
}

/// Settings › GPU memory limit.
struct GPULimitSettings: View {
    @Environment(AppModel.self) private var app
    /// The limit chosen on the slider, in GB; nil until it is moved.
    @State private var wanted: Double?

    var body: some View {
        Section("GPU memory limit") {
            if let m = app.state?.system, let limit = m.gpuLimitBytes {
                let now = Double(limit) / 1_073_741_824
                LabeledContent("Now", value: "\(GPULimitText.gb(limit)) of \(GPULimitText.gb(m.totalBytes))")
                Text("The most macOS lets models hold on the GPU at once, however much memory is free. \(GPULimitText.detail(m))")
                    .font(.caption).foregroundStyle(.secondary)
                if let range = GPUMemory.range(totalBytes: m.totalBytes) {
                    let value = min(max((wanted ?? now).rounded(), Double(range.lowerBound)), Double(range.upperBound))
                    let left = m.totalBytes - UInt64(value) << 30
                    Slider(value: Binding(get: { value }, set: { wanted = $0 }), in: Double(range.lowerBound)...Double(range.upperBound), step: 1) {
                        Text("New limit")
                    } minimumValueLabel: { Text("\(range.lowerBound) GB").font(.caption) } maximumValueLabel: { Text("\(range.upperBound) GB").font(.caption) }
                        .accessibilityValue("\(Int(value)) GB")
                    Label("\(Int(value)) GB for models leaves \(GPULimitText.gb(left)) for macOS and apps." + (left < GPUMemory.comfortable ? " That is little: with a model that fills it, other apps may slow down badly or be closed by macOS." : ""),
                          systemImage: left < GPUMemory.comfortable ? "exclamationmark.triangle" : "checkmark.circle")
                        .font(.callout).foregroundStyle(left < GPUMemory.comfortable ? Spectral.amber : Spectral.ok).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Set to \(Int(value)) GB…") { app.setGPULimit(gigabytes: Int(value)); wanted = nil }.disabled(value == now)
                        if m.gpuLimitChosen == true { Button("Use macOS's Own…") { app.setGPULimit(gigabytes: nil); wanted = nil } }
                        Spacer()
                        CopyPill(text: GPUMemory.command(gigabytes: Int(value)), title: "Copy Command").help(GPUMemory.command(gigabytes: Int(value)))
                    }
                    Text("macOS asks for your password in its own window; Ghost State never sees it. The limit goes back to macOS's own when the Mac restarts. Models started after the change use it.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("This Mac has too little memory to raise it safely.").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Waiting for the helper…").foregroundStyle(.secondary)
            }
        }
    }
}
