import Foundation

/// File-system helpers that never throw: unreadable entries are skipped.
public enum Files {
    /// Total bytes of regular files under `path`. Symlinks to files are followed
    /// (Hugging Face snapshots are symlinks into a blob store); symlinked directories are not,
    /// so a cycle cannot hang the scan. Returns the file size for a file and 0 when missing.
    public static func size(atPath path: String) -> Int64 {
        var st = stat()
        guard !path.isEmpty, stat(path, &st) == 0 else { return 0 }
        if isRegular(st) { return Int64(st.st_size) }
        guard isDirectory(st) else { return 0 }
        return directorySize(path)
    }

    private static func directorySize(_ dir: String) -> Int64 {
        var total: Int64 = 0
        for name in sortedEntries(dir) {
            let child = (dir as NSString).appendingPathComponent(name)
            var lst = stat()
            guard lstat(child, &lst) == 0 else { continue }
            if isSymlink(lst) {
                var st = stat()
                if stat(child, &st) == 0, isRegular(st) { total += Int64(st.st_size) }
            } else if isRegular(lst) {
                total += Int64(lst.st_size)
            } else if isDirectory(lst) {
                total += directorySize(child)
            }
        }
        return total
    }

    /// Directory entries in sorted order, or [] if the directory cannot be read.
    public static func sortedEntries(_ dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
    }

    /// Recursively lists regular files (following file symlinks, not directory symlinks), in sorted order.
    public static func walkFiles(_ dir: String) -> [String] {
        var out: [String] = []
        for name in sortedEntries(dir) {
            let child = (dir as NSString).appendingPathComponent(name)
            var lst = stat()
            guard lstat(child, &lst) == 0 else { continue }
            if isDirectory(lst) {
                out += walkFiles(child)
            } else if isRegular(lst) {
                out.append(child)
            } else if isSymlink(lst) {
                var st = stat()
                if stat(child, &st) == 0, isRegular(st) { out.append(child) }
            }
        }
        return out
    }

    public static func isDirectory(atPath path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 && isDirectory(st)
    }

    public static func isFile(atPath path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 && isRegular(st)
    }

    public static func modificationTime(atPath path: String) -> Double {
        var st = stat()
        guard stat(path, &st) == 0 else { return 0 }
        return Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
    }

    public static func realPath(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }

    static func isRegular(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFREG }
    static func isDirectory(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFDIR }
    static func isSymlink(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFLNK }

    /// Writes data atomically (temp file + rename) so a crash never leaves a half-written file.
    public static func writeAtomically(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
    }
}
