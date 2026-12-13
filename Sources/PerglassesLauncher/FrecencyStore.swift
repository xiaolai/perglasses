import Foundation
import PerglassesCore

/// SQLite exponential-decay frecency store for launcher items (apps, settings panes, workflows, commands, snippets, files).
///
/// Tracks BOTH:
/// - **Global item frecency** (`frecency` table): 14-day half-life tie-breaker and baseline boost.
/// - **Query-scoped affinity** (`query_affinity` table): `(normalized_query -> item_id)` counts with 14-day half-life
///   so selecting `Slack` for `"s"` immediately promotes `Slack` to #1 for `"s"` without displacing `Safari` for `"sa"`,
///   and multilingual/folded queries like `"wx"` learn affinity for `微信` (`WeChat`).
public final class FrecencyStore: @unchecked Sendable {
    private struct Entry {
        var count: Int64
        var lastUsed: Double
    }

    private let db: Database
    private let lock = NSLock()
    private var cache: [String: Entry] = [:]
    private var queryAffinityByItem: [String: [String: Entry]] = [:]

    private static let halfLifeSeconds: Double = 14.0 * 86_400.0
    private static let maxStoredQueryLength = 24
    private static let maxPrefixAffinityContribution: Double = 0.75

    public init(directory: URL, file: String = "frecency.sqlite") throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        db = try Database(path: directory.appendingPathComponent(file).path)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS frecency (
                item_id TEXT PRIMARY KEY,
                count INTEGER NOT NULL DEFAULT 1,
                last_used REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS query_affinity (
                query_prefix TEXT NOT NULL,
                item_id TEXT NOT NULL,
                count INTEGER NOT NULL DEFAULT 1,
                last_used REAL NOT NULL,
                PRIMARY KEY (query_prefix, item_id)
            );
            CREATE INDEX IF NOT EXISTS idx_query_affinity_item ON query_affinity(item_id);
            """)
        try reloadCache()
    }

    private func reloadCache() throws {
        var loadedGlobal: [String: Entry] = [:]
        try db.query("SELECT item_id, count, last_used FROM frecency") { row in
            if let id = row.text(0) {
                loadedGlobal[id] = Entry(count: row.int(1), lastUsed: row.double(2))
            }
        }
        var loadedQuery: [String: [String: Entry]] = [:]
        try db.query("SELECT query_prefix, item_id, count, last_used FROM query_affinity") { row in
            if let prefix = row.text(0), let id = row.text(1) {
                loadedQuery[id, default: [:]][prefix] = Entry(count: row.int(2), lastUsed: row.double(3))
            }
        }
        cache = loadedGlobal
        queryAffinityByItem = loadedQuery
    }

    /// Normalizes a raw user query using G1 multilingual folding (case, diacritics, Traditional→Simplified, Kana)
    /// and collapsed single-space whitespace, capped at `maxStoredQueryLength` characters.
    public static func normalizeQuery(_ rawQuery: String) -> String {
        let folded = MultilingualSearchNormalizer.fold(rawQuery)
        let collapsed = folded
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }
        if collapsed.count <= maxStoredQueryLength {
            return collapsed
        }
        return String(collapsed.prefix(maxStoredQueryLength))
    }

    /// Records a launch/selection of `itemID` (optionally scoped to `query`) at `now` (seconds since 1970).
    public func recordUse(of itemID: String, query: String? = nil, at now: Double = Date().timeIntervalSince1970) {
        let normalizedQuery = query.map(Self.normalizeQuery) ?? ""
        lock.withLock {
            let nextGlobal = (cache[itemID]?.count ?? 0) + 1
            cache[itemID] = Entry(count: nextGlobal, lastUsed: now)
            try? db.run("""
                INSERT INTO frecency (item_id, count, last_used) VALUES (?, 1, ?)
                ON CONFLICT(item_id) DO UPDATE SET count = count + 1, last_used = excluded.last_used
                """, [.text(itemID), .double(now)])

            if !normalizedQuery.isEmpty {
                let nextQueryCount = (queryAffinityByItem[itemID]?[normalizedQuery]?.count ?? 0) + 1
                queryAffinityByItem[itemID, default: [:]][normalizedQuery] = Entry(count: nextQueryCount, lastUsed: now)
                try? db.run("""
                    INSERT INTO query_affinity (query_prefix, item_id, count, last_used) VALUES (?, ?, 1, ?)
                    ON CONFLICT(query_prefix, item_id) DO UPDATE SET count = count + 1, last_used = excluded.last_used
                    """, [.text(normalizedQuery), .text(itemID), .double(now)])
            }
        }
    }

    /// Returns the decayed global frecency score for `itemID` in O(1) from the in-memory cache.
    public func score(for itemID: String, now: Double = Date().timeIntervalSince1970) -> Double {
        lock.withLock {
            guard let entry = cache[itemID] else { return 0 }
            return Self.decayed(entry, now: now)
        }
    }

    /// Returns the decayed query-scoped affinity score for `(itemID, query)`:
    /// - Exact normalized query match gets full weight (`1.0`).
    /// - Shorter prefix of a previously learned query (e.g. learned `"sa"` → now querying `"s"`) gets a capped gentle hint (`0.25`, capped at `0.75`) so it never overrides an explicit exact pick on `"s"`.
    /// - Extension of a previously learned multi-char query (e.g. learned `"sa"` → now querying `"saf"`) gets `0.5` weight (capped at `0.75`).
    public func queryAffinityScore(
        for itemID: String,
        query: String,
        now: Double = Date().timeIntervalSince1970
    ) -> Double {
        let norm = Self.normalizeQuery(query)
        guard !norm.isEmpty else { return 0 }
        return lock.withLock {
            let parts = Self.affinityBreakdownLocked(for: itemID, normalizedQuery: norm, now: now, table: queryAffinityByItem)
            return parts.exact + parts.prefix
        }
    }

    /// Returns a blended frecency score weighting query-scoped affinity strongly above global frecency.
    public func score(
        for itemID: String,
        query: String,
        now: Double = Date().timeIntervalSince1970
    ) -> Double {
        let norm = Self.normalizeQuery(query)
        return lock.withLock {
            let global = cache[itemID].map { Self.decayed($0, now: now) } ?? 0
            guard !norm.isEmpty else { return global }
            let parts = Self.affinityBreakdownLocked(for: itemID, normalizedQuery: norm, now: now, table: queryAffinityByItem)
            return parts.exact * 10.0 + parts.prefix * 2.5 + global
        }
    }

    /// Bounded ranking boost for launcher items (apps, settings panes, workflows, commands, snippets, files).
    ///
    /// A single exact query-scoped pick (`+50`) immediately outranks a heavily used global item (`max +28` global,
    /// `max +9` prefix hint), while staying cleanly isolated to that query prefix.
    public func rankingBoost(
        for itemID: String,
        query: String,
        now: Double = Date().timeIntervalSince1970
    ) -> Double {
        let norm = Self.normalizeQuery(query)
        return lock.withLock {
            let global = cache[itemID].map { Self.decayed($0, now: now) } ?? 0
            let globalBoost = min(global * 6.0, 28.0)
            guard !norm.isEmpty else { return globalBoost }
            let parts = Self.affinityBreakdownLocked(for: itemID, normalizedQuery: norm, now: now, table: queryAffinityByItem)
            let exactBoost = min(parts.exact * 50.0, 120.0)
            let prefixBoost = min(parts.prefix * 12.0, 18.0)
            return exactBoost + prefixBoost + globalBoost
        }
    }

    private static func affinityBreakdownLocked(
        for itemID: String,
        normalizedQuery norm: String,
        now: Double,
        table: [String: [String: Entry]]
    ) -> (exact: Double, prefix: Double) {
        guard let entries = table[itemID], !entries.isEmpty else { return (0, 0) }
        var exact: Double = 0
        var prefix: Double = 0
        for (recorded, entry) in entries {
            let value = decayed(entry, now: now)
            if recorded == norm {
                exact += value
            } else if recorded.hasPrefix(norm) {
                // Typing a shorter prefix of a previously learned query (e.g. learned "sa" -> typing "s")
                prefix += value * 0.25
            } else if norm.hasPrefix(recorded), recorded.count >= 2 {
                // Continuing a previously learned 2+ char prefix (e.g. learned "sa" -> typing "saf")
                prefix += value * 0.5
            }
        }
        return (exact, min(prefix, maxPrefixAffinityContribution))
    }

    private static func decayed(_ entry: Entry, now: Double) -> Double {
        let age = max(0, now - entry.lastUsed)
        let decay = exp(-log(2.0) * age / halfLifeSeconds)
        return Double(entry.count) * decay
    }
}
