import Foundation

/// Optional query-vector provider injected into `ObserveService` (e.g., `LlamaEmbedder` in `PerglassesCLI`
/// or a deterministic embedder in unit tests). Returning `nil` gracefully falls back to FTS5 BM25 search.
public typealias ObserveQueryEmbedder = @Sendable (_ query: String, _ code: Bool, _ expectedVectorSource: String?) -> [Float]?

/// Typed request for a fail-closed, root-scoped `Observe` query.
public struct ObserveRequest: Sendable {
    public let query: String
    public let code: Bool
    public let kinds: Set<FileKind>?
    public let limit: Int
    public let includeText: Bool
    public let maxExcerptChars: Int
    public let perSegment: Bool
    public let expectedIndexGenID: UInt64?
    public let callerRoots: [String]?

    public init(
        query: String,
        code: Bool = false,
        kinds: Set<FileKind>? = nil,
        limit: Int = 15,
        includeText: Bool = true,
        maxExcerptChars: Int = ObserveService.defaultMaxExcerptChars,
        perSegment: Bool = false,
        expectedIndexGenID: UInt64? = nil,
        callerRoots: [String]? = nil
    ) {
        self.query = query
        self.code = code
        self.kinds = kinds
        self.limit = max(1, min(limit, 50))
        self.includeText = includeText
        self.maxExcerptChars = max(64, min(maxExcerptChars, ObserveService.hardMaxExcerptChars))
        self.perSegment = perSegment
        self.expectedIndexGenID = expectedIndexGenID
        self.callerRoots = callerRoots
    }
}

/// One root-scoped search hit with an explicitly bounded excerpt.
public struct ObserveHit: Sendable {
    public let hit: SearchHit
    public let text: String?
    public let textTruncated: Bool

    public init(hit: SearchHit, text: String?, textTruncated: Bool) {
        self.hit = hit
        self.text = text
        self.textTruncated = textTruncated
    }
}

/// Structured response for `ObserveService.search(_:)`, always carrying monotonic `indexGenID`.
public struct ObserveResponse: Sendable {
    public let ok: Bool
    public let errorCode: String?
    public let errorMessage: String?
    public let query: String
    public let indexGenID: UInt64
    public let expectedIndexGenID: UInt64?
    public let meaningUsed: Bool
    public let scopeEmpty: Bool
    public let hits: [ObserveHit]

    public init(
        ok: Bool,
        errorCode: String? = nil,
        errorMessage: String? = nil,
        query: String,
        indexGenID: UInt64,
        expectedIndexGenID: UInt64? = nil,
        meaningUsed: Bool,
        scopeEmpty: Bool,
        hits: [ObserveHit]
    ) {
        self.ok = ok
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.query = query
        self.indexGenID = indexGenID
        self.expectedIndexGenID = expectedIndexGenID
        self.meaningUsed = meaningUsed
        self.scopeEmpty = scopeEmpty
        self.hits = hits
    }
}

/// Fail-closed, root-scoped `Observe` search service backing `perglasses_search` over MCP.
///
/// Enforces:
/// 1. Empty `approvedRoots` (or empty `callerRoots`) returns `0` hits — NEVER falls back to all indexed files.
/// 2. Authorized roots & exclusions are enforced BEFORE top-K ranking (`Searcher.SearchScopePolicy`).
/// 3. Real semantic vector/hybrid search via `queryEmbedder` with graceful BM25 fallback when unavailable.
/// 4. Default `include_text` excerpts are strictly capped (`defaultMaxExcerptChars = 1200`, `hardMaxExcerptChars = 4000`).
/// 5. Every response is stamped with monotonic `indexGenID`, and `expectedIndexGenID` mismatches fail with `stale`.
public final class ObserveService: @unchecked Sendable {
    public static let defaultMaxExcerptChars = 1_200
    public static let hardMaxExcerptChars = 4_000

