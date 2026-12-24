import Foundation
import SQLite3

/// One point of history: the Mac's memory and what the running engine was doing.
public struct HistorySample: Codable, Sendable, Hashable {
    public var time: Date
    public var availableBytes: UInt64
    public var swapUsedBytes: UInt64
    public var compressedBytes: UInt64
    /// 1 normal, 2 warning, 4 critical (the kernel's levels).
    public var pressure: Int
    /// Memory of the running engine, if any.
    public var engineBytes: UInt64?
    /// Generation speed over the last interval, when the engine reports it.
    public var tokensPerSecond: Double?
    public var engineID: String?
    /// macOS's own share: wired memory no app or model holds. Nil in samples from before it was recorded.
    public var macOSBytes: UInt64?

    enum CodingKeys: String, CodingKey {
        case time, availableBytes, swapUsedBytes, compressedBytes, pressure, engineBytes, tokensPerSecond, engineID = "engineId", macOSBytes = "macosBytes"
    }

    public init(time: Date, availableBytes: UInt64, swapUsedBytes: UInt64, compressedBytes: UInt64, pressure: Int,
                engineBytes: UInt64? = nil, tokensPerSecond: Double? = nil, engineID: String? = nil, macOSBytes: UInt64? = nil) {
        self.time = time; self.availableBytes = availableBytes; self.swapUsedBytes = swapUsedBytes
        self.compressedBytes = compressedBytes; self.pressure = pressure; self.engineBytes = engineBytes
        self.tokensPerSecond = tokensPerSecond; self.engineID = engineID; self.macOSBytes = macOSBytes
    }
}

public enum HistoryError: Error, LocalizedError {
    case sqlite(String)
    /// Another connection held a lock: worth trying again with a fresh connection.
    case busy(String)
    public var errorDescription: String? { if case .sqlite(let m) = self { return "History database: \(m)" }; return nil }
}

