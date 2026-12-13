import Foundation

/// Categories of read-only estate hygiene findings over already-indexed approved roots.
/// Strictly honors the Kill-List: zero Full Disk Access (FDA), zero background cleaner daemon.
public enum EstateHygieneCategory: String, Codable, CaseIterable, Sendable {
    case largeStaleFile = "large_stale_file"
    case duplicateMedia = "duplicate_media"

    public var displayTitle: String {
        switch self {
        case .largeStaleFile: "Large Stale File"
        case .duplicateMedia: "Duplicate Media"
        }
    }
}

/// One candidate file identified by a read-only semantic estate hygiene query.
public struct EstateHygieneFinding: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let category: EstateHygieneCategory
    public let path: String
    public let kind: FileKind
    public let sizeBytes: Int64
    public let modifiedAt: Double
    public let reason: String
    public let keptReferencePath: String?

    public init(
        id: String = UUID().uuidString,
        category: EstateHygieneCategory,
        path: String,
        kind: FileKind,
        sizeBytes: Int64,
        modifiedAt: Double,
        reason: String,
        keptReferencePath: String? = nil
    ) {
        self.id = id
        self.category = category
        self.path = path
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
        self.reason = reason
        self.keptReferencePath = keptReferencePath
    }
}

/// Read-only estate hygiene report bound to `indexGenID` over approved roots.
public struct EstateHygieneReport: Codable, Equatable, Sendable {
    public let indexGenID: UInt64
    public let scopeEmpty: Bool
    public let findings: [EstateHygieneFinding]
    public let totalReclaimableBytes: Int64

    public init(indexGenID: UInt64, scopeEmpty: Bool, findings: [EstateHygieneFinding]) {
        self.indexGenID = indexGenID
        self.scopeEmpty = scopeEmpty
        self.findings = findings
        self.totalReclaimableBytes = findings.reduce(0) { $0 + $1.sizeBytes }
    }
}

/// Parameters controlling read-only estate hygiene analysis over indexed approved roots.
public struct EstateHygieneOptions: Equatable, Sendable {
    public var minLargeBytes: Int64
    public var staleDays: Int
    public var minDuplicateBytes: Int64
    public var maxFindings: Int
    public var now: Double

    public init(
        minLargeBytes: Int64 = 50 * 1024 * 1024,
        staleDays: Int = 90,
        minDuplicateBytes: Int64 = 1 * 1024 * 1024,
        maxFindings: Int = 50,
        now: Double = Date().timeIntervalSince1970
    ) {
        self.minLargeBytes = max(1, minLargeBytes)
        self.staleDays = max(1, staleDays)
        self.minDuplicateBytes = max(1, minDuplicateBytes)
        self.maxFindings = max(1, min(maxFindings, 200))
        self.now = now
    }
}

/// Executes read-only anti-bloat estate hygiene queries strictly over already-indexed approved roots.
/// Never touches disk outside `IndexStore` rows authorized by `SearchScopePolicy`, fails closed on empty roots.
public nonisolated enum EstateHygieneQuery {
    public static func analyze(
        store: IndexStore,
        scope: SearchScopePolicy,
        options: EstateHygieneOptions = EstateHygieneOptions()
    ) throws -> EstateHygieneReport {
        let gen = try store.indexGenID()
        guard !scope.isEmpty else {
            return EstateHygieneReport(indexGenID: gen, scopeEmpty: true, findings: [])
        }

        // Gather authorized indexed files via SQL path-range filter (zero out-of-scope leakage).
        let allSpellings = scope.rawRoots + scope.selection.folders
        var seenFrom = Set<String>()
        var ranges: [(from: String, to: String)] = []
        for root in allSpellings {
            for r in IndexStore.pathRanges(under: root) where seenFrom.insert(r.from).inserted {
                ranges.append(r)
            }
        }
        guard !ranges.isEmpty else {
            return EstateHygieneReport(indexGenID: gen, scopeEmpty: true, findings: [])
        }

        let pathExpr = ranges.map { _ in "(path >= ? AND path < ?)" }.joined(separator: " OR ")
        let params: [SQLValue] = ranges.flatMap { [.text($0.from), .text($0.to)] }

        struct IndexedEntry {
            let id: Int64
            let path: String
            let kind: FileKind
            let size: Int64
            let mtime: Double
        }

        var entries: [IndexedEntry] = []
        var seenIDs = Set<Int64>()
        try store.db.query(
            "SELECT id, path, kind, size, mtime FROM files WHERE \(pathExpr)",
            params
        ) { row in
            let id = row.int(0)
            guard seenIDs.insert(id).inserted,
                  let path = row.text(1),
                  !Rules.isSecret((path as NSString).lastPathComponent),
                  scope.includes(path) else { return }
            let kind = FileKind(rawValue: row.text(2) ?? "") ?? .doc
            entries.append(IndexedEntry(
                id: id,
                path: path,
                kind: kind,
                size: row.int(3),
                mtime: row.double(4)
            ))
        }

        var findings: [EstateHygieneFinding] = []
        var flaggedPaths = Set<String>()

        // 1. Duplicate media/recordings/files sharing identical (kind, size) above minDuplicateBytes
        //    Keep the newest copy intact; flag older duplicates for dry-run T1 archive!
        struct DupKey: Hashable {
            let kind: FileKind
            let size: Int64
        }
        var grouped: [DupKey: [IndexedEntry]] = [:]
        for e in entries where e.size >= options.minDuplicateBytes {
            grouped[DupKey(kind: e.kind, size: e.size), default: []].append(e)
        }
        for (_, group) in grouped where group.count > 1 {
            let sorted = group.sorted { lhs, rhs in
                if lhs.mtime != rhs.mtime { return lhs.mtime > rhs.mtime }
                return lhs.path < rhs.path
            }
            guard let keeper = sorted.first else { continue }
            for dup in sorted.dropFirst() {
                guard flaggedPaths.insert(dup.path).inserted else { continue }
                let sizeMB = String(format: "%.1f MB", Double(dup.size) / (1024.0 * 1024.0))
                findings.append(EstateHygieneFinding(
                    id: "dup-\(dup.id)",
                    category: .duplicateMedia,
                    path: dup.path,
                    kind: dup.kind,
                    sizeBytes: dup.size,
                    modifiedAt: dup.mtime,
                    reason: "Duplicate \(dup.kind.rawValue) (\(sizeMB)) matching newer \((keeper.path as NSString).lastPathComponent)",
                    keptReferencePath: keeper.path
                ))
            }
        }

        // 2. Large stale exports / files above minLargeBytes untouched for >= staleDays
        let staleCutoff = options.now - Double(options.staleDays) * 86_400.0
        for e in entries where e.size >= options.minLargeBytes && e.mtime <= staleCutoff {
            guard flaggedPaths.insert(e.path).inserted else { continue }
            let ageDays = max(options.staleDays, Int((options.now - e.mtime) / 86_400.0))
            let sizeMB = String(format: "%.1f MB", Double(e.size) / (1024.0 * 1024.0))
            findings.append(EstateHygieneFinding(
                id: "stale-\(e.id)",
                category: .largeStaleFile,
                path: e.path,
                kind: e.kind,
                sizeBytes: e.size,
                modifiedAt: e.mtime,
                reason: "Large \(e.kind.rawValue) (\(sizeMB)) untouched for \(ageDays) days"
            ))
        }

        // Rank largest reclaimable space first
        findings.sort { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            return lhs.path < rhs.path
        }
        let capped = Array(findings.prefix(options.maxFindings))
        return EstateHygieneReport(indexGenID: gen, scopeEmpty: false, findings: capped)
    }
}
