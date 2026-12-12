import Foundation
import PerglassesCore

/// Single-table SQLite exponential-decay frecency store for launcher items (apps, commands, snippets).
///
/// Score decays with a 14-day half-life: `count * exp(-ln(2) * ageDays / 14.0)`.
public final class FrecencyStore: @unchecked Sendable {
    private let db: Database
    private let lock = NSLock()
    private var cache: [String: (count: Int64, lastUsed: Double)] = [:]
    private static let halfLifeSeconds: Double = 14.0 * 86_400.0

    public init(directory: URL, file: String = "frecency.sqlite") throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        db = try Database(path: directory.appendingPathComponent(file).path)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS frecency (
                item_id TEXT PRIMARY KEY,
                count INTEGER NOT NULL DEFAULT 1,
                last_used REAL NOT NULL
            )
            """)
        try reloadCache()
    }

    private func reloadCache() throws {
        var loaded: [String: (Int64, Double)] = [:]
        try db.query("SELECT item_id, count, last_used FROM frecency") { row in
            if let id = row.text(0) {
                loaded[id] = (row.int(1), row.double(2))
            }
        }
        cache = loaded
    }

    /// Records a launch/selection of `itemID` at `now` (seconds since 1970).
    public func recordUse(of itemID: String, at now: Double = Date().timeIntervalSince1970) {
        lock.withLock {
            let nextCount = (cache[itemID]?.count ?? 0) + 1
            cache[itemID] = (nextCount, now)
            try? db.run("""
                INSERT INTO frecency (item_id, count, last_used) VALUES (?, 1, ?)
                ON CONFLICT(item_id) DO UPDATE SET count = count + 1, last_used = excluded.last_used
                """, [.text(itemID), .double(now)])
        }
    }

    /// Returns the decayed frecency score for `itemID` in O(1) from the in-memory cache.
    public func score(for itemID: String, now: Double = Date().timeIntervalSince1970) -> Double {
        lock.withLock {
            guard let entry = cache[itemID] else { return 0 }
            let age = max(0, now - entry.lastUsed)
            let decay = exp(-log(2.0) * age / Self.halfLifeSeconds)
            return Double(entry.count) * decay
        }
    }
}