/// Memory and speed history in a small SQLite database (built into macOS). Samples older than
/// `keepDays` are deleted; long ranges are averaged down to a fixed number of points.
public actor HistoryStore {
    // Only touched from the actor (and deinit, when nothing else can reach it).
    nonisolated(unsafe) private var db: OpaquePointer?
    public let keepDays: Double

    public init(path: URL, keepDays: Double = 7) throws {
        self.keepDays = keepDays
        // While one helper replaces another, or after one was killed and its log is being recovered,
        // the database is briefly locked. A connection that hits that lock during setup can stay stuck,
        // so each try opens a fresh one. Giving up at once used to leave the helper with no history at
        // all (no Activity chart, no request list, no memory history) until it restarted.
        let deadline = Date().addingTimeInterval(15)
        while true {
            do {
                db = try Self.open(path)
                break
            } catch HistoryError.busy(let message) {
                if Date() >= deadline { throw HistoryError.sqlite(message) }
                usleep(250_000)
            }
        }
    }

    private static let setup: [String] = ["PRAGMA journal_mode=WAL", "PRAGMA synchronous=NORMAL",
                    """
                    CREATE TABLE IF NOT EXISTS samples (
                      t REAL NOT NULL, available INTEGER NOT NULL, swap_used INTEGER NOT NULL,
                      compressed INTEGER NOT NULL, pressure INTEGER NOT NULL,
                      engine TEXT, engine_bytes INTEGER, tps REAL)
                    """,
                    "CREATE INDEX IF NOT EXISTS samples_t ON samples(t)",
                    """
                    CREATE TABLE IF NOT EXISTS activity (
                      id TEXT PRIMARY KEY, t REAL NOT NULL, finished REAL, kind TEXT NOT NULL, label TEXT NOT NULL,
                      status TEXT NOT NULL, error TEXT, result TEXT)
                    """,
                    "CREATE INDEX IF NOT EXISTS activity_t ON activity(t)",
                    """
                    CREATE TABLE IF NOT EXISTS requests (
                      t REAL NOT NULL, model TEXT NOT NULL, engine TEXT NOT NULL, tool TEXT NOT NULL, api TEXT NOT NULL,
                      prompt_tokens INTEGER, completion_tokens INTEGER, seconds REAL NOT NULL, ttft REAL, status INTEGER NOT NULL)
                    """,
                    "CREATE INDEX IF NOT EXISTS requests_t ON requests(t)"]

    /// Opens the database and makes sure its tables exist. Throws `busy` when another connection holds a lock.
    private static func open(_ path: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close(handle)
            throw HistoryError.sqlite(msg)
        }
        sqlite3_busy_timeout(handle, 2_000)
        for sql in setup {
            let rc = sqlite3_exec(handle, sql, nil, nil, nil)
            guard rc == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(handle))
                sqlite3_close(handle)
                if rc & 0xFF == SQLITE_BUSY || rc & 0xFF == SQLITE_LOCKED { throw HistoryError.busy(msg) }
                throw HistoryError.sqlite(msg)
            }
        }
        // Added later: why a request was refused. Fails harmlessly when the column is already there.
        sqlite3_exec(handle, "ALTER TABLE requests ADD COLUMN error TEXT", nil, nil, nil)
        sqlite3_exec(handle, "ALTER TABLE samples ADD COLUMN macos INTEGER", nil, nil, nil)   // and macOS's own share of memory
        return handle
    }

    deinit { sqlite3_close(db) }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    public func record(_ s: HistorySample) throws {
        let stmt = try prepare("INSERT INTO samples (t, available, swap_used, compressed, pressure, engine, engine_bytes, tps, macos) VALUES (?,?,?,?,?,?,?,?,?)")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, s.time.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 2, Int64(clamping: s.availableBytes))
        sqlite3_bind_int64(stmt, 3, Int64(clamping: s.swapUsedBytes))
        sqlite3_bind_int64(stmt, 4, Int64(clamping: s.compressedBytes))
        sqlite3_bind_int(stmt, 5, Int32(s.pressure))
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        if let e = s.engineID { sqlite3_bind_text(stmt, 6, e, -1, transient) } else { sqlite3_bind_null(stmt, 6) }
        if let b = s.engineBytes { sqlite3_bind_int64(stmt, 7, Int64(clamping: b)) } else { sqlite3_bind_null(stmt, 7) }
        if let t = s.tokensPerSecond { sqlite3_bind_double(stmt, 8, t) } else { sqlite3_bind_null(stmt, 8) }
        if let m = s.macOSBytes { sqlite3_bind_int64(stmt, 9, Int64(clamping: m)) } else { sqlite3_bind_null(stmt, 9) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw HistoryError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    /// Deletes samples older than `keepDays`, and activity and requests older than `activityDays`.
    public func prune(now: Date = Date(), activityDays: Double = 30) throws {
        for (sql, days) in [("DELETE FROM samples WHERE t < ?", keepDays), ("DELETE FROM activity WHERE t < ?", activityDays),
                            ("DELETE FROM requests WHERE t < ?", activityDays)] {
            let stmt = try prepare(sql)
            sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970 - days * 86_400)
            _ = sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }

    // MARK: activity

    private func bindText(_ stmt: OpaquePointer, _ i: Int32, _ s: String?) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        if let s { sqlite3_bind_text(stmt, i, s, -1, transient) } else { sqlite3_bind_null(stmt, i) }
    }
    private func text(_ stmt: OpaquePointer, _ i: Int32) -> String? {
        sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_text(stmt, i).map { String(cString: $0) }
    }

    /// Stores a finished job (start, stop, download…) so Activity survives restarts.
    public func record(job: JobRecord) throws {
        let stmt = try prepare("INSERT OR REPLACE INTO activity VALUES (?,?,?,?,?,?,?,?)")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, job.id)
        sqlite3_bind_double(stmt, 2, job.started.timeIntervalSince1970)
        if let f = job.finished { sqlite3_bind_double(stmt, 3, f.timeIntervalSince1970) } else { sqlite3_bind_null(stmt, 3) }
        bindText(stmt, 4, job.kind); bindText(stmt, 5, job.label); bindText(stmt, 6, job.status.rawValue); bindText(stmt, 7, job.error)
        bindText(stmt, 8, job.result.flatMap { try? String(decoding: GhostJSON.compactEncoder().encode($0), as: UTF8.self) })
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw HistoryError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    /// Stored jobs since `since`, newest first.
    public func jobs(since: Date, limit: Int = 500) throws -> [JobRecord] {
        let stmt = try prepare("SELECT id, t, finished, kind, label, status, error, result FROM activity WHERE t >= ? ORDER BY t DESC LIMIT ?")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 2, Int32(limit))
        var out: [JobRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let result = text(stmt, 7).flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
            out.append(JobRecord(id: text(stmt, 0) ?? "", kind: text(stmt, 3) ?? "", label: text(stmt, 4) ?? "", group: nil,
                                 status: JobStatus(rawValue: text(stmt, 5) ?? "done") ?? .done,
                                 started: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                                 finished: sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                                 result: result, error: text(stmt, 6)))
        }
        return out
    }

    // MARK: requests

    public func record(request r: RequestRecord) throws {
        let stmt = try prepare("INSERT INTO requests (t, model, engine, tool, api, prompt_tokens, completion_tokens, seconds, ttft, status, error) VALUES (?,?,?,?,?,?,?,?,?,?,?)")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, r.time.timeIntervalSince1970)
        bindText(stmt, 2, r.model); bindText(stmt, 3, r.engine); bindText(stmt, 4, r.tool); bindText(stmt, 5, r.api)
        if let p = r.promptTokens { sqlite3_bind_int64(stmt, 6, Int64(p)) } else { sqlite3_bind_null(stmt, 6) }
        if let c = r.completionTokens { sqlite3_bind_int64(stmt, 7, Int64(c)) } else { sqlite3_bind_null(stmt, 7) }
        sqlite3_bind_double(stmt, 8, r.seconds)
        if let f = r.timeToFirstToken { sqlite3_bind_double(stmt, 9, f) } else { sqlite3_bind_null(stmt, 9) }
        sqlite3_bind_int(stmt, 10, Int32(r.status))
        if let e = r.error { bindText(stmt, 11, e) } else { sqlite3_bind_null(stmt, 11) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw HistoryError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    public func requests(since: Date, limit: Int = 5000) throws -> [RequestRecord] {
        let stmt = try prepare("SELECT t, model, engine, tool, api, prompt_tokens, completion_tokens, seconds, ttft, status, error FROM requests WHERE t >= ? ORDER BY t DESC LIMIT ?")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 2, Int32(limit))
        var out: [RequestRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            func optInt(_ i: Int32) -> Int? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, i)) }
            out.append(RequestRecord(time: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)), model: text(stmt, 1) ?? "",
                                     engine: text(stmt, 2) ?? "", tool: text(stmt, 3) ?? "", api: text(stmt, 4) ?? "",
                                     promptTokens: optInt(5), completionTokens: optInt(6), seconds: sqlite3_column_double(stmt, 7),
                                     timeToFirstToken: sqlite3_column_type(stmt, 8) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 8),
                                     status: Int(sqlite3_column_int(stmt, 9)), error: text(stmt, 10)))
        }
        return out
    }

    /// When each model last answered a request.
    public func lastUsed() throws -> [String: Date] {
        // Answered requests only: one refused for a model that would not start is not a use of it.
        let stmt = try prepare("SELECT model, MAX(t) FROM requests WHERE status = 200 GROUP BY model")
        defer { sqlite3_finalize(stmt) }
        var out: [String: Date] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW { if let m = text(stmt, 0) { out[m] = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)) } }
        return out
    }

    /// Samples since `since`, averaged into at most `points` buckets. In each bucket memory is
    /// averaged, swap and pressure take their worst value, and speed its average while generating.
    public func samples(since: Date, until: Date = Date(), points: Int = 300) throws -> [HistorySample] {
        let span = max(1, until.timeIntervalSince(since))
        let bucket = max(1, span / Double(max(points, 1)))
        let stmt = try prepare("""
            SELECT CAST(t / ?1 AS INTEGER) AS b, AVG(t), AVG(available), MAX(swap_used), AVG(compressed), MAX(pressure),
                   AVG(engine_bytes), AVG(tps), MAX(engine), AVG(macos)
            FROM samples WHERE t >= ?2 AND t <= ?3 GROUP BY b ORDER BY b
            """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, bucket)
        sqlite3_bind_double(stmt, 2, since.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 3, until.timeIntervalSince1970)
        var out: [HistorySample] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            func optDouble(_ i: Int32) -> Double? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, i) }
            out.append(HistorySample(
                time: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                availableBytes: UInt64(max(0, sqlite3_column_double(stmt, 2))),
                swapUsedBytes: UInt64(max(0, sqlite3_column_int64(stmt, 3))),
                compressedBytes: UInt64(max(0, sqlite3_column_double(stmt, 4))),
                pressure: Int(sqlite3_column_int(stmt, 5)),
                engineBytes: optDouble(6).map { UInt64(max(0, $0)) },
                tokensPerSecond: optDouble(7),
                engineID: sqlite3_column_text(stmt, 8).map { String(cString: $0) },
                macOSBytes: optDouble(9).map { UInt64(max(0, $0)) }))
        }
        return out
    }

    public func count() throws -> Int {
        let stmt = try prepare("SELECT COUNT(*) FROM samples")
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }
}