    private let indexDirectory: URL
    private let approvedRoots: [String]
    private let excludedFolders: [String]
    private let approvedCodeRoots: [String]
    private let requireExistingFile: Bool
    private let queryEmbedder: ObserveQueryEmbedder?

    private let lock = NSLock()
    private var mainStore: IndexStore?
    private var mainSearcher: Searcher?
    private var codeStore: IndexStore?
    private var codeSearcher: Searcher?

    public init(
        indexDirectory: URL,
        approvedRoots: [String],
        excludedFolders: [String] = [],
        approvedCodeRoots: [String] = [],
        requireExistingFile: Bool = true,
        queryEmbedder: ObserveQueryEmbedder? = nil
    ) {
        self.indexDirectory = indexDirectory
        self.approvedRoots = approvedRoots.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.excludedFolders = excludedFolders.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.approvedCodeRoots = approvedCodeRoots.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.requireExistingFile = requireExistingFile
        self.queryEmbedder = queryEmbedder
    }

    /// Returns the current monotonic `indexGenID` for the main (or code) index store.
    public func currentIndexGenID(code: Bool = false) throws -> UInt64 {
        try lock.withLock {
            let active = try activeSearcherLocked(code: code)
            return try active.currentIndexGenID()
        }
    }

    /// Checks whether `expectedIndexGenID` still matches the live index generation.
    /// Fails closed if the backing index database does not exist yet (never auto-creates an empty gen-0 DB).
    /// Returns `(matches: Bool, currentIndexGenID: UInt64)`.
    public func checkFreshness(expectedIndexGenID: UInt64, code: Bool = false) throws -> (matches: Bool, currentIndexGenID: UInt64) {
        let dbFile = indexDirectory.appendingPathComponent(code ? IndexStore.codeFile : IndexStore.mainFile)
        guard FileManager.default.fileExists(atPath: dbFile.path) else {
            throw Database.Failure(message: "Index database missing: \(dbFile.lastPathComponent)")
        }
        let live = try currentIndexGenID(code: code)
        return (live == expectedIndexGenID, live)
    }

    /// Executes a fail-closed, pre-ranked, vector-capable search.
    public func search(_ request: ObserveRequest) throws -> ObserveResponse {
        let trimmedQuery = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            let gen = (try? currentIndexGenID(code: request.code)) ?? 0
            return ObserveResponse(
                ok: false,
                errorCode: "invalid_query",
                errorMessage: "query is required",
                query: request.query,
                indexGenID: gen,
                expectedIndexGenID: request.expectedIndexGenID,
                meaningUsed: false,
                scopeEmpty: false,
                hits: []
            )
        }

        // Resolve query vector OUTSIDE the SQLite lock so concurrent searches can embed in parallel.
        let expectedVectorSource = try lock.withLock {
            try activeSearcherLocked(code: request.code).vectorSource
        }
        let rawVector = queryEmbedder?(trimmedQuery, request.code, expectedVectorSource)
        let queryVector: [Float]? = (rawVector?.count == Vectors.dimension) ? rawVector : nil

