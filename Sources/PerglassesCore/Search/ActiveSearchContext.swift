import Foundation

/// Metadata-only reference to a search result or Deep Search evidence item (zero full raw file text).
public struct ActiveSearchItem: Codable, Equatable, Hashable, Sendable {
    public let path: String
    public let fileKind: String
    public let segmentID: Int64
    public let loc: Double?
    public let locEnd: Double?
    public let modified: Double
    public let size: Int64
    public let excerpt: String?

    public init(
        path: String,
        fileKind: String,
        segmentID: Int64,
        loc: Double? = nil,
        locEnd: Double? = nil,
        modified: Double = 0,
        size: Int64 = 0,
        excerpt: String? = nil
    ) {
        self.path = path
        self.fileKind = fileKind
        self.segmentID = segmentID
        self.loc = loc
        self.locEnd = locEnd
        self.modified = modified
        self.size = size
        self.excerpt = excerpt.map { String($0.prefix(240)) }
    }
}

/// Metadata-only confirmed relation from Deep Search.
public struct ActiveSearchRelation: Codable, Equatable, Hashable, Sendable {
    public let subject: String
    public let relation: String
    public let object: String
    public let evidenceIDs: [Int]

    public init(subject: String, relation: String, object: String, evidenceIDs: [Int] = []) {
        self.subject = subject
        self.relation = relation
        self.object = object
        self.evidenceIDs = evidenceIDs
    }
}

/// Live selection & result snapshot written by `Perglasses.app` and consumed read-only by `perglasses mcp`
/// (`perglasses_get_selection`). Contains metadata and paths/segment IDs only — never raw file bodies.
public struct ActiveSearchContext: Codable, Equatable, Sendable {
    public let sessionID: String
    public let surface: String
    public let query: String
    public let indexGenID: UInt64
    public let selectedItems: [ActiveSearchItem]
    public let allResultItems: [ActiveSearchItem]
    public let deepRelations: [ActiveSearchRelation]
    public let updatedAt: Double

    public init(
        sessionID: String = UUID().uuidString,
        surface: String,
        query: String,
        indexGenID: UInt64,
        selectedItems: [ActiveSearchItem],
        allResultItems: [ActiveSearchItem],
        deepRelations: [ActiveSearchRelation] = [],
        updatedAt: Double = Date().timeIntervalSince1970
    ) {
        self.sessionID = sessionID
        self.surface = surface
        self.query = query
        self.indexGenID = indexGenID
        self.selectedItems = selectedItems
        self.allResultItems = allResultItems
        self.deepRelations = deepRelations
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case surface
        case query
        case indexGenID = "index_gen_id"
        case selectedItems = "selected_items"
        case allResultItems = "all_result_items"
        case deepRelations = "deep_relations"
        case updatedAt = "updated_at"
    }
}

/// Atomic `0600` JSON store for `active-search-context.json` inside Perglasses's index directory.
public enum ActiveSearchContextStore {
    public static let fileName = "active-search-context.json"

    public static func fileURL(in indexDirectory: URL) -> URL {
        indexDirectory.appendingPathComponent(fileName)
    }

    /// Writes `context` atomically with strict `0600` owner-only permissions.
    public static func write(_ context: ActiveSearchContext, to indexDirectory: URL) throws {
        try FileManager.default.createDirectory(at: indexDirectory, withIntermediateDirectories: true)
        let target = fileURL(in: indexDirectory)
        let tmp = indexDirectory.appendingPathComponent(".\(fileName).\(UUID().uuidString).tmp")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(context)
        try data.write(to: tmp, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        _ = try FileManager.default.replaceItemAt(target, withItemAt: tmp)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    /// Reads the latest `ActiveSearchContext` snapshot if present and valid.
    public static func read(from indexDirectory: URL) -> ActiveSearchContext? {
        let target = fileURL(in: indexDirectory)
        guard let data = try? Data(contentsOf: target) else { return nil }
        return try? JSONDecoder().decode(ActiveSearchContext.self, from: data)
    }
}
