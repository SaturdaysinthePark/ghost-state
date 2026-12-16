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

    enum CodingKeys: String, CodingKey {
        case time, availableBytes, swapUsedBytes, compressedBytes, pressure, engineBytes, tokensPerSecond, engineID = "engineId"
    }

    public init(time: Date, availableBytes: UInt64, swapUsedBytes: UInt64, compressedBytes: UInt64, pressure: Int,
                engineBytes: UInt64? = nil, tokensPerSecond: Double? = nil, engineID: String? = nil) {
        self.time = time; self.availableBytes = availableBytes; self.swapUsedBytes = swapUsedBytes
        self.compressedBytes = compressedBytes; self.pressure = pressure; self.engineBytes = engineBytes
        self.tokensPerSecond = tokensPerSecond; self.engineID = engineID
    }
}

public enum HistoryError: Error, LocalizedError {
    case sqlite(String)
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
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close(handle)
            throw HistoryError.sqlite(msg)
        }
        db = handle
        // WAL keeps writes cheap and never blocks readers; a crash loses at most the last sample.
        for sql in ["PRAGMA journal_mode=WAL", "PRAGMA synchronous=NORMAL",
                    """
                    CREATE TABLE IF NOT EXISTS samples (
                      t REAL NOT NULL, available INTEGER NOT NULL, swap_used INTEGER NOT NULL,
                      compressed INTEGER NOT NULL, pressure INTEGER NOT NULL,
                      engine TEXT, engine_bytes INTEGER, tps REAL)
                    """,
                    "CREATE INDEX IF NOT EXISTS samples_t ON samples(t)"] {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(handle))
                sqlite3_close(handle)
                throw HistoryError.sqlite(msg)
            }
        }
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
        let stmt = try prepare("INSERT INTO samples VALUES (?,?,?,?,?,?,?,?)")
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
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw HistoryError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    /// Deletes samples older than `keepDays`.
    public func prune(now: Date = Date()) throws {
        let stmt = try prepare("DELETE FROM samples WHERE t < ?")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970 - keepDays * 86_400)
        _ = sqlite3_step(stmt)
    }

    /// Samples since `since`, averaged into at most `points` buckets. In each bucket memory is
    /// averaged, swap and pressure take their worst value, and speed its average while generating.
    public func samples(since: Date, until: Date = Date(), points: Int = 300) throws -> [HistorySample] {
        let span = max(1, until.timeIntervalSince(since))
        let bucket = max(1, span / Double(max(points, 1)))
        let stmt = try prepare("""
            SELECT CAST(t / ?1 AS INTEGER) AS b, AVG(t), AVG(available), MAX(swap_used), AVG(compressed), MAX(pressure),
                   AVG(engine_bytes), AVG(tps), MAX(engine)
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
                engineID: sqlite3_column_text(stmt, 8).map { String(cString: $0) }))
        }
        return out
    }

    public func count() throws -> Int {
        let stmt = try prepare("SELECT COUNT(*) FROM samples")
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }
}