        return try lock.withLock {
            let active = try activeSearcherLocked(code: request.code)
            return try active.withConsistentReadSnapshot {
                let liveGen = try active.currentIndexGenID()

                if let expected = request.expectedIndexGenID, expected != liveGen {
                    return ObserveResponse(
                        ok: false,
                        errorCode: "stale",
                        errorMessage: "Index generation mismatch: expected \(expected), current \(liveGen)",
                        query: trimmedQuery,
                        indexGenID: liveGen,
                        expectedIndexGenID: expected,
                        meaningUsed: false,
                        scopeEmpty: false,
                        hits: []
                    )
                }

                let baseRoots = request.code ? approvedCodeRoots : approvedRoots
                let activeExclusions = request.code ? [] : excludedFolders
                let scopePolicy = SearchScopePolicy(
                    roots: baseRoots,
                    excludedFolders: activeExclusions,
                    narrowedRoots: request.callerRoots,
                    requireExistingFile: requireExistingFile
                )
                if scopePolicy.isEmpty {
                    // Fail closed: empty approved/caller scope (or narrowing strictly into excluded subtrees) returns 0 hits.
                    return ObserveResponse(
                        ok: true,
                        query: trimmedQuery,
                        indexGenID: liveGen,
                        expectedIndexGenID: request.expectedIndexGenID,
                        meaningUsed: false,
                        scopeEmpty: true,
                        hits: []
                    )
                }

                let hits = try active.search(
                    trimmedQuery,
                    queryVector: queryVector,
                    kinds: request.kinds,
                    limit: request.limit,
                    prefixLast: false,
                    perSegment: request.perSegment,
                    scope: scopePolicy
                )
                let expectedPathsBySegment = Dictionary(
                    hits.map { ($0.segmentID, $0.path) },
                    uniquingKeysWith: { first, _ in first }
                )
                let rawTexts = request.includeText
                    ? (try active.texts(
                        ofSegments: hits.map(\.segmentID),
                        scope: scopePolicy,
                        expectedPathsBySegment: expectedPathsBySegment
                    ))
                    : [:]
                let observeHits: [ObserveHit] = hits.map { hit in
                    guard request.includeText, let full = rawTexts[hit.segmentID] else {
                        return ObserveHit(hit: hit, text: nil, textTruncated: false)
                    }
                    let (bounded, truncated) = Self.capExcerpt(full, maxChars: request.maxExcerptChars)
                    return ObserveHit(hit: hit, text: bounded, textTruncated: truncated)
                }
                let finalGen = try active.currentIndexGenID()
                return ObserveResponse(
                    ok: true,
                    query: trimmedQuery,
                    indexGenID: finalGen,
                    expectedIndexGenID: request.expectedIndexGenID,
                    meaningUsed: queryVector != nil,
                    scopeEmpty: false,
                    hits: observeHits
                )
            }
        }
    }

    /// Caps a segment text excerpt cleanly at `maxChars`, appending `"…"` if truncated.
    public static func capExcerpt(_ text: String, maxChars: Int) -> (text: String, truncated: Bool) {
        let cap = max(1, maxChars)
        guard text.count > cap else { return (text, false) }
        let prefix = String(text.prefix(max(1, cap - 1))).trimmingCharacters(in: .whitespacesAndNewlines)
        return (prefix + "…", true)
    }

    /// Narrows `baseRoots` by `callerRoots` (a caller may narrow scope, never widen beyond `baseRoots`
    /// and never reopen directories excluded by `excludedFolders`).
    public static func narrowRoots(
        baseRoots: [String],
        callerRoots: [String]?,
        excludedFolders: [String] = []
    ) -> [String] {
        guard !baseRoots.isEmpty else { return [] }
        guard let callerRoots else { return baseRoots }
        let cleanedCaller = callerRoots.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedCaller.isEmpty else { return [] }
        let baseSelection = FolderSelection.searchScope(folders: baseRoots, skipped: excludedFolders)
        let realBase = baseSelection.folders
        return cleanedCaller.filter { candidate in
            let realCandidate = FolderSelection.realPath(candidate)
            let insideBase = realBase.contains { base in
                realCandidate == base || FolderSelection.isInside(realCandidate, base)
            }
            return insideBase && baseSelection.isSearched(realCandidate)
        }
    }

    private func activeSearcherLocked(code: Bool) throws -> Searcher {
        if code {
            if let codeSearcher { return codeSearcher }
            let cs = try IndexStore(directory: indexDirectory, file: IndexStore.codeFile)
            let s = try Searcher(store: cs, loadVectors: false)
            codeStore = cs
            codeSearcher = s
            return s
        } else {
            if let mainSearcher { return mainSearcher }
            let ms = try IndexStore(directory: indexDirectory, file: IndexStore.mainFile)
            let s = try Searcher(store: ms, loadVectors: false)
            mainStore = ms
            mainSearcher = s
            return s
        }
    }
}
