import Foundation

/// Every size Ghost State shows, in the app, in the helper's messages and on the command line,
/// goes through here, so the same bytes never print as two different numbers.
///
/// One rule, as the Mac itself uses: memory is counted the way Activity Monitor and About This
/// Mac count it (1 GB = 2^30 bytes, so a 36 GB Mac shows 36 GB), and disk and download sizes the
/// way Finder counts them (1 GB = 10^9 bytes, so a file reads the same here and in Finder). Both
/// are called GB, as Apple calls them. Where a model's file size and what it holds in memory
/// appear together, the memory figure says "in memory".
public enum ByteFormat {
    /// Memory: free, used, a model's footprint, a fit's parts, swap, apps.
    public static func memory(_ bytes: Int64) -> String { format(bytes, unit: 1_073_741_824) }
    public static func memory(_ bytes: UInt64) -> String { memory(Int64(clamping: bytes)) }

    /// Disk and download sizes: model files, drives, the library.
    public static func disk(_ bytes: Int64) -> String { format(bytes, unit: 1_000_000_000) }
    public static func disk(_ bytes: UInt64) -> String { disk(Int64(clamping: bytes)) }

    /// A Mac's memory as Apple names it: "36 GB".
    public static func macMemory(_ totalBytes: UInt64) -> String {
        "\(Int((Double(totalBytes) / 1_073_741_824).rounded())) GB"
    }

    /// Below 1000 MB in megabytes, whole; then gigabytes with one decimal up to 100, whole
    /// gigabytes up to 1000, then terabytes. One sub-gigabyte rule everywhere, so "640 MB" is
    /// never "0.6 GB" on the next line, and "1017 MB" is never beside "1.0 GB". Below a megabyte,
    /// kilobytes, and below a kilobyte, bytes, so something small never reads "0 MB" (nothing does).
    static func format(_ bytes: Int64, unit: Double) -> String {
        let sign = bytes < 0 ? "-" : ""
        let b = Double(bytes.magnitude)
        let step: Double = unit == 1_073_741_824 ? 1024 : 1000
        if bytes == 0 { return "0 MB" }
        if b < step { return sign + "\(bytes.magnitude) bytes" }
        if b / step < 999.5 && b < step * step { return sign + String(format: "%.0f KB", b / step) }
        let mb = b / (unit / step)
        if mb < 999.5 { return sign + String(format: "%.0f MB", mb) }
        let gb = b / unit
        if gb < 99.95 { return sign + String(format: "%.1f GB", gb) }
        if gb < 999.5 { return sign + String(format: "%.0f GB", gb) }
        return sign + String(format: "%.2f TB", gb / (unit == 1_073_741_824 ? 1024 : 1000))
    }
}
