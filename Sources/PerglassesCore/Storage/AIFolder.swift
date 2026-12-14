import Foundation

/// A saved AI Folder (smart collection) stored in `IndexStore`, combining live search criteria and/or pinned file paths.
public struct AIFolder: Codable, Identifiable, Equatable, Hashable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Hashable, Sendable {
        /// Dynamically evaluates `query` + filters against the live index.
        case liveQuery = "live_query"
        /// Restricts results strictly to `pinnedPaths`.
        case pinned = "pinned"
        /// Combines pinned evidence paths with live query matches.
        case hybrid = "hybrid"
    }

    public let id: String
    public var name: String
    public var icon: String
    public var mode: Mode
    public var query: String
    public var filtersJSON: String
    public var pinnedPaths: [String]
    public var createdAt: Double
    public var updatedAt: Double

    public init(
        id: String = UUID().uuidString,
        name: String,
        icon: String = "sparkles.rectangle.stack",
        mode: Mode = .hybrid,
        query: String = "",
        filtersJSON: String = "{}",
        pinnedPaths: [String] = [],
        createdAt: Double = Date().timeIntervalSince1970,
        updatedAt: Double = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.icon = icon.isEmpty ? "sparkles.rectangle.stack" : icon
        self.mode = mode
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.filtersJSON = filtersJSON.isEmpty ? "{}" : filtersJSON
        self.pinnedPaths = Self.deduplicatedPaths(pinnedPaths)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Returns true if `path` is explicitly pinned inside this AI Folder (comparing standardized & real paths).
    public func containsPinnedPath(_ path: String) -> Bool {
        let std = (path as NSString).standardizingPath
        let real = FolderSelection.realPath(path)
        for pinned in pinnedPaths {
            if pinned == path || pinned == std || pinned == real { return true }
            if (pinned as NSString).standardizingPath == std { return true }
            if FolderSelection.realPath(pinned) == real { return true }
        }
        return false
    }

    /// Standardized + real-path set for fast O(1) membership checks during pre-ranking scope filtering.
    public var normalizedPinnedPathSet: Set<String> {
        var out = Set<String>()
        for pinned in pinnedPaths {
            out.insert(pinned)
            out.insert((pinned as NSString).standardizingPath)
            out.insert(FolderSelection.realPath(pinned))
        }
        return out
    }

    private static func deduplicatedPaths(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in paths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed).inserted {
                out.append(trimmed)
            }
        }
        return out
    }
}

public extension IndexStore {
    /// Creates or updates an AI Folder by `id` (or updates by case-insensitive name match when creating a duplicate name).
    @discardableResult
    func saveAIFolder(_ folder: AIFolder) throws -> AIFolder {
        let trimmedName = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw Database.Failure(message: "AI Folder name cannot be empty")
        }
        let now = Date().timeIntervalSince1970
        let existingByName = try aiFolder(named: trimmedName)
        let targetID = (existingByName != nil && existingByName?.id != folder.id) ? existingByName!.id : folder.id
        let createdAt = existingByName?.createdAt ?? folder.createdAt
        let saved = AIFolder(
            id: targetID,
            name: trimmedName,
            icon: folder.icon,
            mode: folder.mode,
            query: folder.query,
            filtersJSON: folder.filtersJSON,
            pinnedPaths: folder.pinnedPaths,
            createdAt: createdAt,
            updatedAt: now
        )
        let pinnedData = try JSONEncoder().encode(saved.pinnedPaths)
        let pinnedJSON = String(data: pinnedData, encoding: .utf8) ?? "[]"
        try db.transaction {
            try db.run("""
                INSERT INTO ai_folders(id, name, icon, mode, query, filters_json, pinned_paths_json, created_at, updated_at)
                VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    icon = excluded.icon,
                    mode = excluded.mode,
                    query = excluded.query,
                    filters_json = excluded.filters_json,
                    pinned_paths_json = excluded.pinned_paths_json,
                    updated_at = excluded.updated_at
                """, [
                    .text(saved.id),
                    .text(saved.name),
                    .text(saved.icon),
                    .text(saved.mode.rawValue),
                    .text(saved.query),
                    .text(saved.filtersJSON),
                    .text(pinnedJSON),
                    .double(saved.createdAt),
                    .double(saved.updatedAt),
                ])
        }
        return saved
    }

    /// Lists all saved AI Folders, newest-updated first.
    func aiFolders() throws -> [AIFolder] {
        var out: [AIFolder] = []
        try db.query("""
            SELECT id, name, icon, mode, query, filters_json, pinned_paths_json, created_at, updated_at
            FROM ai_folders
            ORDER BY updated_at DESC, name COLLATE NOCASE ASC
            """) { row in
            out.append(Self.decodeAIFolder(row))
        }
        return out
    }

    /// Looks up an AI Folder by exact `id`.
    func aiFolder(id: String) throws -> AIFolder? {
        var found: AIFolder?
        try db.query("""
            SELECT id, name, icon, mode, query, filters_json, pinned_paths_json, created_at, updated_at
            FROM ai_folders
            WHERE id = ?
            LIMIT 1
            """, [.text(id)]) { row in
            found = Self.decodeAIFolder(row)
        }
        return found
    }

    /// Looks up an AI Folder by case- and diacritic-insensitive name match.
    func aiFolder(named name: String) throws -> AIFolder? {
        let needle = MultilingualSearchNormalizer.fold(name.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return nil }
        return try aiFolders().first { MultilingualSearchNormalizer.fold($0.name) == needle }
    }

    /// Deletes an AI Folder by `id`.
    func deleteAIFolder(id: String) throws {
        try db.run("DELETE FROM ai_folders WHERE id = ?", [.text(id)])
    }

    /// Searches AI Folders by name or saved query (case- and diacritic-insensitive).
    func searchAIFolders(matching query: String) throws -> [AIFolder] {
        let needle = MultilingualSearchNormalizer.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let all = try aiFolders()
        guard !needle.isEmpty else { return all }
        return all.filter { folder in
            let foldedName = MultilingualSearchNormalizer.fold(folder.name)
            let foldedQuery = MultilingualSearchNormalizer.fold(folder.query)
            return foldedName.contains(needle) || foldedQuery.contains(needle)
        }
    }

    private static func decodeAIFolder(_ row: Statement) -> AIFolder {
        let id = row.text(0) ?? UUID().uuidString
        let name = row.text(1) ?? ""
        let icon = row.text(2) ?? "sparkles.rectangle.stack"
        let mode = AIFolder.Mode(rawValue: row.text(3) ?? "") ?? .hybrid
        let query = row.text(4) ?? ""
        let filtersJSON = row.text(5) ?? "{}"
        let pinnedRaw = row.text(6) ?? "[]"
        let pinnedPaths = (pinnedRaw.data(using: .utf8).flatMap {
            try? JSONDecoder().decode([String].self, from: $0)
        }) ?? []
        let createdAt = row.double(7)
        let updatedAt = row.double(8)
        return AIFolder(
            id: id,
            name: name,
            icon: icon,
            mode: mode,
            query: query,
            filtersJSON: filtersJSON,
            pinnedPaths: pinnedPaths,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
