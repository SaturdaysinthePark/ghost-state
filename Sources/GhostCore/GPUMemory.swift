import Foundation
import Metal

/// How much of the Mac's memory macOS lets the GPU hold at once: the most a model on the GPU can take,
/// however much is free. macOS picks it from the Mac's memory; `sysctl iogpu.wired_limit_mb` changes it
/// until the next restart (0 is macOS's own choice).
public enum GPUMemory {
    static let setting = "iogpu.wired_limit_mb"

    /// The limit someone set, in bytes; nil while macOS chooses.
    public static func chosen() -> UInt64? {
        guard let mb: Int32 = SystemStats.sysctlValue(setting), mb > 0 else { return nil }
        return UInt64(mb) << 20
    }

    /// macOS's own limit for a Mac with this much memory: three quarters, or two thirds below 36 GB.
    /// Apple doesn't document it; these are the figures its Macs report.
    public static func usual(totalBytes: UInt64) -> UInt64 { totalBytes >= 36 << 30 ? totalBytes / 4 * 3 : totalBytes / 3 * 2 }

    /// Metal devices are safe to use from any thread; SDKs before macOS 26's don't say so to the compiler.
    private struct Device: @unchecked Sendable { let metal = MTLCreateSystemDefaultDevice() }
    private static let device = Device()

    /// The limit now. Metal says what macOS chose; a figure far above the usual one is a stale answer from
    /// before the setting was put back.
    static func current(totalBytes: UInt64) -> UInt64 {
        if let c = chosen() { return min(c, totalBytes) }
        let usual = usual(totalBytes: totalBytes)
        guard let metal = device.metal?.recommendedMaxWorkingSetSize, metal > 1 << 30, metal <= usual / 100 * 115 else { return usual }
        return metal
    }

    /// The limits worth offering, in whole GB: from macOS's own up to all but 4 GB. Nil on a Mac too small to raise it.
    public static func range(totalBytes: UInt64) -> ClosedRange<Int>? {
        let low = Int(usual(totalBytes: totalBytes) >> 30), high = Int(totalBytes >> 30) - 4
        return high > low ? low...high : nil
    }

    /// Below this much left for macOS and apps, a full GPU makes the whole Mac struggle.
    public static let comfortable: UInt64 = 8 << 30

    /// The Terminal command that sets the limit; nil GB puts macOS's own back.
    public static func command(gigabytes: Int?) -> String { "sudo sysctl \(setting)=\((gigabytes ?? 0) * 1024)" }

    /// The same for AppleScript, which has macOS ask for an administrator's password in its own window.
    /// Only a whole number ever goes in.
    public static func appleScript(gigabytes: Int?) -> String {
        "do shell script \"/usr/sbin/sysctl \(setting)=\((gigabytes ?? 0) * 1024)\" with administrator privileges"
    }
}

extension MemoryInfo {
    /// The most models may hold together: what the GPU is allowed, and never so much that macOS has no room.
    public var modelCeiling: Int64 { min(Int64(totalBytes) * 85 / 100, gpuLimitBytes.map { Int64($0) } ?? .max) }

    /// Room for another model beside these: what is free, within what the GPU may still take.
    public func room(beside running: [RunPlan.Running]) -> Int64 {
        let free = Int64(availableBytes)
        guard let limit = gpuLimitBytes else { return free }
        return min(free, max(0, Int64(limit) - running.reduce(0) { $0 + $1.bytes }))
    }
}
