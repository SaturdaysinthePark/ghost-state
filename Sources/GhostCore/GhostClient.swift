import Darwin
import Foundation

public enum GhostClientError: Error, LocalizedError, Sendable {
    case helperNotRunning(String)
    case api(status: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .helperNotRunning(let detail): return "The Ghost State helper is not running. \(detail)"
        case .api(_, let message): return message
        }
    }
}

/// Where the helper program is, for a command-line tool that may have been run through a
/// symlink on PATH (where argv[0] is just "ghoststate"): beside the tool's real file, else in an
/// installed Ghost State app. Never relative to the current folder, which could hold anything.
public enum HelperLocator {
    public static let appPaths = ["/Applications/Ghost State.app", NSHomeDirectory() + "/Applications/Ghost State.app"]

    public static func find(executable: URL? = Bundle.main.executableURL, apps: [String] = appPaths) -> String? {
        var candidates: [String] = []
        if let exe = executable, exe.path.hasPrefix("/") {
            candidates.append(exe.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("ghoststated").path)
        }
        candidates += apps.map { $0 + "/Contents/MacOS/ghoststated" }
        return candidates.first { $0.hasPrefix("/") && access($0, X_OK) == 0 }
    }
}

/// Talks to the running helper over the local API. Used by the CLI and the app.
public struct GhostClient: Sendable {
    public let baseURL: URL
    let token: String

    public init(baseURL: URL, token: String) { self.baseURL = baseURL; self.token = token }

    /// Connects to the helper for `stateDirectory`, launching `helperExecutable` in the background if needed.
    public static func connect(stateDirectory: URL = GhostPaths.defaultStateDirectory,
                               launching helperExecutable: String? = nil) async throws -> GhostClient {
        if let c = await existing(stateDirectory) { return c }
        guard let exe = helperExecutable, exe.hasPrefix("/"), access(exe, X_OK) == 0 else {
            throw GhostClientError.helperNotRunning("Open Ghost State, or run: open -a \"Ghost State\"")
        }
        try launchDetached(exe, arguments: ["--state-dir", stateDirectory.path],
                           log: stateDirectory.appendingPathComponent("helper.log").path)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let c = await existing(stateDirectory) { return c }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        throw GhostClientError.helperNotRunning("It did not start; see \(stateDirectory.appendingPathComponent("helper.log").path)")
    }

    /// The running helper, without launching one.
    public static func existingClient(_ dir: URL = GhostPaths.defaultStateDirectory) async -> GhostClient? { await existing(dir) }

