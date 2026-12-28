import Darwin
import Foundation

/// A running process as seen by Ghost State.
public struct ProcessSnapshot: Sendable, Hashable, Codable {
    public var pid: Int32
    /// Full argument list joined by spaces (what `pgrep -f` matches against).
    public var commandLine: String
    /// Seconds since 1970 when the process started; together with the pid this identifies a process
    /// even after the pid number is reused.
    public var startTime: UInt64
}

public enum Processes {
    /// All processes whose arguments this user can read.
    public static func all() -> [ProcessSnapshot] {
        let needed = proc_listallpids(nil, 0)
        guard needed > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(needed) + 64)
        let n = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        guard n > 0 else { return [] }
        return pids.prefix(Int(n)).compactMap { pid in
            guard pid > 0, let cmd = commandLine(pid), let start = startTime(pid) else { return nil }
            return ProcessSnapshot(pid: pid, commandLine: cmd, startTime: start)
        }
    }

    /// Pids whose full command line matches `pattern` (a regular expression), excluding this process.
    /// Anchor patterns with `^` so a shell command that merely mentions an engine never matches.
    public static func pids(matching pattern: String) -> [Int32] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let me = getpid()
        return all().filter { p in
            p.pid != me && re.firstMatch(in: p.commandLine, range: NSRange(p.commandLine.startIndex..., in: p.commandLine)) != nil
        }.map(\.pid).sorted()
    }

    /// True if the process exists (including when it belongs to another user).
    public static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// True if `pid` is alive and is still the same process that started at `startTime`.
    public static func isSameProcess(pid: Int32, startTime: UInt64) -> Bool {
        isAlive(pid) && Processes.startTime(pid) == startTime
    }

    public static func startTime(_ pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec
    }

    /// Physical memory footprint in bytes (the figure Activity Monitor shows as "Memory").
    public static func footprint(_ pid: Int32) -> UInt64? {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return rc == 0 ? info.ri_phys_footprint : nil
    }

    /// Resident and compressed bytes (compressed counted at their uncompressed size), from the
    /// task's VM info. Nil when macOS won't say.
    public static func vmInfo(_ pid: Int32) -> (footprint: UInt64, resident: UInt64, compressed: UInt64)? {
        var port: mach_port_name_t = 0
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(port, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return rc == KERN_SUCCESS ? (info.phys_footprint, info.resident_size, info.compressed) : nil
    }

    /// The process's arguments, read with KERN_PROCARGS2.
    public static func commandLine(_ pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = MemoryLayout<Int32>.size
        while i < size && buffer[i] != 0 { i += 1 }   // executable path
        while i < size && buffer[i] == 0 { i += 1 }   // padding
        var args: [String] = []
        while args.count < argc && i < size {
            let start = i
            while i < size && buffer[i] != 0 { i += 1 }
            args.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return args.isEmpty ? nil : args.joined(separator: " ")
    }
}

public enum Ports {
    /// True if something accepts TCP connections on 127.0.0.1:`port` within `timeout` seconds.
    public static func isOpen(_ port: Int, timeout: Double = 0.3, host: String = "127.0.0.1") -> Bool {
        guard port > 0 && port < 65536 else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr(host)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, Int32(timeout * 1000)) == 1 else { return false }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        return err == 0
    }

    /// Whether something on `port` takes connections at this Mac's address on the network, not only from the Mac itself.
    public static func answersOnNetwork(_ port: Int) -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        var at = list
        while let i = at?.pointee {
            defer { at = i.ifa_next }
            guard let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), i.ifa_flags & UInt32(IFF_LOOPBACK) == 0, i.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let address = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            if isOpen(port, host: String(cString: inet_ntoa(address))) { return true }
        }
        return false
    }

    /// Waits until the port accepts connections or the deadline passes.
    public static func waitUntilOpen(_ port: Int, timeout: Double, interval: Double = 0.25) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isOpen(port) { return true }
            try? await Task.sleep(nanoseconds: UInt64(interval * 1e9))
        }
        return isOpen(port)
    }
}
