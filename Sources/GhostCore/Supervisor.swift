import Darwin
import Foundation

/// How to launch one engine process.
public struct LaunchSpec: Codable, Sendable, Hashable {
    /// Absolute path, or a name looked up on PATH.
    public var executable: String
    public var arguments: [String]
    /// Added on top of the current environment.
    public var environment: [String: String]
    public var workingDirectory: String?

    public init(executable: String, arguments: [String] = [], environment: [String: String] = [:], workingDirectory: String? = nil) {
        self.executable = executable; self.arguments = arguments
        self.environment = environment; self.workingDirectory = workingDirectory
    }
}

/// A process Ghost State started. Saved to disk so a restarted helper can find it again.
public struct ManagedProcess: Codable, Sendable, Hashable {
    public var key: String
    public var pid: Int32
    public var startTime: UInt64
    public var commandLine: String
    public var logPath: String
    public var launchedAt: Date

    public init(key: String, pid: Int32, startTime: UInt64, commandLine: String, logPath: String, launchedAt: Date) {
        self.key = key; self.pid = pid; self.startTime = startTime; self.commandLine = commandLine
        self.logPath = logPath; self.launchedAt = launchedAt
    }
}

public enum SupervisorError: Error, LocalizedError, Sendable {
    case executableNotFound(String)
    case spawnFailed(String, Int32)
    case alreadyRunning(String)

    public var errorDescription: String? {
        switch self {
        case .executableNotFound(let name): return "Cannot find the program “\(name)”. Is it installed and on PATH?"
        case .spawnFailed(let name, let code): return "Could not start \(name): \(String(cString: strerror(code)))"
        case .alreadyRunning(let key): return "\(key) is already running"
        }
    }
}

public struct StopResult: Codable, Sendable, Hashable {
    public var stopped: Bool
    /// True when the process ignored SIGTERM and had to be killed.
    public var forced: Bool
    public init(stopped: Bool, forced: Bool) { self.stopped = stopped; self.forced = forced }
}

