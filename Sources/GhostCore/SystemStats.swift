import Darwin
import Foundation

public enum MemoryPressure: String, Codable, Sendable {
    case normal, warning, critical, unknown
}

/// A snapshot of unified memory. Read straight from the kernel, not by parsing command output.
public struct MemoryInfo: Codable, Sendable, Hashable {
    public var totalBytes: UInt64
    /// What Activity Monitor leaves: physical memory minus Memory Used (apps' own memory, wired
    /// and compressed). File cache counts as free: macOS drops it as soon as something needs room.
    public var availableBytes: UInt64
    public var wiredBytes: UInt64
    public var compressedBytes: UInt64
    public var swapUsedBytes: UInt64
    public var swapTotalBytes: UInt64
    public var pressure: MemoryPressure
    /// The most macOS lets the GPU hold (GPUMemory). Nil from a helper that doesn't say.
    public var gpuLimitBytes: UInt64?
    /// Whether someone set that limit, rather than macOS.
    public var gpuLimitChosen: Bool?

    public init(totalBytes: UInt64, availableBytes: UInt64, wiredBytes: UInt64 = 0, compressedBytes: UInt64 = 0,
                swapUsedBytes: UInt64 = 0, swapTotalBytes: UInt64 = 0, pressure: MemoryPressure = .normal,
                gpuLimitBytes: UInt64? = nil, gpuLimitChosen: Bool? = nil) {
        self.totalBytes = totalBytes; self.availableBytes = availableBytes; self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes; self.swapUsedBytes = swapUsedBytes; self.swapTotalBytes = swapTotalBytes
        self.pressure = pressure; self.gpuLimitBytes = gpuLimitBytes; self.gpuLimitChosen = gpuLimitChosen
    }

    public var totalGB: Double { Double(totalBytes) / 1_073_741_824 }
    public var availableGB: Double { Double(availableBytes) / 1_073_741_824 }
    public var wiredGB: Double { Double(wiredBytes) / 1_073_741_824 }
    public var swapUsedGB: Double { Double(swapUsedBytes) / 1_073_741_824 }
    public var swapTotalGB: Double { Double(swapTotalBytes) / 1_073_741_824 }
}

/// The kernel's page counts that decide how much memory is free (vm_stat's names in comments).
public struct VMPages: Sendable, Hashable {
    /// "Pages free" plus "Pages speculative".
    public var free: UInt64
    public var inactive: UInt64
    /// "Anonymous pages": apps' own memory.
    public var anonymous: UInt64
    /// "File-backed pages": file cache.
    public var fileBacked: UInt64
    public var purgeable: UInt64
    public var wired: UInt64
    /// "Pages occupied by compressor".
    public var compressor: UInt64
    public init(free: UInt64, inactive: UInt64, anonymous: UInt64, fileBacked: UInt64, purgeable: UInt64, wired: UInt64, compressor: UInt64) {
        self.free = free; self.inactive = inactive; self.anonymous = anonymous; self.fileBacked = fileBacked
        self.purgeable = purgeable; self.wired = wired; self.compressor = compressor
    }
}

public enum SystemStats {
    /// Free memory as Activity Monitor counts it: physical memory minus Memory Used, which is app
    /// memory (anonymous pages less purgeable ones) plus wired plus what the compressor occupies.
    /// Not "free + inactive": inactive pages are partly apps' own memory, which macOS can only
    /// compress or swap, and file cache in use is left out of them, so that figure was off by
    /// several GB either way depending on what was open.
    public static func availableBytes(totalBytes: UInt64, pages: VMPages, pageSize: UInt64) -> UInt64 {
        let appMemory = pages.anonymous - min(pages.purgeable, pages.anonymous)
        let used = (appMemory + pages.wired + pages.compressor) * pageSize
        return used >= totalBytes ? 0 : totalBytes - used
    }

    public static func memory() -> MemoryInfo {
        let total: UInt64 = sysctlValue("hw.memsize") ?? 0
        var available: UInt64 = 0, wired: UInt64 = 0, compressed: UInt64 = 0

        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let page = UInt64(pageSize)
            let pages = VMPages(free: UInt64(stats.free_count),      // includes speculative pages
                                inactive: UInt64(stats.inactive_count),
                                anonymous: UInt64(stats.internal_page_count), fileBacked: UInt64(stats.external_page_count),
                                purgeable: UInt64(stats.purgeable_count), wired: UInt64(stats.wire_count),
                                compressor: UInt64(stats.compressor_page_count))
            available = availableBytes(totalBytes: total, pages: pages, pageSize: page)
            wired = pages.wired * page
            compressed = pages.compressor * page
        }

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let swapOK = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0

        let level: Int32 = sysctlValue("kern.memorystatus_vm_pressure_level") ?? 0
        let pressure: MemoryPressure = level == 1 ? .normal : level == 2 ? .warning : level == 4 ? .critical : .unknown

        return MemoryInfo(totalBytes: total, availableBytes: available, wiredBytes: wired,
                          compressedBytes: compressed,
                          swapUsedBytes: swapOK ? swap.xsu_used : 0, swapTotalBytes: swapOK ? swap.xsu_total : 0,
                          pressure: pressure, gpuLimitBytes: GPUMemory.current(totalBytes: total), gpuLimitChosen: GPUMemory.chosen() != nil)
    }

    static func sysctlValue<T: FixedWidthInteger>(_ name: String) -> T? {
        var value: T = 0
        var size = MemoryLayout<T>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }
}

extension SystemStats {
    /// How small the compressor makes memory: the pages it occupies over the pages it holds
    /// (0.25 when it holds none).
    public static func compressionRatio() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let rc = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard rc == KERN_SUCCESS, stats.total_uncompressed_pages_in_compressor > 0 else { return 0.25 }
        return min(1, Double(stats.compressor_page_count) / Double(stats.total_uncompressed_pages_in_compressor))
    }
}
