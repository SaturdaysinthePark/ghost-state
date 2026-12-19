import Foundation

public enum JobStatus: String, Codable, Sendable {
    case running, done, failed
}

/// A background operation (start, stop, benchmark, delete…) as reported to the UI.
public struct JobRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: String
    public var label: String
    public var group: String?
    public var status: JobStatus
    public var started: Date
    public var finished: Date?
    public var result: JSONValue?
    public var error: String?
    /// Fraction done (0…1) for long jobs that can tell, such as joining model files.
    public var progress: Double?
    /// True while the job waits its turn (a queued download).
    public var waiting: Bool?
    /// True for a download the person paused (it keeps its place and what has arrived).
    public var paused: Bool?
    /// A download's place in the queue, 0 being the one that runs next or now.
    public var position: Int?

    public init(id: String, kind: String, label: String, group: String?, status: JobStatus, started: Date,
                finished: Date?, result: JSONValue?, error: String?, progress: Double? = nil) {
        self.id = id; self.kind = kind; self.label = label; self.group = group; self.status = status
        self.started = started; self.finished = finished; self.result = result; self.error = error
        self.progress = progress
    }

    /// Why this job failed, when the failure was one the app can offer a fix for.
    public var failure: JobFailure? { status == .failed ? JobFailure(json: result) : nil }

    public func elapsed(now: Date = Date()) -> TimeInterval {
        (finished ?? now).timeIntervalSince(started)
    }
}

/// Why a job failed, with which engine and model, so the app can offer the fix without reading the message.
/// Stored in the failed job's `result` under "failure".
public struct JobFailure: Sendable, Hashable {
    public var reason: FailureReason
    public var engineID: String?
    public var modelID: String?
    public init(reason: FailureReason, engineID: String? = nil, modelID: String? = nil) {
        self.reason = reason; self.engineID = engineID; self.modelID = modelID
    }
    var json: JSONValue {
        // One-word keys: the app's snake-case decoder rewrites keys inside a job's result, and these must survive it.
        var o: [String: JSONValue] = ["reason": .string(reason.rawValue)]
        if let engineID { o["engine"] = .string(engineID) }
        if let modelID { o["model"] = .string(modelID) }
        return .object(["failure": .object(o)])
    }
    init?(json: JSONValue?) {
        guard let f = json?["failure"], let raw = f["reason"]?.stringValue, let reason = FailureReason(rawValue: raw) else { return nil }
        self.init(reason: reason, engineID: f["engine"]?.stringValue, modelID: f["model"]?.stringValue)
    }
}

/// An error that knows why it happened, so the failed job it ends can carry that (see `JobFailure`).
public protocol JobFailureCarrying: Error { var jobFailure: JobFailure? { get } }

/// Raised when a job's exclusive group already has a running job.
public struct JobGroupBusy: Error, LocalizedError, Sendable {
    public let group: String
    public var errorDescription: String? { "\(group) is busy" }
}