    static func existing(_ dir: URL) async -> GhostClient? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("helper.json")),
              let info = try? GhostJSON.decoder().decode(HelperInfo.self, from: data),
              let token = try? String(contentsOf: dir.appendingPathComponent("token"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              Processes.isAlive(info.pid),
              let url = URL(string: "http://127.0.0.1:\(info.port)/v1") else { return nil }
        let client = GhostClient(baseURL: url, token: token)
        return await HTTPClient.isHealthy(url.appendingPathComponent("health")) ? client : nil
    }

    /// Starts a program in its own session so it outlives the terminal that launched it.
    static func launchDetached(_ exe: String, arguments: [String], log: String) throws {
        try FileManager.default.createDirectory(atPath: (log as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr); defer { posix_spawnattr_destroy(&attr) }
        var all = sigset_t(), none = sigset_t(); sigfillset(&all); sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attr, &all); posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var fa: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fa); defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 1, log, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&fa, 1, 2)
        let argv = ([exe] + arguments).map { strdup($0) } + [nil]
        let envp = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, exe, &fa, &attr, argv, envp)
        guard rc == 0 else { throw SupervisorError.spawnFailed("ghoststated", rc) }
    }

    // MARK: - calls

    func call<T: Decodable>(_ path: String, method: String = "GET", body: JSONValue? = nil, timeout: Double = 15, as: T.Type) async throws -> T {
        let url = URL(string: baseURL.absoluteString + path)!
        let resp = try await HTTPClient.request(url, method: method, json: body, headers: ["Authorization": "Bearer \(token)"], timeout: timeout)
        guard (200..<300).contains(resp.status) else {
            throw GhostClientError.api(status: resp.status, message: resp.json?["error"]?.stringValue ?? "HTTP \(resp.status)")
        }
        return try GhostJSON.decoder().decode(T.self, from: resp.body)
    }

    private struct ModelsBody: Decodable { var models: [ModelRecord] }
    private struct LogBody: Decodable { var log: String }
    private struct BenchBody: Decodable { var benchmarks: [BenchmarkResult] }

    public func state() async throws -> ServiceState { try await call("/state", as: ServiceState.self) }
    public func models(refresh: Bool = false) async throws -> [ModelRecord] {
        try await call(refresh ? "/models?refresh=1" : "/models", timeout: 120, as: ModelsBody.self).models
    }
    public func benchmarks() async throws -> [BenchmarkResult] { try await call("/benchmarks", as: BenchBody.self).benchmarks }
    public func library() async throws -> LibrarySummary { try await call("/library", timeout: 120, as: LibrarySummary.self) }

    /// Moves a model to the Trash. `confirmName` must be the model's exact name.
    public func trash(modelID: String, confirmName: String) async throws -> TrashResult {
        try await call("/models/\(modelID)/trash", method: "POST", body: ["confirm_name": .string(confirmName)],
                       timeout: 120, as: TrashResult.self)
    }

    public func start(engineID: String, modelID: String, options: LaunchOptions = LaunchOptions()) async throws -> JobRecord {
        let opts = try JSONValue.from(options)
        return try await call("/engines/\(engineID)/start", method: "POST", body: ["model_id": .string(modelID), "options": opts], as: JobRecord.self)
    }
    public func stop(engineID: String) async throws -> JobRecord {
        try await call("/engines/\(engineID)/stop", method: "POST", as: JobRecord.self)
    }
    private struct HubModels: Decodable { var models: [HubModel] }
    private struct HubChoices: Decodable { var variants: [HubChoice] }
    /// Searches GGUF repositories; an empty query lists them all in `sort` order.
    public func hubSearch(_ query: String, sort: HubSort = .downloads, limit: Int = 30, anyFormat: Bool = false, mlx: Bool = false, muse: Bool = false, mflux: Bool = false, task: String? = nil) async throws -> [HubModel] {
        let q = (query.isEmpty ? "*" : query).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? query
        return try await call("/hub/search?q=\(q)&sort=\(sort.rawValue)&limit=\(limit)\(anyFormat ? "&all=1" : "")\(mlx ? "&format=mlx" : mflux ? "&format=mflux" : muse ? "&format=muse" : "")\(task.map { "&task=" + $0 } ?? "")",
                              timeout: 30, as: HubModels.self).models
    }
    private struct HubFiles: Decodable { var files: [HubFile] }
    /// Every file in a repository, with sizes.
    public func hubFiles(repo: String) async throws -> [HubFile] {
        try await call("/hub/files?repo=\(repo)", timeout: 30, as: HubFiles.self).files
    }
    private struct HubSizes: Decodable { var sizes: [String: HubSize] }
    /// What the downloads of up to 50 repositories take; any that could not be read are left out.
    public func hubSizes(repos: [String]) async throws -> [String: HubSize] {
        try await call("/hub/sizes?repos=\(repos.joined(separator: ","))", timeout: 60, as: HubSizes.self).sizes
    }
    /// Copies of a repository that Ghost State can run.
    public func hubCopies(repo: String) async throws -> [HubModel] {
        try await call("/hub/copies?repo=\(repo)", timeout: 40, as: HubModels.self).models
    }
    /// The models `user` has liked, with facts for the newest `limit` that match `query`.
    public func hubLikes(user: String, query: String = "", limit: Int = 100, refresh: Bool = false) async throws -> HubLikes {
        let q = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return try await call("/hub/likes?user=\(user)&q=\(q)&limit=\(limit)\(refresh ? "&refresh=1" : "")", timeout: 90, as: HubLikes.self)
    }
    public func hubModel(repo: String) async throws -> HubModel {
        try await call("/hub/model?repo=\(repo)", timeout: 30, as: HubModel.self)
    }
    private struct Readme: Decodable { var summary: String }
    public func hubReadme(repo: String) async throws -> String {
        try await call("/hub/readme?repo=\(repo)", timeout: 30, as: Readme.self).summary
    }
    /// Cancels a running job, such as a download (what was downloaded is kept and resumed next time).
    public func cancel(jobID: String) async throws {
        _ = try await call("/jobs/\(jobID)/cancel", method: "POST", as: JSONValue.self)
    }
    /// Downloads named files of a repository (an app recipe's checkpoint) through the same queue.
    public func hubDownload(repo: String, files: [String], startWhenDone: Bool = false) async throws -> JobRecord {
        try await call("/hub/download", method: "POST", body: ["repo": .string(repo), "files": .array(files.map { .string($0) }),
                                                              "start_when_done": .bool(startWhenDone)], timeout: 60, as: JobRecord.self)
    }
    private struct Versions: Decodable { var versions: [EngineVersion] }
    /// Engines' installed and latest versions (checked at most every 6 hours unless `refresh`).
    public func engineVersions(refresh: Bool = false) async throws -> [EngineVersion] {
        try await call("/engines/versions\(refresh ? "?refresh=1" : "")", timeout: 120, as: Versions.self).versions
    }
    public func updateEngine(_ id: String) async throws -> JobRecord {
        try await call("/engines/\(id)/update", method: "POST", as: JobRecord.self)
    }
    public func pauseDownload(_ id: String) async throws {
        _ = try await call("/downloads/\(id)/pause", method: "POST", as: JSONValue.self)
    }
    public func resumeDownload(_ id: String) async throws {
        _ = try await call("/downloads/\(id)/resume", method: "POST", as: JSONValue.self)
    }
    /// Moves a waiting download to `position` (0 is next; it never jumps ahead of the one downloading now).
    public func moveDownload(_ id: String, to position: Int) async throws {
        _ = try await call("/downloads/\(id)/move", method: "POST", body: ["position": .number(Double(position))], as: JSONValue.self)
    }
    /// `check: false` answers at once, without reading the files' headers to see whether anything can run them.
    public func hubVariants(repo: String, check: Bool = true) async throws -> [HubChoice] {
        try await call("/hub/variants?repo=\(repo)\(check ? "" : "&check=0")", timeout: check ? 60 : 30, as: HubChoices.self).variants
    }
    public func hubDownload(repo: String, variant: String, startWhenDone: Bool = false) async throws -> JobRecord {
        try await call("/hub/download", method: "POST", body: ["repo": .string(repo), "variant": .string(variant),
                                                              "start_when_done": .bool(startWhenDone)], timeout: 60, as: JobRecord.self)
    }

    private struct HistoryBody: Decodable { var samples: [HistorySample] }
    public func history(hours: Double = 1, points: Int = 300) async throws -> [HistorySample] {
        try await call("/history?hours=\(hours)&points=\(points)", as: HistoryBody.self).samples
    }
    /// The engine and context `modelID` starts with when nobody says: the same as the app and the router.
    public func launchDefaults(modelID: String) async throws -> LaunchDefaults {
        try await call("/models/\(modelID)/launch", as: LaunchDefaults.self)
    }
    public func settings() async throws -> GhostSettings { try await call("/settings", as: GhostSettings.self) }

    private struct DuplicatesBody: Decodable { var groups: [DuplicateGroup] }
    public func duplicates() async throws -> [DuplicateGroup] { try await call("/duplicates", timeout: 120, as: DuplicatesBody.self).groups }
    private struct MeasurementsBody: Decodable { var measurements: [MemoryMeasurement] }
    public func measurements() async throws -> [MemoryMeasurement] { try await call("/measurements", as: MeasurementsBody.self).measurements }

    private struct ActivityBody: Decodable { var jobs: [JobRecord] }
    /// Activity for the last `days` (stored for 30 days), newest first.
    public func activity(days: Double = 30) async throws -> [JobRecord] {
        try await call("/activity?days=\(days)", as: ActivityBody.self).jobs
    }
    private struct RequestsBody: Decodable { var requests: [RequestRecord] }
    public func requests(hours: Double = 24) async throws -> [RequestRecord] {
        try await call("/requests?hours=\(hours)", as: RequestsBody.self).requests
    }
    /// Only requests newer than `after`, newest first.
    public func requests(after: Date) async throws -> [RequestRecord] {
        try await call("/requests?after=\(after.timeIntervalSince1970)", as: RequestsBody.self).requests
    }
    /// Tokens generated, bucketed, filtered to some models and tools (nil: all).
    public func usage(hours: Double, buckets: Int, models: Set<String>? = nil, tools: Set<String>? = nil, since: Date? = nil, until: Date? = nil) async throws -> UsageReport {
        func list(_ s: Set<String>) -> String {
            s.sorted().map { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0 }.joined(separator: ",")
        }
        var path = "/usage?hours=\(hours)&buckets=\(buckets)"
        if let models { path += "&models=" + list(models) }
        if let tools { path += "&tools=" + list(tools) }
        if let since { path += "&since=\(since.timeIntervalSince1970)" }
        if let until { path += "&until=\(until.timeIntervalSince1970)" }
        return try await call(path, as: UsageReport.self)
    }
    public func update(_ settings: GhostSettings) async throws -> GhostSettings {
        try await call("/settings", method: "PUT", body: try JSONValue.from(settings), as: GhostSettings.self)
    }

    /// Joins a model's separate parts into one GGUF file (runs as a job with progress).
    public func join(modelID: String) async throws -> JobRecord {
        try await call("/models/\(modelID)/join", method: "POST", as: JobRecord.self)
    }

    /// Installs a missing engine with its Homebrew or uv recipe (runs as a job).
    /// Engines the person added: save (new without an id), forget, and try with a model.
    public func saveEngine(_ e: CustomEngine) async throws -> CustomEngine {
        try await call("/custom-engines", method: "POST", body: ["engine": try JSONValue.from(e)], timeout: 60, as: CustomEngine.self)
    }
    public func removeEngine(_ id: String) async throws { _ = try await call("/custom-engines/\(id)/remove", method: "POST", timeout: 60, as: JSONValue.self) }
    public func testEngine(_ e: CustomEngine, modelID: String) async throws -> EngineTest {
        try await call("/custom-engines/test", method: "POST", body: ["engine": try JSONValue.from(e), "model_id": .string(modelID)], timeout: 60, as: EngineTest.self)
    }
    /// A GitHub project's files for this Mac; and fetching one, which describes the engine.
    public func findEngine(_ link: String) async throws -> EngineLink {
        try await call("/custom-engines/find?link=" + (link.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""), timeout: 40, as: EngineLink.self)
    }
    public func fetchEngine(_ link: String, file: String) async throws -> CustomEngine {
        var job = try await call("/custom-engines/fetch", method: "POST", body: ["link": .string(link), "file": .string(file)], timeout: 40, as: JobRecord.self)
        while job.status == .running { try await Task.sleep(nanoseconds: 300_000_000); job = try await self.job(job.id) }
        guard job.status == .done, let r = job.result else { throw EngineError.requestFailed(job.error ?? "The download failed.") }
        return try GhostJSON.decoder().decode(CustomEngine.self, from: GhostJSON.encoder().encode(r))
    }
    public func engineTest() async throws -> EngineTest { try await call("/custom-engines/test", as: EngineTest.self) }
    public func stopEngineTest() async throws { _ = try await call("/custom-engines/test/stop", method: "POST", timeout: 30, as: JSONValue.self) }
    public func install(engineID: String) async throws -> JobRecord {
        try await call("/engines/\(engineID)/install", method: "POST", as: JobRecord.self)
    }
    public func benchmark(engineID: String) async throws -> JobRecord {
        try await call("/engines/\(engineID)/benchmark", method: "POST", as: JobRecord.self)
    }
    /// The job, waiting for it to finish when `wait` is true.
    public func job(_ id: String, wait: Bool = false) async throws -> JobRecord {
        try await call("/jobs/\(id)" + (wait ? "?wait=1" : ""), timeout: wait ? 1200 : 15, as: JobRecord.self)
    }
    public func logs(engineID: String, lines: Int = 200) async throws -> String {
        try await call("/engines/\(engineID)/logs?lines=\(lines)", as: LogBody.self).log
    }

    /// Live state from the helper: one value straight away, then one every couple of seconds.
    /// The stream ends (with an error) when the helper goes away; callers reconnect.
    public func events() -> AsyncThrowingStream<ServiceState, Error> {
        let url = URL(string: baseURL.absoluteString + "/events")!
        let token = self.token
        return AsyncThrowingStream { continuation in
            let task = Task {
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 30          // no event for 30 s means the helper is stuck
                config.timeoutIntervalForResource = 7 * 86_400
                config.connectionProxyDictionary = [:]
                let session = URLSession(configuration: config)
                defer { session.invalidateAndCancel() }
                do {
                    let (bytes, resp) = try await session.bytes(for: req)
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else { throw GhostClientError.api(status: status, message: "Live updates refused (HTTP \(status))") }
                    let decoder = GhostJSON.decoder()
                    var data = ""
                    for try await line in bytes.lines {
                        if line.hasPrefix("data: ") {
                            data += line.dropFirst(6)
                            // The helper sends each event as one data line; decode as soon as it is complete.
                            if let state = try? decoder.decode(ServiceState.self, from: Data(data.utf8)) {
                                continuation.yield(state); data = ""
                            }
                        } else if line.isEmpty {
                            data = ""
                        }
                    }
                    continuation.finish(throwing: GhostClientError.helperNotRunning("The connection closed."))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
