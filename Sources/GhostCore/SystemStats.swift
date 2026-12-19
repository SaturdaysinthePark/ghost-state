import Darwin
import Foundation

public enum MemoryPressure: String, Codable, Sendable {
    case normal, warning, critical, unknown
}

/// A snapshot of unified memory. Read straight from the kernel, not by parsing command output.
public struct MemoryInfo: Codable, Sendable, Hashable {
    public var totalBytes: UInt64
    /// Free plus inactive pages: what macOS can hand to a new process without swapping.
    public var availableBytes: UInt64
    public var wiredBytes: UInt64
    public var compressedBytes: UInt64
    public var swapUsedBytes: UInt64
    public var swapTotalBytes: UInt64
    public var pressure: MemoryPressure

    public init(totalBytes: UInt64, availableBytes: UInt64, wiredBytes: UInt64 = 0, compressedBytes: UInt64 = 0,
                swapUsedBytes: UInt64 = 0, swapTotalBytes: UInt64 = 0, pressure: MemoryPressure = .normal) {
        self.totalBytes = totalBytes; self.availableBytes = availableBytes; self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes; self.swapUsedBytes = swapUsedBytes; self.swapTotalBytes = swapTotalBytes
        self.pressure = pressure
    }

    public var totalGB: Double { Double(totalBytes) / 1_073_741_824 }
    public var availableGB: Double { Double(availableBytes) / 1_073_741_824 }
    public var wiredGB: Double { Double(wiredBytes) / 1_073_741_824 }
    public var swapUsedGB: Double { Double(swapUsedBytes) / 1_073_741_824 }
    public var swapTotalGB: Double { Double(swapTotalBytes) / 1_073_741_824 }
}

public enum SystemStats {
    public static func memory() -> MemoryInfo {
        let total: UInt64 = sysctlValue("hw.memsize") ?? 0
        var free: UInt64 = 0, inactive: UInt64 = 0, wired: UInt64 = 0, compressed: UInt64 = 0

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
            free = UInt64(stats.free_count) * page          // includes speculative pages
            inactive = UInt64(stats.inactive_count) * page
            wired = UInt64(stats.wire_count) * page
            compressed = UInt64(stats.compressor_page_count) * page
        }

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let swapOK = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0

        let level: Int32 = sysctlValue("kern.memorystatus_vm_pressure_level") ?? 0
        let pressure: MemoryPressure = level == 1 ? .normal : level == 2 ? .warning : level == 4 ? .critical : .unknown

        return MemoryInfo(totalBytes: total, availableBytes: free + inactive, wiredBytes: wired,
                          compressedBytes: compressed,
                          swapUsedBytes: swapOK ? swap.xsu_used : 0, swapTotalBytes: swapOK ? swap.xsu_total : 0,
                          pressure: pressure)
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