/// Runs jobs in the background and keeps a bounded history. Jobs that share a `group`
/// never run at the same time (for example, two engine starts).
public actor JobManager {
    private var records: [String: JobRecord] = [:]
    private var order: [String] = []
    private let keep: Int
    private var waiters: [String: [CheckedContinuation<JobRecord, Never>]] = [:]

    private var onFinish: (@Sendable (JobRecord) -> Void)?
    private var tasks: [String: Task<Void, Never>] = [:]

    public init(keep: Int = 20) { self.keep = keep }

    /// Called with each job as it finishes (the helper stores them so Activity outlives restarts).
    public func setOnFinish(_ f: @escaping @Sendable (JobRecord) -> Void) { onFinish = f }

    @discardableResult
    public func submit(kind: String, label: String, group: String? = nil,
                       _ operation: @escaping @Sendable () async throws -> JSONValue) throws -> JobRecord {
        try submit(kind: kind, label: label, group: group, reporting: { _ in try await operation() })
    }

    /// Like `submit`, but the operation gets a function to report its progress (0…1).
    @discardableResult
    public func submit(kind: String, label: String, group: String? = nil,
                       reporting operation: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> JSONValue) throws -> JobRecord {
        if let group, records.values.contains(where: { $0.group == group && $0.status == .running }) {
            throw JobGroupBusy(group: group)
        }
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
        let record = JobRecord(id: id, kind: kind, label: label, group: group, status: .running,
                               started: Date(), finished: nil, result: nil, error: nil)
        records[id] = record
        order.append(id)
        trim()
        let report: @Sendable (Double) -> Void = { [weak self] p in
            guard let manager = self else { return }
            Task { await manager.setProgress(id, p) }
        }
        tasks[id] = Task.detached { [weak self] in
            do {
                let value = try await operation(report)
                await self?.complete(id, value: value, error: nil)
            } catch {
                await self?.complete(id, value: nil, error: error)
            }
        }
        return record
    }

    public func get(_ id: String) -> JobRecord? { records[id] }

    /// The job running in `group`, if one is.
    public func running(group: String) -> JobRecord? {
        records.values.first { $0.group == group && $0.status == .running }
    }

    /// Returns once no job in `group` is running.
    public func waitForGroup(_ group: String) async {
        while let running = records.values.first(where: { $0.group == group && $0.status == .running }) {
            _ = await wait(for: running.id)
        }
    }

    /// Cancels a running job (its operation sees `Task.isCancelled`). Returns false if it is not running.
    @discardableResult
    public func cancel(_ id: String) -> Bool {
        guard records[id]?.status == .running, let t = tasks[id] else { return false }
        t.cancel()
        return true
    }

    public func setWaiting(_ id: String, _ w: Bool) {
        guard records[id]?.status == .running else { return }
        records[id]?.waiting = w ? true : nil
    }

    public func setQueue(_ id: String, position: Int?, paused: Bool) {
        guard records[id]?.status == .running else { return }
        records[id]?.position = position
        records[id]?.paused = paused ? true : nil
    }

    func setProgress(_ id: String, _ p: Double) {
        guard records[id]?.status == .running else { return }
        records[id]?.progress = min(1, max(0, p))
    }

    /// Newest first.
    public func snapshot() -> [JobRecord] {
        order.reversed().compactMap { records[$0] }
    }

    /// Returns when the job finishes (immediately if it already has).
    public func wait(for id: String) async -> JobRecord? {
        guard let r = records[id] else { return nil }
        if r.status != .running { return r }
        return await withCheckedContinuation { waiters[id, default: []].append($0) }
    }

    private func complete(_ id: String, value: JSONValue?, error: Error?) {
        guard var r = records[id] else { return }
        r.finished = Date()
        if let error {
            r.status = .failed
            r.error = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            if let f = (error as? JobFailureCarrying)?.jobFailure { r.result = f.json }
        } else if let value, value["ok"]?.boolValue == false {
            r.status = .failed
            r.result = value
            r.error = value["error"]?.stringValue ?? value["output"]?.stringValue ?? "failed"
        } else {
            r.status = .done
            r.result = value
        }
        r.waiting = nil; r.paused = nil; r.position = nil
        if error is CancellationError || (error as? HubError) == .cancelled { r.error = "Cancelled" }
        records[id] = r
        tasks[id] = nil
        onFinish?(r)
        for w in waiters.removeValue(forKey: id) ?? [] { w.resume(returning: r) }
        trim()
    }

    /// Drops the oldest finished jobs beyond `keep`; running jobs are never dropped.
    private func trim() {
        var excess = records.count - keep
        guard excess > 0 else { return }
        for id in order where excess > 0 {
            if records[id]?.status != .running {
                records[id] = nil
                excess -= 1
            }
        }
        order.removeAll { records[$0] == nil }
    }
}