/// Starts engine processes in their own process group, captures their output to a log file,
/// stops the whole group (so helper processes die too), reaps exits, and re-adopts processes
/// it started before a restart. It never signals a process it did not start.
public actor Supervisor {
    private let stateFile: URL
    private let logDirectory: URL
    private var processes: [String: ManagedProcess] = [:]
    private var exitCodes: [String: Int32] = [:]
    private var exitSources: [Int32: DispatchSourceProcess] = [:]

    public init(stateDirectory: URL) {
        self.stateFile = stateDirectory.appendingPathComponent("processes.json")
        self.logDirectory = stateDirectory.appendingPathComponent("logs")
    }

    /// Loads processes started by an earlier helper and keeps the ones that are still the same process.
    /// Returns the adopted processes.
    @discardableResult
    public func adoptPrevious() -> [ManagedProcess] {
        guard let data = try? Data(contentsOf: stateFile),
              let saved = try? GhostJSON.decoder().decode([String: ManagedProcess].self, from: data) else { return [] }
        processes = saved.filter { Processes.isSameProcess(pid: $0.value.pid, startTime: $0.value.startTime) }
        save()
        return Array(processes.values)
    }

    public func launch(key: String, spec: LaunchSpec) throws -> ManagedProcess {
        if let existing = processes[key], Processes.isSameProcess(pid: existing.pid, startTime: existing.startTime) {
            throw SupervisorError.alreadyRunning(key)
        }
        var env = ProcessInfo.processInfo.environment
        env.merge(spec.environment) { _, new in new }
        guard let exe = Supervisor.resolve(spec.executable, path: env["PATH"] ?? "/usr/bin:/bin") else {
            throw SupervisorError.executableNotFound(spec.executable)
        }
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let logPath = logDirectory.appendingPathComponent("\(Supervisor.safeName(key)).log").path
        let header = "\n=== \(ISO8601DateFormatter().string(from: Date())) \(exe) \(spec.arguments.joined(separator: " "))\n"
        if let h = FileHandle(forWritingAtPath: logPath) ?? {
            FileManager.default.createFile(atPath: logPath, contents: nil); return FileHandle(forWritingAtPath: logPath)
        }() {
            h.seekToEndOfFile(); h.write(Data(header.utf8)); try? h.close()
        }

        let pid = try Supervisor.spawn(exe, arguments: spec.arguments, environment: env,
                                       workingDirectory: spec.workingDirectory, logPath: logPath)
        let record = ManagedProcess(key: key, pid: pid, startTime: Processes.startTime(pid) ?? 0,
                                    commandLine: ([exe] + spec.arguments).joined(separator: " "),
                                    logPath: logPath, launchedAt: Date())
        processes[key] = record
        exitCodes[key] = nil
        watchExit(key: key, pid: pid)
        save()
        return record
    }

    /// Sends SIGTERM to the process group, waits up to `grace` seconds, then SIGKILL.
    public func stop(key: String, grace: Double = 10) async -> StopResult {
        guard let p = processes[key] else { return StopResult(stopped: false, forced: false) }
        guard Processes.isSameProcess(pid: p.pid, startTime: p.startTime) || exitCodes[key] == nil && Processes.isAlive(p.pid) else {
            forget(key)
            return StopResult(stopped: true, forced: false)
        }
        signalGroup(p.pid, SIGTERM)
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline {
            if !groupAlive(p.pid) { forget(key); return StopResult(stopped: true, forced: false) }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        signalGroup(p.pid, SIGKILL)
        for _ in 0..<30 where groupAlive(p.pid) { try? await Task.sleep(nanoseconds: 100_000_000) }
        let gone = !groupAlive(p.pid)
        if gone { forget(key) }
        return StopResult(stopped: gone, forced: true)
    }

    /// Processes that are still alive.
    public func running() -> [ManagedProcess] {
        processes.values.filter { exitCodes[$0.key] == nil && Processes.isSameProcess(pid: $0.pid, startTime: $0.startTime) }
            .sorted { $0.key < $1.key }
    }

    public func process(_ key: String) -> ManagedProcess? { processes[key] }

    /// Exit status if a process this helper started has exited (nil while running or unknown).
    public func exitCode(_ key: String) -> Int32? { exitCodes[key] }

    /// The last `lines` lines of the process log.
    /// Where output for `key` is written.
    public nonisolated func logURL(_ key: String) -> URL {
        logDirectory.appendingPathComponent("\(Supervisor.safeName(key)).log")
    }

    public func logTail(_ key: String, lines: Int = 40) -> String {
        guard let path = processes[key]?.logPath ?? Optional(logDirectory.appendingPathComponent("\(Supervisor.safeName(key)).log").path),
              let data = FileManager.default.contents(atPath: path) else { return "" }
        let text = String(decoding: data.suffix(256 * 1024), as: UTF8.self)
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }

    // MARK: - internals

    private func forget(_ key: String) {
        if let p = processes[key] { exitSources.removeValue(forKey: p.pid)?.cancel() }
        processes[key] = nil
        save()
    }

    private func watchExit(key: String, pid: Int32) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        source.setEventHandler { [weak self] in
            var status: Int32 = 0
            waitpid(pid, &status, 0)   // reap: no zombies
            let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            // Take a strong reference first: Swift 6.1 rejects sending a captured weak var into a Task.
            guard let supervisor = self else { return }
            Task { await supervisor.recordExit(key: key, pid: pid, code: code) }
        }
        exitSources[pid] = source
        source.resume()
        // The child may have exited before the source was armed.
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == pid {
            let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            recordExit(key: key, pid: pid, code: code)
        }
    }

    private func recordExit(key: String, pid: Int32, code: Int32) {
        guard processes[key]?.pid == pid, exitCodes[key] == nil else { return }
        exitCodes[key] = code
        exitSources.removeValue(forKey: pid)?.cancel()
    }

    private func save() {
        if let data = try? GhostJSON.encoder(pretty: true).encode(processes) {
            try? Files.writeAtomically(data, to: stateFile)
        }
    }

    private func signalGroup(_ pid: Int32, _ sig: Int32) {
        if killpg(pid, sig) != 0 { kill(pid, sig) }
    }

    private func groupAlive(_ pgid: Int32) -> Bool {
        killpg(pgid, 0) == 0 || (errno == EPERM)
    }

    static func safeName(_ key: String) -> String {
        String(key.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" })
    }

    static func resolve(_ name: String, path: String) -> String? {
        if name.contains("/") { return access(name, X_OK) == 0 ? name : nil }
        for dir in path.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if access(candidate, X_OK) == 0 { return candidate }
        }
        // Apps started from Finder get a minimal PATH, so also look where installers put engines.
        let home = NSHomeDirectory()
        // For trying Ghost State as a new Mac would run it: tools outside the (pretend) home folder are not there.
        if ProcessInfo.processInfo.environment["GHOSTSTATE_BARE_MAC"] != nil { return nil }
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.lmstudio/bin", "\(home)/.magnitude/bin"]
        where access("\(dir)/\(name)", X_OK) == 0 {
            return "\(dir)/\(name)"
        }
        return nil
    }

    /// posix_spawn into a new process group, stdin from /dev/null, stdout+stderr appended to the log.
    /// POSIX_SPAWN_CLOEXEC_DEFAULT keeps our own sockets and files out of the engine.
    static func spawn(_ exe: String, arguments: [String], environment: [String: String],
                      workingDirectory: String?, logPath: String) throws -> Int32 {
        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Engines must not inherit this process's blocked or ignored signals, or SIGTERM would be
        // swallowed and every stop would end in SIGKILL (no chance to flush caches or free the port).
        var allSignals = sigset_t(), noSignals = sigset_t()
        sigfillset(&allSignals); sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attr, &allSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                              | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attr, 0)

        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, logPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        if let wd = workingDirectory { posix_spawn_file_actions_addchdir_np(&actions, wd) }

        let argv = ([exe] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, exe, &actions, &attr, argv, envp)
        guard rc == 0 else { throw SupervisorError.spawnFailed((exe as NSString).lastPathComponent, rc) }
        return pid
    }
}
