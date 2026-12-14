import Foundation

/// Fail-closed pre-ranking scope policy for authorized root folders & exclusions.
///
/// When `roots` is empty (or `narrowedRoots` narrows away all authorized roots), `isEmpty == true`
/// and `Searcher` returns `[]` immediately — NEVER falling back to all indexed files.
/// Base `excludedFolders` remain enforced even when `narrowedRoots` specifies a path inside an excluded subtree.
public struct SearchScopePolicy: Equatable, Sendable {
    public let selection: FolderSelection
    public let rawRoots: [String]
    public let rawExcludedFolders: [String]
    public let narrowedRoots: [String]?
    public let rawNarrowedRoots: [String]?
    public let requireExistingFile: Bool

    /// Effective roots to scan in SQL/shard queries: narrowed subset when caller narrowed scope, else base roots.
    /// Base `selection` (and all `excludedFolders`) ALWAYS remain enforced on top of these roots.
    public var effectiveQueryRoots: [String] {
        narrowedRoots ?? selection.folders
    }

    /// Raw spellings corresponding to `effectiveQueryRoots`.
    public var effectiveRawQueryRoots: [String] {
        rawNarrowedRoots ?? rawRoots
    }

    public var isEmpty: Bool {
        if selection.folders.isEmpty { return true }
        if let narrowedRoots, narrowedRoots.isEmpty { return true }
        return false
    }

    public init(
        roots: [String],
        excludedFolders: [String] = [],
        narrowedRoots: [String]? = nil,
        requireExistingFile: Bool = true
    ) {
        let nonEmptyRoots = roots.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let nonEmptyExcluded = excludedFolders.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let baseSelection = FolderSelection.searchScope(folders: nonEmptyRoots, skipped: nonEmptyExcluded)
        self.rawRoots = nonEmptyRoots
        self.rawExcludedFolders = nonEmptyExcluded
        self.selection = baseSelection
        self.requireExistingFile = requireExistingFile

        if let narrowedRoots {
            let cleaned = narrowedRoots.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let realBase = baseSelection.folders
            var acceptedRaw: [String] = []
            var acceptedReal: [String] = []
            var seen = Set<String>()
            for candidate in cleaned {
                let realCandidate = FolderSelection.realPath(candidate)
                let insideBase = realBase.contains { base in
                    realCandidate == base || FolderSelection.isInside(realCandidate, base)
                }
                // Reject narrowed paths that are outside base roots OR already excluded by base policy.
                guard insideBase, baseSelection.isSearched(realCandidate) else { continue }
                acceptedRaw.append(candidate)
                if seen.insert(realCandidate).inserted {
                    acceptedReal.append(realCandidate)
                }
            }
            self.rawNarrowedRoots = acceptedRaw
            self.narrowedRoots = acceptedReal
        } else {
            self.rawNarrowedRoots = nil
            self.narrowedRoots = nil
        }
    }

    public init(selection: FolderSelection, requireExistingFile: Bool = true) {
        self.selection = selection
        self.rawRoots = selection.folders
        self.rawExcludedFolders = selection.effectiveSkips
        self.narrowedRoots = nil
        self.rawNarrowedRoots = nil
        self.requireExistingFile = requireExistingFile
    }

    public func includes(_ path: String) -> Bool {
        guard !isEmpty else { return false }
        let resolved: String
        if requireExistingFile {
            guard selection.includesExistingFile(path) else { return false }
            resolved = FolderSelection.realPath(path)
        } else {
            let real = FolderSelection.realPath(path)
            if selection.isSearched(real) {
                resolved = real
            } else {
                // When `requireExistingFile == false`, Darwin `realpath` returns the raw path for virtual files;
                // resolve the parent directory so `/var/...` matches `/private/var/...`.
                let parent = (path as NSString).deletingLastPathComponent
                let name = (path as NSString).lastPathComponent
                let realParent = FolderSelection.realPath(parent)
                let resolvedViaParent = (realParent as NSString).appendingPathComponent(name)
                guard selection.isSearched(resolvedViaParent) else { return false }
                resolved = resolvedViaParent
            }
        }
        if let narrowedRoots {
            return narrowedRoots.contains { root in
                resolved == root || FolderSelection.isInside(resolved, root)
            }
        }
        return true
    }
}

public struct SearchHit: Sendable {
    public let path: String
    public let kind: FileKind
    public let score: Double          // fused rank score, for ordering only
    public let z: Double?             // how far the best segment stands out for this query (`Searcher.meaning`)
    public let cosine: Double?
    public let keywordRank: Int?      // 1-based rank among keyword matches
    public let segment: SegmentKind
    /// The segment the hit points at (its text is `Searcher.text(ofSegment:)`).
    public let segmentID: Int64
    public let loc: Double?           // PDF page, or seconds into audio/video
    public let locEnd: Double?
    public let excerpt: String?
    /// The file's modification date (seconds since 1970), and what indexing learned about it: "width", "height",
    /// "taken", "pages", "duration"… (see `Indexer`).
    public let modified: Double
    public let size: Int64
    public let info: [String: String]
    /// Code: the line to open at, in the stretch (`loc`…`locEnd`): where the name looked up is defined, or the first
    /// line with the query's words. Nil: the stretch's first line.
    public var focus: Double? = nil

    /// True when this hit came from whole-Mac macOS Spotlight (`MDQuery`) rather than Perglasses's local SQLite index.
    public var isSpotlightFallback: Bool { info["source"] == "spotlight" }

    public init(path: String, kind: FileKind, score: Double, z: Double? = nil, cosine: Double? = nil,
                keywordRank: Int? = nil, segment: SegmentKind, segmentID: Int64, loc: Double? = nil,
                locEnd: Double? = nil, excerpt: String? = nil, modified: Double = 0, size: Int64 = 0,
                info: [String: String] = [:], focus: Double? = nil) {
        self.path = path
        self.kind = kind
        self.score = score
        self.z = z
        self.cosine = cosine
        self.keywordRank = keywordRank
        self.segment = segment
        self.segmentID = segmentID
        self.loc = loc
        self.locEnd = locEnd
        self.excerpt = excerpt
        self.modified = modified
        self.size = size
        self.info = info
        self.focus = focus
    }
}

/// Hybrid search: meaning (EmbeddingGemma's vectors) + words (FTS5).
///
/// Meaning is the model's cosine similarity, put on one scale per query (`meaning`): every vector is scored anyway, so
/// the distribution comes for free, and only segments that stand out (`zGate`) count as meaning matches. That also
/// gives an honest "nothing found". Words rescue what a vector can't hold exactly: codes, IDs and names.
public final class Searcher {
    let store: IndexStore
    public let shardedVectors: ShardedVectorStore
    private var matrix: VectorStorage?   // rows × 768 float16, row-major (unscoped local path)
    private var rowFile: [Int64] = []
    private var rowSegment: [Int64] = []
    private var rowModality: [Modality] = []
    /// False for the vectors the later pass adds (`Indexer.finishLongFiles`): scored, but they don't set the scale.
    private var rowSetsScale: [Bool] = []
    private var fileKind: [Int64: FileKind] = [:]
    private var loadedGenID: UInt64 = 0
    public private(set) var vectorSource: String?
    /// False after `releaseVectors()` (or `loadVectors: false`): keyword search still works, and the next search with
    /// a query vector loads them again.
    public private(set) var vectorsLoaded = false

    public var vectorCount: Int { rowFile.count }

    /// Exact mmap byte footprint currently held by loaded root/domain vector shards.
    public var residentShardBytes: Int { shardedVectors.residentBytes }

    /// The current monotonic `indexGenID` from the backing `IndexStore`.
    public func currentIndexGenID() throws -> UInt64 {
        try store.indexGenID()
    }

    /// Runs `body` inside a consistent SQLite WAL read snapshot so `indexGenID`, search, and excerpt reads
    /// observe the exact same committed state even under concurrent indexing.
    public func withConsistentReadSnapshot<T>(_ body: () throws -> T) throws -> T {
        try store.db.readTransaction(body)
    }

    /// This is the code index's searcher (`IndexStore.codeFile`): names are looked up as names (`CodeLookup`).
    public var isCode: Bool { store.file.lastPathComponent == IndexStore.codeFile }

    /// With `loadVectors: false` only keyword search is ready; vectors load on the first meaning search. The app
    /// uses that to stay small while idle: 20k vectors are ~30 MB.
    public init(store: IndexStore, loadVectors: Bool = true) throws {
        self.store = store
        self.shardedVectors = ShardedVectorStore(store: store)
        if loadVectors { try reload() } else { try reloadFiles() }
    }

    /// Reads the files and all vectors again (after indexing added some).
    public func reload() throws {
        releaseVectors()
        try reloadFiles()
        var rows = 0
        try store.db.query("SELECT COUNT(*) FROM segments WHERE vec IS NOT NULL") { rows = Int($0.int(0)) }
        guard let matrix = VectorStorage(rows: rows) else {
            vectorsLoaded = true   // nothing to load
            return
        }
        let rowBytes = Vectors.dimension * MemoryLayout<Float16>.stride
        let steps = IndexOptions()
        try store.db.query("""
            SELECT s.id, s.file, s.modality, s.vec, s.kind, s.loc, f.kind, CAST(json_extract(f.info, '$.pages') AS INTEGER)
            FROM segments s JOIN files f ON f.id = s.file WHERE s.vec IS NOT NULL ORDER BY s.id
            """) { row in
            guard rowFile.count < rows,
                  row.copyBlob(3, to: matrix.halves + rowFile.count * Vectors.dimension, bytes: rowBytes)
            else { return }
            rowSegment.append(row.int(0))
            rowFile.append(row.int(1))
            rowModality.append(Modality(rawValue: row.text(2) ?? "") ?? .none)
            // Past the first step of a long PDF (its pages) or document (its chunks).
            let (kind, place) = (row.text(4), row.isNull(5) ? 0 : Int(row.double(5)))
            let later = row.text(6) == "pdf"
                ? kind != SegmentKind.chunk.rawValue && Int(row.int(7)) > steps.bigPDFPages && place > steps.pdfStep
                : kind == SegmentKind.chunk.rawValue && place > steps.docStep
            rowSetsScale.append(!later)
        }
        self.matrix = matrix
        vectorsLoaded = true
    }

    /// Frees the vectors' memory; keyword search keeps working.
    public func releaseVectors() {
        matrix = nil
        rowFile = []
        rowSegment = []
        rowModality = []
        rowSetsScale = []
        vectorsLoaded = false
        shardedVectors.releaseAll()
    }

    private func reloadFiles() throws {
        fileKind.removeAll(keepingCapacity: true)
        try store.db.query("SELECT id, kind FROM files") { row in
            fileKind[row.int(0)] = FileKind(rawValue: row.text(1) ?? "")
        }
        vectorSource = try store.meta("vector_source")
        loadedGenID = try store.indexGenID()
    }

    /// Synchronizes cached file metadata (and loaded vectors/shards, if active) when the index has mutated.
    private func syncWithStoreIfMutated(needGlobalVectors: Bool) throws {
        let liveGen = try store.indexGenID()
        if liveGen != loadedGenID {
            shardedVectors.releaseAll()
            if needGlobalVectors || vectorsLoaded {
                try reload()
            } else {
                try reloadFiles()
            }
        } else if needGlobalVectors && !vectorsLoaded {
            try reload()
        }
    }

    /// How much finding the query's words counts against meaning (`search`). Code's words count for less: they're
    /// everywhere in code ("app", "running", "location"), and a stretch that shares a few of them beat the one that
    /// does what the query says (2026-10-09, the real-code eval of 27 queries over Perglasses, Sparkle and llama.cpp: 18 → 20
    /// found first, the top 5 unchanged; the synthetic code eval 40 → 41 of 41; 1.5 changed nothing, 0.5 lost the top 5).
    public static let wordWeight = 2.0
    public static let codeWordWeight = 1.0

    public func search(_ text: String, queryVector: [Float]?, kinds: Set<FileKind>? = nil, limit: Int = 20,
                       zGate: Double = 2.0, wordWeight: Double? = nil, prefixLast: Bool = false,
                       perSegment: Bool = false, scope: SearchScopePolicy? = nil) throws -> [SearchHit] {
        // Fail closed immediately when a caller supplies an empty scope.
        if let scope, scope.isEmpty { return [] }
        // Scoped vector queries load ONLY authorized root shards (never the full global matrix!).
        try syncWithStoreIfMutated(needGlobalVectors: queryVector != nil && scope == nil)

        let parsed = QueryFilterParser.parse(text)
        let wordWeight = wordWeight ?? (isCode ? Self.codeWordWeight : Self.wordWeight)
        if parsed.isFilterOnly {
            return try searchFilterOnly(parsed: parsed, scopeKinds: kinds, limit: limit, scope: scope)
        }
        if perSegment {
            return try searchPerSegment(parsed, queryVector: queryVector, kinds: kinds, limit: limit,
                                        zGate: zGate, wordWeight: wordWeight, prefixLast: prefixLast, scope: scope)
        }
        let searchText = parsed.freeText
        let scopedIDs: Set<Int64>?
        if let scope {
            let authorized = try authorizedFileIDs(for: scope, scopeKinds: kinds)
            if authorized.isEmpty { return [] }
            scopedIDs = authorized
        } else {
            scopedIDs = nil
        }

        let prefilteredIDs: Set<Int64>?
        if parsed.hasMetadataFilters {
            let matching = try matchingFileIDs(for: parsed.filters, scopeKinds: kinds, scopedIDs: scopedIDs)
            if matching.isEmpty { return [] }
            prefilteredIDs = matching
        } else {
            prefilteredIDs = scopedIDs
        }
        let fileKind = self.fileKind
        let allowed = { (file: Int64) -> Bool in
            if let prefilteredIDs, !prefilteredIDs.contains(file) { return false }
            return kinds == nil || fileKind[file].map { kinds!.contains($0) } ?? false
        }

        // Meaning: score vectors and keep each file's best segment.
        // Scoped queries route strictly through `shardedVectors` (per-root shard isolation, per-shard zGate,
        // bounded resident RSS, and Int8 coarse candidate routing above threshold).
        var best: [Int64: (z: Double, cosine: Double, segmentID: Int64)] = [:]
        if let query = queryVector, query.count == Vectors.dimension {
            if let scope {
                let sharded = try shardedVectors.scoreScoped(
                    query: query,
                    scope: scope,
                    limit: limit,
                    perSegment: false,
                    allowed: allowed
                )
                best = sharded.byFile
            } else if !rowFile.isEmpty {
                let scores = score(query)
                let meaning = Self.meaning(scores, rowModality, setsScale: rowSetsScale)
                for row in 0..<scores.count where allowed(rowFile[row]) {
                    let z = meaning[row]
                    if z > (best[rowFile[row]]?.z ?? -.infinity) {
                        best[rowFile[row]] = (z, Double(scores[row]), rowSegment[row])
                    }
                }
            }
        }

        // Words: FTS5 with Porter stemming over file names, folder names, OCR, page and document text. A name from code
        // ("quantize_row_q8_0_ref") is matched as one phrase, as it's written.
        let terms = Self.terms(searchText)
        let identifier = isCode ? CodeLookup.identifier(searchText) : nil
        var words: [(file: Int64, segment: Int64, snippet: String?)] = []
        var coverage: [Int64: Double] = [:]   // share of the query's words found anywhere in the file
        var patterns = identifier.map { [CodeLookup.phrase($0)] } ?? Self.patterns(terms, prefixLast: prefixLast)
        if identifier == nil {
            patterns = try resolveUnindexedPatterns(terms: terms, patterns: patterns)
        }
        if !patterns.isEmpty {
            var seen = Set<Int64>()
            let (scopeJoin, scopeWhere, scopeParams) = Self.sqlScopeClause(
                scope: scope,
                authorizedIDs: prefilteredIDs,
                filters: parsed.filters,
                scopeKinds: kinds
            )
            let ftsLimit = max(1000, limit * 8)
            try store.db.query("""
                SELECT s.file, s.id, snippet(fts, 1, '«', '»', '…', 12), fts.original FROM fts
                JOIN segments s ON s.id = fts.rowid\(scopeJoin)
                WHERE fts MATCH ?\(scopeWhere) ORDER BY bm25(fts, 3.0, 1.0) LIMIT ?
                """, [.text(patterns.joined(separator: " OR "))] + scopeParams + [.int(Int64(ftsLimit))]) { row in
                let file = row.int(0)
                guard words.count < max(100, limit * 4), allowed(file), seen.insert(file).inserted else { return }
                // Text that normalizing changed is quoted as it's written (with its hamza, harakat, joiners).
                let snippet = row.text(3).flatMap { SearchText.snippet($0, terms: terms) } ?? row.text(2)
                words.append((file, row.int(1), snippet))
            }
            if !words.isEmpty {
                let files = words.map { String($0.file) }.joined(separator: ",")
                for pattern in patterns {
                    try store.db.query("""
                        SELECT DISTINCT s.file FROM fts JOIN segments s ON s.id = fts.rowid
                        WHERE fts MATCH ? AND s.file IN (\(files))
                        """, [.text(pattern)]) { coverage[$0.int(0), default: 0] += 1 / Double(patterns.count) }
                }
            }
        }

        // A file qualifies by standing out in meaning, or by containing at least half of the query's words.
        // Score: meaning z + a bonus that grows with word coverage, + 1 for the kind the query asks for.
        // One common word can't beat a strong meaning match; all the words of an exact lookup usually do.
        // (This beat reciprocal-rank fusion on both evals, 2026-10-07: R@1 0.88 vs 0.73 synthetic, 0.86 vs 0.82 real.)
        let lookup = Self.isLookup(terms) || identifier != nil
        let (meaningWeight, wordsWeight) = lookup ? (0.5, wordWeight * 2) : (1, wordWeight)
        let hinted = Self.kindHints(searchText)
        var candidates = Set(best.filter { $0.value.z >= zGate }.keys)
        for (file, share) in coverage where share >= 0.5 { candidates.insert(file) }
        var scored: [Int64: Double] = [:]
        for file in candidates {
            var score = meaningWeight * max(best[file]?.z ?? 0, 0) + wordsWeight * pow(coverage[file] ?? 0, 1.5)
            if let kind = fileKind[file], hinted.contains(kind) { score += 1 }
            scored[file] = score
        }

        let wordRank = Dictionary(words.enumerated().map { ($0.element.file, ($0.offset + 1, $0.element)) },
                                  uniquingKeysWith: { first, _ in first })
        var hits: [SearchHit] = []
        for (file, score) in scored.sorted(by: { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }) {
            guard hits.count < limit else { break }
            if !parsed.filters.excludedTerms.isEmpty, try fileMatchesExcludedTerms(file: file, excludedTerms: parsed.filters.excludedTerms) {
                continue
            }
            if !parsed.filters.exactPhrases.isEmpty, try !fileMatchesExactPhrases(file: file, phrases: parsed.filters.exactPhrases) {
                continue
            }
            let rank = hits.count
            let semantic = best[file]
            let keyword = wordRank[file]
            // Point at the best meaning segment if it stands out; else at the segment the words matched.
            let useMeaning = semantic.map { $0.z >= zGate || keyword == nil } ?? false
            guard var segmentID = useMeaning ? semantic?.segmentID : keyword?.1.segment else { continue }
            var path: String?
            var kind = FileKind.doc, modified = 0.0, size: Int64 = 0, info: [String: String] = [:]
            try store.db.query("SELECT path, kind, mtime, size, info FROM files WHERE id = ?", [.int(file)]) {
                guard let visible = Self.visiblePath($0.text(0)) else { return }
                path = visible
                kind = FileKind(rawValue: $0.text(1) ?? "") ?? .doc
                modified = $0.double(2)
                size = $0.int(3)
                if let json = $0.text(4)?.data(using: .utf8) {
                    info = (try? JSONSerialization.jsonObject(with: json) as? [String: String]) ?? [:]
                }
            }
            guard let path else { continue }
            if !parsed.filters.tags.isEmpty,
               !parsed.filters.matches(path: path, fileKind: kind, modified: modified, size: size) {
                continue
            }
            var focus: Double?
            if isCode {
                // Where a name is defined is looked for in the first 10 results only: a name used all over a big repo
                // (ggml_tensor) is in hundreds of stretches of every file that has it (2026-10-09, llama.cpp and two
                // more repos: 560 → 100 ms a search; the others take 10–50 ms).
                (segmentID, focus) = try codePlace(file: file, segment: segmentID,
                                                   identifier: rank < 10 ? identifier : nil, query: searchText, terms: terms,
                                                   wordsHere: keyword?.1.segment == segmentID || identifier != nil)
            }
            var segment = SegmentKind.name, loc: Double?, locEnd: Double?, storedExcerpt: String?
            try store.db.query("SELECT kind, loc, loc_end, excerpt FROM segments WHERE id = ?", [.int(segmentID)]) {
                segment = SegmentKind(rawValue: $0.text(0) ?? "") ?? .name
                loc = $0.isNull(1) ? nil : $0.double(1)
                locEnd = $0.isNull(2) ? nil : $0.double(2)
                storedExcerpt = $0.text(3)
            }
            // Quote the matched words only when they come from the segment we point at, so a PDF hit on page 5
            // never shows page 2's words. A segment with no place and no text of its own (a screenshot's image
            // vector) can borrow them from its file's OCR text, which describes the same picture.
            var snippet = keyword.flatMap { $0.1.segment == segmentID ? $0.1.snippet : nil }
                .flatMap { $0.contains("«") ? excerpt($0, limit: 400) : nil }
            if snippet == nil, storedExcerpt == nil, loc == nil, let match = keyword?.1,
               let text = match.snippet, text.contains("«") {
                var matchedKind: String?
                try store.db.query("SELECT kind FROM segments WHERE id = ?", [.int(match.segment)]) {
                    matchedKind = $0.text(0)
                }
                if matchedKind != SegmentKind.name.rawValue { snippet = excerpt(text, limit: 400) }
            }
            hits.append(SearchHit(path: path, kind: kind, score: score, z: semantic?.z, cosine: semantic?.cosine,
                                  keywordRank: keyword?.0, segment: segment, segmentID: segmentID, loc: loc,
                                  locEnd: locEnd,
                                  excerpt: snippet ?? storedExcerpt, modified: modified, size: size, info: info,
                                  focus: focus))
        }
        return hits
    }

    /// Returns the most recently modified indexed files for empty-bar `⌘2` Recent Files browse mode (`<3ms`).
    public func recentFiles(limit: Int = 30) throws -> [SearchHit] {
        guard limit > 0 else { return [] }
        var hits: [SearchHit] = []
        try store.db.query("""
            SELECT id, path, kind, mtime, size, info FROM files
            ORDER BY mtime DESC, id DESC LIMIT ?
            """, [.int(Int64(max(limit * 4, 120)))]) { row in
            guard hits.count < limit else { return }
            let fileID = row.int(0)
            guard let path = Self.visiblePath(row.text(1)) else { return }
            let kind = FileKind(rawValue: row.text(2) ?? "") ?? .doc
            let modified = row.double(3)
            let size = row.int(4)
            var info: [String: String] = [:]
            if let json = row.text(5)?.data(using: .utf8) {
                info = (try? JSONSerialization.jsonObject(with: json) as? [String: String]) ?? [:]
            }
            var segmentID: Int64 = 0
            try? store.db.query("SELECT id FROM segments WHERE file = ? AND kind = 'name' LIMIT 1", [.int(fileID)]) {
                segmentID = $0.int(0)
            }
            let score = max(1.1, 2.0 - 0.005 * Double(hits.count))
            hits.append(SearchHit(
                path: path,
                kind: kind,
                score: score,
                z: nil,
                cosine: nil,
                keywordRank: nil,
                segment: .name,
                segmentID: segmentID,
                loc: nil,
                locEnd: nil,
                excerpt: nil,
                modified: modified,
                size: size,
                info: info,
                focus: nil
            ))
        }
        return hits
    }

    /// Filter-only local search (e.g. `kind:pdf modified:today`, `in:downloads ext:pdf`, `size:>10mb`) ranked by recency.
    private func searchFilterOnly(parsed: ParsedSearchQuery, scopeKinds: Set<FileKind>?, limit: Int,
                                  scope: SearchScopePolicy? = nil) throws -> [SearchHit] {
        guard limit > 0 else { return [] }
        if let scope, scope.isEmpty { return [] }
        let (whereSQL, params) = Self.sqlMetadataFilter(filters: parsed.filters, scopeKinds: scopeKinds)
        guard let whereSQL else { return [] }
        let (pathWhere, pathParams) = Self.sqlFilesPathScopeClause(scope: scope, tableAlias: nil)

        var hits: [SearchHit] = []
        try store.db.query("""
            SELECT id, path, kind, mtime, size, info FROM files
            WHERE \(whereSQL)\(pathWhere)
            ORDER BY mtime DESC, id DESC LIMIT ?
            """, params + pathParams + [.int(Int64(max(limit * 8, 400)))]) { row in
            guard hits.count < limit else { return }
            let fileID = row.int(0)
            guard let path = Self.visiblePath(row.text(1)) else { return }
            if let scope, !scope.includes(path) { return }
            let kind = FileKind(rawValue: row.text(2) ?? "") ?? .doc
            let modified = row.double(3)
            let size = row.int(4)
            guard parsed.filters.matches(path: path, fileKind: kind, modified: modified, size: size) else { return }
            var info: [String: String] = [:]
            if let json = row.text(5)?.data(using: .utf8) {
                info = (try? JSONSerialization.jsonObject(with: json) as? [String: String]) ?? [:]
            }
            var segmentID: Int64 = 0
            try? store.db.query("SELECT id FROM segments WHERE file = ? AND kind = 'name' LIMIT 1", [.int(fileID)]) {
                segmentID = $0.int(0)
            }
            let score = max(1.1, 2.0 - 0.005 * Double(hits.count))
            hits.append(SearchHit(
                path: path,
                kind: kind,
                score: score,
                z: nil,
                cosine: nil,
                keywordRank: nil,
                segment: .name,
                segmentID: segmentID,
                loc: nil,
                locEnd: nil,
                excerpt: nil,
                modified: modified,
                size: size,
                info: info,
                focus: nil
            ))
        }
        return hits
    }

    /// Resolves all authorized `files.id` rows matching `scope` via `files.path` index ranges BEFORE ranking.
    private func authorizedFileIDs(for scope: SearchScopePolicy, scopeKinds: Set<FileKind>?) throws -> Set<Int64> {
        guard !scope.isEmpty else { return [] }
        let (pathWhere, pathParams) = Self.sqlFilesPathScopeClause(scope: scope, tableAlias: nil)
        guard !pathWhere.isEmpty else { return [] }

        var clauses = ["1=1"]
        var params: [SQLValue] = []
        if let scopeKinds {
            if scopeKinds.isEmpty { return [] }
            let sorted = scopeKinds.map(\.rawValue).sorted()
            let placeholders = sorted.map { _ in "?" }.joined(separator: ",")
            clauses.append("kind IN (\(placeholders))")
            params.append(contentsOf: sorted.map { .text($0) })
        }
        var ids = Set<Int64>()
        try store.db.query(
            "SELECT id, path FROM files WHERE \(clauses.joined(separator: " AND "))\(pathWhere)",
            params + pathParams
        ) { row in
            guard let path = Self.visiblePath(row.text(1)), scope.includes(path) else { return }
            ids.insert(row.int(0))
        }
        return ids
    }

    /// Builds a SQLite `AND (...)` path-range filter for `files.path` enforcing authorized roots and effective exclusions.
    /// Includes both raw and canonical (`realPath`) spellings so `/var/...` and `/private/var/...` rows always match.
    private static func sqlFilesPathScopeClause(scope: SearchScopePolicy?, tableAlias: String?) -> (String, [SQLValue]) {
        guard let scope else { return ("", []) }
        if scope.isEmpty { return (" AND 0", []) }
        let col = tableAlias.map { "\($0).path" } ?? "path"
        let allRootSpellings = scope.effectiveRawQueryRoots + scope.effectiveQueryRoots
        var seenFrom = Set<String>()
        var rootRanges: [(from: String, to: String)] = []
        for root in allRootSpellings {
            for r in IndexStore.pathRanges(under: root) where seenFrom.insert(r.from).inserted {
                rootRanges.append(r)
            }
        }
        guard !rootRanges.isEmpty else { return (" AND 0", []) }

        var clauses: [String] = []
        var params: [SQLValue] = []

        let includeExpr = rootRanges.map { _ in "(\(col) >= ? AND \(col) < ?)" }.joined(separator: " OR ")
        clauses.append("(\(includeExpr))")
        for r in rootRanges {
            params.append(.text(r.from))
            params.append(.text(r.to))
        }

        // Only push exclusions that don't have a more-specific re-included subfolder inside them.
        // Because `scope.selection.folders` holds the BASE roots (never narrowed caller roots),
        // base exclusions are ALWAYS preserved even if a caller attempts to narrow inside an excluded directory.
        let simpleSkips = (scope.rawExcludedFolders + scope.selection.effectiveSkips).filter { skip in
            let realSkip = FolderSelection.realPath(skip)
            return !scope.selection.folders.contains { FolderSelection.isInside($0, realSkip) }
        }
        var seenSkip = Set<String>()
        for skip in simpleSkips {
            for r in IndexStore.pathRanges(under: skip) where seenSkip.insert(r.from).inserted {
                clauses.append("NOT (\(col) >= ? AND \(col) < ?)")
                params.append(.text(r.from))
                params.append(.text(r.to))
            }
        }

        return (" AND " + clauses.joined(separator: " AND "), params)
    }

    /// Builds an FTS5 pre-ranking scope join/where clause so out-of-scope rows NEVER consume SQLite's BM25 `LIMIT`,
    /// even when more than 500 files are authorized in scope (also pushes kind/mtime/size predicates into SQLite).
    private static func sqlScopeClause(
        scope: SearchScopePolicy?,
        authorizedIDs: Set<Int64>?,
        filters: QueryFilters = QueryFilters(),
        scopeKinds: Set<FileKind>? = nil
    ) -> (join: String, whereSQL: String, params: [SQLValue]) {
        if let authorizedIDs, authorizedIDs.count <= 500 {
            if authorizedIDs.isEmpty { return ("", " AND 0", []) }
            let list = authorizedIDs.sorted().map(String.init).joined(separator: ",")
            return ("", " AND s.file IN (\(list))", [])
        }
        if let scope {
            if scope.isEmpty { return ("", " AND 0", []) }
            let (pathWhere, pathParams) = sqlFilesPathScopeClause(scope: scope, tableAlias: "f")
            let (metaWhere, metaParams) = sqlMetadataFilter(filters: filters, scopeKinds: scopeKinds, tableAlias: "f")
            guard let metaWhere else { return ("", " AND 0", []) }
            let extraMeta = (metaWhere == "1=1") ? "" : " AND (\(metaWhere))"
            return (" JOIN files f ON f.id = s.file", pathWhere + extraMeta, pathParams + metaParams)
        }
        if scopeKinds != nil || filters.hasMetadataFilters {
            let (metaWhere, metaParams) = sqlMetadataFilter(filters: filters, scopeKinds: scopeKinds, tableAlias: "f")
            guard let metaWhere else { return ("", " AND 0", []) }
            if metaWhere != "1=1" {
                return (" JOIN files f ON f.id = s.file", " AND (\(metaWhere))", metaParams)
            }
        }
        return ("", "", [])
    }

    /// Pre-filters SQLite `files` rows matching structured metadata filters (kind, ext, folder, mtime, size).
    /// Finder tags (`tag:`) are checked lazily on final candidates to avoid unnecessary filesystem xattr reads.
    private func matchingFileIDs(for filters: QueryFilters, scopeKinds: Set<FileKind>?, scopedIDs: Set<Int64>? = nil) throws -> Set<Int64> {
        let (whereSQL, params) = Self.sqlMetadataFilter(filters: filters, scopeKinds: scopeKinds)
        guard let whereSQL else { return [] }
        var fastFilters = filters
        fastFilters.tags = []
        fastFilters.excludedTerms = []
        fastFilters.exactPhrases = []

        var ids = Set<Int64>()
        try store.db.query("SELECT id, path, kind, mtime, size FROM files WHERE \(whereSQL)", params) { row in
            let id = row.int(0)
            if let scopedIDs, !scopedIDs.contains(id) { return }
            guard let path = Self.visiblePath(row.text(1)) else { return }
            let kind = FileKind(rawValue: row.text(2) ?? "") ?? .doc
            let modified = row.double(3)
            let size = row.int(4)
            if fastFilters.matches(path: path, fileKind: kind, modified: modified, size: size) {
                ids.insert(id)
            }
        }
        return ids
    }

    /// Builds a SQLite `WHERE` clause pushing `kind`, `mtime`, and `size` bounds directly into SQLite.
    /// Returns `(nil, [])` when the requested `kind:` filter cannot match any local SQLite `FileKind`.
    private static func sqlMetadataFilter(
        filters: QueryFilters,
        scopeKinds: Set<FileKind>?,
        tableAlias: String? = nil
    ) -> (String?, [SQLValue]) {
        let prefix = tableAlias.map { "\($0)." } ?? ""
        var clauses: [String] = ["1=1"]
        var params: [SQLValue] = []

        var allowedKinds = scopeKinds
        if !filters.kinds.isEmpty {
            let filterFileKinds = filters.kinds.reduce(into: Set<FileKind>()) { $0.formUnion($1.matchingLocalFileKinds) }
            if filterFileKinds.isEmpty { return (nil, []) }
            if let existing = allowedKinds {
                allowedKinds = existing.intersection(filterFileKinds)
            } else {
                allowedKinds = filterFileKinds
            }
            if allowedKinds?.isEmpty == true { return (nil, []) }
        }
        if let allowedKinds {
            if allowedKinds.isEmpty { return (nil, []) }
            let sorted = allowedKinds.map(\.rawValue).sorted()
            let placeholders = sorted.map { _ in "?" }.joined(separator: ",")
            clauses.append("\(prefix)kind IN (\(placeholders))")
            params.append(contentsOf: sorted.map { .text($0) })
        }

        for range in filters.modified {
            if let start = range.start {
                clauses.append(range.startInclusive ? "\(prefix)mtime >= ?" : "\(prefix)mtime > ?")
                params.append(.double(start))
            }
            if let end = range.end {
                clauses.append(range.endInclusive ? "\(prefix)mtime <= ?" : "\(prefix)mtime < ?")
                params.append(.double(end))
            }
        }

        for range in filters.sizes {
            if let minBytes = range.minBytes {
                clauses.append(range.minInclusive ? "\(prefix)size >= ?" : "\(prefix)size > ?")
                params.append(.int(minBytes))
            }
            if let maxBytes = range.maxBytes {
                clauses.append(range.maxInclusive ? "\(prefix)size <= ?" : "\(prefix)size < ?")
                params.append(.int(maxBytes))
            }
        }

        return (clauses.joined(separator: " AND "), params)
    }

    /// True if any FTS5 segment of `file` matches one of the negated `-terms`.
    private func fileMatchesExcludedTerms(file: Int64, excludedTerms: [String]) throws -> Bool {
        for raw in excludedTerms {
            let normalizedTerms = MultilingualSearchNormalizer.queryTerms(raw)
            guard !normalizedTerms.isEmpty else { continue }
            let phrase = normalizedTerms.map { "\"\($0)\"" }.joined(separator: " ")
            var matched = false
            try store.db.query("""
                SELECT 1 FROM fts JOIN segments s ON s.id = fts.rowid
                WHERE s.file = ? AND fts MATCH ? LIMIT 1
                """, [.int(file), .text(phrase)]) { _ in matched = true }
            if matched { return true }
        }
        return false
    }

    /// True if every quoted `"phrase"` appears in at least one FTS5 segment of `file`.
    private func fileMatchesExactPhrases(file: Int64, phrases: [String]) throws -> Bool {
        for phrase in phrases {
            let phraseTerms = MultilingualSearchNormalizer.queryTerms(phrase)
            guard !phraseTerms.isEmpty else { continue }
            let ftsPhrase = "\"" + phraseTerms.joined(separator: " ") + "\""
            var matched = false
            try store.db.query("""
                SELECT 1 FROM fts JOIN segments s ON s.id = fts.rowid
                WHERE s.file = ? AND fts MATCH ? LIMIT 1
                """, [.int(file), .text(ftsPhrase)]) { _ in matched = true }
            if !matched { return false }
        }
        return true
    }

    /// Segment-level search: returns the strongest matching segments across files (multiple passages from the same
    /// file may appear), preserving the exact same meaning + keyword scoring formula as `search`.
    private func searchPerSegment(_ parsed: ParsedSearchQuery, queryVector: [Float]?, kinds: Set<FileKind>?, limit: Int,
                                  zGate: Double, wordWeight: Double, prefixLast: Bool,
                                  scope: SearchScopePolicy? = nil) throws -> [SearchHit] {
        let clampedLimit = max(0, min(limit, 1000))
        guard clampedLimit > 0 else { return [] }
        if let scope, scope.isEmpty { return [] }
        let searchText = parsed.freeText
        let scopedIDs: Set<Int64>?
        if let scope {
            let authorized = try authorizedFileIDs(for: scope, scopeKinds: kinds)
            if authorized.isEmpty { return [] }
            scopedIDs = authorized
        } else {
            scopedIDs = nil
        }

        let prefilteredIDs: Set<Int64>?
        if parsed.hasMetadataFilters {
            let matching = try matchingFileIDs(for: parsed.filters, scopeKinds: kinds, scopedIDs: scopedIDs)
            if matching.isEmpty { return [] }
            prefilteredIDs = matching
        } else {
            prefilteredIDs = scopedIDs
        }
        let fileKind = self.fileKind
        let allowed = { (file: Int64) -> Bool in
            if let prefilteredIDs, !prefilteredIDs.contains(file) { return false }
            return kinds == nil || fileKind[file].map { kinds!.contains($0) } ?? false
        }

        var best: [Int64: (z: Double, cosine: Double, file: Int64)] = [:]
        if let query = queryVector, query.count == Vectors.dimension {
            if let scope {
                let sharded = try shardedVectors.scoreScoped(
                    query: query,
                    scope: scope,
                    limit: clampedLimit,
                    perSegment: true,
                    allowed: allowed
                )
                best = sharded.bySegment
            } else if !rowFile.isEmpty {
                let scores = score(query)
                let meaning = Self.meaning(scores, rowModality, setsScale: rowSetsScale)
                for row in 0..<scores.count where allowed(rowFile[row]) {
                    let z = meaning[row]
                    let seg = rowSegment[row]
                    if z > (best[seg]?.z ?? -.infinity) {
                        best[seg] = (z, Double(scores[row]), rowFile[row])
                    }
                }
            }
        }

        let terms = Self.terms(searchText)
        let identifier = isCode ? CodeLookup.identifier(searchText) : nil
        var words: [(file: Int64, segment: Int64, snippet: String?)] = []
        var coverage: [Int64: Double] = [:]
        var patterns = identifier.map { [CodeLookup.phrase($0)] } ?? Self.patterns(terms, prefixLast: prefixLast)
        if identifier == nil {
            patterns = try resolveUnindexedPatterns(terms: terms, patterns: patterns)
        }
        let maxWords = max(100, clampedLimit * 4)
        if !patterns.isEmpty {
            var seen = Set<Int64>()
            let (scopeJoin, scopeWhere, scopeParams) = Self.sqlScopeClause(
                scope: scope,
                authorizedIDs: prefilteredIDs,
                filters: parsed.filters,
                scopeKinds: kinds
            )
            let ftsLimit = max(1000, maxWords * 4)
            try store.db.query("""
                SELECT s.file, s.id, snippet(fts, 1, '«', '»', '…', 12), fts.original FROM fts
                JOIN segments s ON s.id = fts.rowid\(scopeJoin)
                WHERE fts MATCH ?\(scopeWhere) ORDER BY bm25(fts, 3.0, 1.0) LIMIT ?
                """, [.text(patterns.joined(separator: " OR "))] + scopeParams + [.int(Int64(ftsLimit))]) { row in
                let file = row.int(0)
                let seg = row.int(1)
                guard words.count < maxWords, allowed(file), seen.insert(seg).inserted else { return }
                let snippet = row.text(3).flatMap { SearchText.snippet($0, terms: terms) } ?? row.text(2)
                words.append((file, seg, snippet))
            }
            if !words.isEmpty {
                let segIDs = words.map { String($0.segment) }.joined(separator: ",")
                for pattern in patterns {
                    try store.db.query("""
                        SELECT DISTINCT s.id FROM fts JOIN segments s ON s.id = fts.rowid
                        WHERE fts MATCH ? AND s.id IN (\(segIDs))
                        """, [.text(pattern)]) { coverage[$0.int(0), default: 0] += 1 / Double(patterns.count) }
                }
            }
        }

        let lookup = Self.isLookup(terms) || identifier != nil
        let (meaningWeight, wordsWeight) = lookup ? (0.5, wordWeight * 2) : (1, wordWeight)
        let hinted = Self.kindHints(searchText)
        var candidates = Set(best.filter { $0.value.z >= zGate }.keys)
        var segmentFile: [Int64: Int64] = [:]
        for (seg, info) in best { segmentFile[seg] = info.file }
        for item in words { segmentFile[item.segment] = item.file }
        for (seg, share) in coverage where share >= 0.5 { candidates.insert(seg) }

        var scored: [Int64: Double] = [:]
        for seg in candidates {
            guard let file = segmentFile[seg] else { continue }
            var score = meaningWeight * max(best[seg]?.z ?? 0, 0) + wordsWeight * pow(coverage[seg] ?? 0, 1.5)
            if let kind = fileKind[file], hinted.contains(kind) { score += 1 }
            scored[seg] = score
        }

        let wordRank = Dictionary(words.enumerated().map { ($0.element.segment, ($0.offset + 1, $0.element)) },
                                  uniquingKeysWith: { first, _ in first })
        var fileCache: [Int64: (path: String, kind: FileKind, modified: Double, size: Int64, info: [String: String])?] = [:]
        var hits: [SearchHit] = []
        for (segmentID, score) in scored.sorted(by: { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }) {
            guard hits.count < clampedLimit else { break }
            guard let file = segmentFile[segmentID] else { continue }
            if !parsed.filters.excludedTerms.isEmpty, try fileMatchesExcludedTerms(file: file, excludedTerms: parsed.filters.excludedTerms) {
                continue
            }
            if !parsed.filters.exactPhrases.isEmpty, try !fileMatchesExactPhrases(file: file, phrases: parsed.filters.exactPhrases) {
                continue
            }
            let fileMeta: (path: String, kind: FileKind, modified: Double, size: Int64, info: [String: String])?
            if let cached = fileCache[file] {
                fileMeta = cached
            } else {
                var fetched: (path: String, kind: FileKind, modified: Double, size: Int64, info: [String: String])?
                try store.db.query("SELECT path, kind, mtime, size, info FROM files WHERE id = ?", [.int(file)]) {
                    guard let visible = Self.visiblePath($0.text(0)) else { return }
                    let kind = FileKind(rawValue: $0.text(1) ?? "") ?? .doc
                    let modified = $0.double(2)
                    let size = $0.int(3)
                    var info: [String: String] = [:]
                    if let json = $0.text(4)?.data(using: .utf8) {
                        info = (try? JSONSerialization.jsonObject(with: json) as? [String: String]) ?? [:]
                    }
                    fetched = (visible, kind, modified, size, info)
                }
                fileCache[file] = fetched
                fileMeta = fetched
            }
            guard let fileMeta else { continue }
            if !parsed.filters.tags.isEmpty,
               !parsed.filters.matches(path: fileMeta.path, fileKind: fileMeta.kind, modified: fileMeta.modified, size: fileMeta.size) {
                continue
            }
            var segment = SegmentKind.name, loc: Double?, locEnd: Double?, storedExcerpt: String?
            try store.db.query("SELECT kind, loc, loc_end, excerpt FROM segments WHERE id = ?", [.int(segmentID)]) {
                segment = SegmentKind(rawValue: $0.text(0) ?? "") ?? .name
                loc = $0.isNull(1) ? nil : $0.double(1)
                locEnd = $0.isNull(2) ? nil : $0.double(2)
                storedExcerpt = $0.text(3)
            }
            let semantic = best[segmentID]
            let keyword = wordRank[segmentID]
            let snippet = keyword.flatMap { $0.1.snippet }.flatMap { $0.contains("«") ? excerpt($0, limit: 400) : nil }
            hits.append(SearchHit(path: fileMeta.path, kind: fileMeta.kind, score: score, z: semantic?.z,
                                  cosine: semantic?.cosine, keywordRank: keyword?.0, segment: segment,
                                  segmentID: segmentID, loc: loc, locEnd: locEnd,
                                  excerpt: snippet ?? storedExcerpt, modified: fileMeta.modified, size: fileMeta.size,
                                  info: fileMeta.info, focus: nil))
        }
        return hits
    }

    /// Code: the stretch to point at, and the line in it to open at. A name looked up points at the stretch that
    /// defines it, when one does (not the ones that call it). Otherwise the line is the first with the query's words,
    /// when they matched in this stretch; a match by meaning alone opens at the stretch's first line.
    private func codePlace(file: Int64, segment: Int64, identifier: [String]?, query: String, terms: [String],
                           wordsHere: Bool) throws -> (Int64, Double?) {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "()", with: "")
        if let identifier {
            var best: (segment: Int64, line: Int, strength: Int)?
            try store.db.query("""
                SELECT s.id, s.loc, coalesce(fts.original, fts.body) FROM fts JOIN segments s ON s.id = fts.rowid
                WHERE fts MATCH ? AND s.file = ? ORDER BY s.loc LIMIT 300
                """, [.text(CodeLookup.phrase(identifier)), .int(file)]) { row in
                guard best?.strength ?? 0 < 2, let text = row.text(2),
                      let found = CodeLookup.definition(of: name, in: text, first: Int(row.double(1))) else { return }
                if found.strength > (best?.strength ?? 0) { best = (row.int(0), found.line, found.strength) }
            }
            if let best { return (best.segment, Double(best.line)) }
        }
        guard wordsHere || identifier != nil, let text = try text(ofSegment: segment) else { return (segment, nil) }
        var first = 1
        try store.db.query("SELECT loc FROM segments WHERE id = ?", [.int(segment)]) { first = Int($0.double(0)) }
        let words = identifier == nil ? terms : [name.lowercased()]
        return (segment, CodeLookup.firstLine(with: words, in: text, first: first).map(Double.init))
    }

    /// Codes and IDs ("K7Q2LM", "TRX50") and long numbers ("4815162342": an order, a phone number) mean nothing to an
    /// embedding but everything to keyword search: a query made of them weighs words double and meaning half. Numbers
    /// count since 2026-10-09, when text of digits lost its vectors (`SearchText.hasWords`): a number in a data dump fell
    /// below unrelated meaning matches.
    static func isLookup(_ terms: [String]) -> Bool {
        !terms.isEmpty && terms.allSatisfy {
            $0.contains(where: \.isNumber) && ($0.contains(where: \.isLetter) || $0.count >= 4)
        }
    }

    /// How many of `hits` (best first) are strong: scoring at least `ratio` × the top hit. The rest pass the gates but
    /// trail far behind, and the app folds them under "weaker matches". On both evals (2026-10-07), 0.5 cut the list
    /// from 26.2 to 5.7 results per query and never folded an expected answer.
    public static func strongCount(_ hits: [SearchHit], ratio: Double = 0.5) -> Int {
        guard let top = hits.first?.score, top > 0 else { return hits.count }
        return hits.prefix { $0.score >= top * ratio }.count
    }

    /// Cosine similarity of `query` with every stored vector (all are L2-normalized): a matrix-vector product, done a
    /// block of rows at a time, each block turned into float32 first.
    private func score(_ query: [Float]) -> [Float] {
        let rows = rowFile.count
        var scores = [Float](repeating: 0, count: rows)
        guard let matrix, rows > 0 else { return scores }
        query.withUnsafeBufferPointer { query in
            scores.withUnsafeMutableBufferPointer { scores in
                var row = 0
                while row < rows {
                    let count = min(VectorStorage.blockRows, rows - row)
                    Vectors.floats(fromHalf: matrix.halves + row * Vectors.dimension, count: count * Vectors.dimension,
                                   to: matrix.block)
                    // (count × 768) · (768 × 1)
                    Vectors.scores(of: matrix.block, count: count, query: query.baseAddress!,
                                   into: scores.baseAddress! + row)
                    row += count
                }
            }
        }
        return scores
    }

    /// This query's meaning scores: each vector's cosine similarity minus the average of its modality (text, image and
    /// audio vectors can sit at slightly different levels for the same query), in standard deviations of all of them
    /// together. Within a modality that's the model's own order. Scaling each modality by its own deviation instead
    /// inflated the narrow ones and buried PDF pages under pictures (2026-10-08, on the three evals: 91 → 94 of 105
    /// queries with the right answer first).
    ///
    /// The scale (the averages and the deviation) comes from the vectors in `setsScale` (all by default): `search` leaves
    /// out the later pages of long files, which are scored on it but don't move it. A book's hundreds of pages pulled the
    /// text average down for every query, and documents rose over screenshots everywhere (2026-10-09, the testbed's long
    /// files finished: real eval 24 → 22 of 26 first; 24 with the scale kept).
    static func meaning(_ scores: [Float], _ modality: [Modality], setsScale: [Bool]? = nil) -> [Double] {
        let means = modalityMeans(scores, modality, setsScale: setsScale)
        let centered = zip(scores, modality).map { Double($0) - means[$1, default: 0] }
        var count = 0.0, sum = 0.0
        for row in centered.indices where setsScale?[row] ?? true {
            count += 1
            sum += centered[row]
        }
        let mean = sum / max(count, 1)
        var squares = 0.0
        for row in centered.indices where setsScale?[row] ?? true {
            squares += (centered[row] - mean) * (centered[row] - mean)
        }
        let deviation = max((squares / max(count, 1)).squareRoot(), 0.02)
        return centered.map { ($0 - mean) / deviation }
    }

    /// The average score of each modality for this query. Small groups (< 20 vectors) take the average of all.
    static func modalityMeans(_ scores: [Float], _ modality: [Modality], setsScale: [Bool]? = nil) -> [Modality: Double] {
        var sum: [Modality: Double] = [:], count: [Modality: Int] = [:]
        for row in scores.indices where setsScale?[row] ?? true {
            sum[modality[row], default: 0] += Double(scores[row])
            count[modality[row], default: 0] += 1
        }
        let all = sum.values.reduce(0, +) / Double(max(count.values.reduce(0, +), 1))
        var out: [Modality: Double] = [:]
        for modality in Modality.allCases {
            if let n = count[modality], n >= 20 {
                out[modality] = sum[modality]! / Double(n)
            } else {
                out[modality] = all
            }
        }
        return out
    }

    /// The text of a page, a document's passage or a screenshot's OCR, as it's written: the preview shows the part of a
    /// document that matched.
    public func text(ofSegment id: Int64) throws -> String? {
        var text: String?
        try store.db.query("""
            SELECT f.path, coalesce(fts.original, fts.body) FROM fts
            JOIN segments s ON s.id = fts.rowid JOIN files f ON f.id = s.file
            WHERE fts.rowid = ?
            """, [.int(id)]) {
            if Self.visiblePath($0.text(0)) != nil { text = $0.text(1) }
        }
        return text
    }

    /// Batch text lookup for multiple segment IDs in a single SQLite round-trip (respecting secret-path filtering,
    /// optional `scope` re-verification, and optional segment->path ownership verification against concurrent rowid reuse).
    public func texts(ofSegments ids: [Int64], scope: SearchScopePolicy? = nil, expectedPathsBySegment: [Int64: String]? = nil) throws -> [Int64: String] {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [:] }
        if let scope, scope.isEmpty { return [:] }
        var out: [Int64: String] = [:]
        // Chunk by 500 to stay comfortably below SQLite's bind parameter limit.
        var start = 0
        while start < unique.count {
            let chunk = Array(unique[start..<min(start + 500, unique.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            try store.db.query("""
                SELECT fts.rowid, f.path, coalesce(fts.original, fts.body) FROM fts
                JOIN segments s ON s.id = fts.rowid JOIN files f ON f.id = s.file
                WHERE fts.rowid IN (\(placeholders))
                """, chunk.map { .int($0) }) { row in
                let segID = row.int(0)
                guard let visible = Self.visiblePath(row.text(1)) else { return }
                if let scope, !scope.includes(visible) { return }
                if let expected = expectedPathsBySegment?[segID], expected != visible { return }
                if let body = row.text(2) {
                    out[segID] = body
                }
            }
            start += 500
        }
        return out
    }

    /// One bounded segment passage loaded for drill-down context reading (`perglasses_read_context`).
    public struct SegmentContextRecord: Sendable {
        public let path: String
        public let fileKind: FileKind
        public let segmentID: Int64
        public let loc: Double?
        public let locEnd: Double?
        public let modified: Double
        public let size: Int64
        public let excerpt: String?
        public let text: String
    }

    /// Loads ordered text passages for a single file path, optionally filtered by `segmentIDs` or `pageRange`,
    /// strictly enforcing `Rules.isSecret` and `SearchScopePolicy`.
    public func segments(
        forPath path: String,
        segmentIDs: [Int64]? = nil,
        pageRange: ClosedRange<Int>? = nil,
        scope: SearchScopePolicy
    ) throws -> [SegmentContextRecord] {
        guard !scope.isEmpty,
              let visible = Self.visiblePath(path),
              scope.includes(visible) else {
            return []
        }
        let realPath = FolderSelection.realPath(visible)
        let candidatePaths = Array(Set([visible, (visible as NSString).standardizingPath, realPath]))
        let placeholders = candidatePaths.map { _ in "?" }.joined(separator: ",")
        var sql = """
            SELECT f.path, f.kind, s.id, s.loc, s.loc_end, f.mtime, f.size, s.excerpt, coalesce(fts.original, fts.body, s.excerpt, '')
            FROM segments s
            JOIN files f ON f.id = s.file
            LEFT JOIN fts ON fts.rowid = s.id
            WHERE f.path IN (\(placeholders)) AND s.kind != 'name'
            """
        var binds: [SQLValue] = candidatePaths.map { .text($0) }
        if let segmentIDs, !segmentIDs.isEmpty {
            let uniqueIDs = Array(Set(segmentIDs))
            let segPlaceholders = uniqueIDs.map { _ in "?" }.joined(separator: ",")
            sql += " AND s.id IN (\(segPlaceholders))"
            binds.append(contentsOf: uniqueIDs.map { .int($0) })
        }
        if let pageRange {
            sql += " AND s.loc IS NOT NULL AND s.loc >= ? AND s.loc <= ?"
            binds.append(.double(Double(pageRange.lowerBound)))
            binds.append(.double(Double(pageRange.upperBound)))
        }
        sql += " ORDER BY COALESCE(s.loc, 0) ASC, s.id ASC"

        var records: [SegmentContextRecord] = []
        try store.db.query(sql, binds) { row in
            guard let rowPath = Self.visiblePath(row.text(0)), scope.includes(rowPath) else { return }
            let kind = FileKind(rawValue: row.text(1) ?? "") ?? .doc
            let segID = row.int(2)
            let loc = row.isNull(3) ? nil : row.double(3)
            let locEnd = row.isNull(4) ? nil : row.double(4)
            let mtime = row.double(5)
            let size = row.int(6)
            let excerpt = row.text(7)
            let body = row.text(8) ?? ""
            records.append(SegmentContextRecord(
                path: rowPath,
                fileKind: kind,
                segmentID: segID,
                loc: loc,
                locEnd: locEnd,
                modified: mtime,
                size: size,
                excerpt: excerpt,
                text: body
            ))
        }
        return records
    }

    /// Older helpers or restored rows can predate the exclusion policy.
    private static func visiblePath(_ path: String?) -> String? {
        guard let path, !path.isEmpty, !Rules.isSecret((path as NSString).lastPathComponent) else { return nil }
        return path
    }

    static let stopwords: Set<String> = [
        "a", "an", "the", "of", "in", "on", "at", "to", "for", "with", "and", "or", "my", "me", "that", "this",
        "these", "those", "from", "about", "where", "what", "which", "who", "when", "is", "was", "are", "were", "be",
        "it", "its", "some", "any", "find", "show", "file", "files", "photo", "photos", "picture", "image", "images",
        "screenshot", "screenshots", "video", "videos", "pdf", "document", "documents", "recording",
    ]

    /// The content words of a query, normalized and script-segmented (`MultilingualSearchNormalizer`).
    /// Kind words ("screenshot", "video") and stopwords are dropped: they describe what to look for, not what's in it.
    public static func terms(_ text: String) -> [String] {
        MultilingualSearchNormalizer.queryTerms(text).filter { !stopwords.contains($0) }
    }

    /// FTS5 patterns for the query's words: quoted, and as a prefix for the last word while it's being typed.
    /// `search` makes a word that's in no file a prefix too (or a bigram phrase for unsegmented CJK/Kana substrings).
    static func patterns(_ terms: [String], prefixLast: Bool) -> [String] {
        terms.enumerated().map { index, term in
            let prefix = prefixLast && index == terms.count - 1
            return "\"\(term)\"" + (prefix ? "*" : "")
        }
    }

    /// Resolves unindexed query terms:
    /// - Space-free CJK/Kana terms of >= 3 chars not indexed verbatim fall back to adjacent bigram phrase matching
    ///   (`"\"bg1\" \"bg2\""`) so arbitrary substrings spanning `NLTokenizer` boundaries still match precisely.
    /// - Non-indexed words of >= 3 chars (or >= 2 Hangul syllables for Korean particle-attached nouns like `카톡방`)
    ///   expand to prefix matching (`"word"*`), while 2-letter ASCII terms stay whole (`"gr"` never matches `"Grok4"`).
    private func resolveUnindexedPatterns(terms: [String], patterns initialPatterns: [String]) throws -> [String] {
        var resolved = initialPatterns
        for index in terms.indices {
            let term = terms[index]
            let isCJKOrKana = MultilingualSearchNormalizer.containsHanOrKana(term)
            let isHangul = MultilingualSearchNormalizer.containsHangul(term)
            if isCJKOrKana && term.count >= 3 {
                let exactPattern = "\"\(term)\""
                if try !isIndexed(exactPattern) {
                    let bigrams = MultilingualSearchNormalizer.cjkBigrams(of: term)
                    if !bigrams.isEmpty {
                        let bigramPhrase = bigrams.map { "\"\($0)\"" }.joined(separator: " ")
                        if try isIndexed(bigramPhrase) {
                            resolved[index] = bigramPhrase
                            continue
                        }
                    }
                }
            }
            guard !resolved[index].hasSuffix("*") else { continue }
            let minPrefixLen = isHangul ? 2 : 3
            if term.count >= minPrefixLen {
                if try !isIndexed(resolved[index]) {
                    resolved[index] += "*"
                }
            }
        }
        return resolved
    }

    /// Whether keyword search finds `pattern` in any file.
    private func isIndexed(_ pattern: String) throws -> Bool {
        var found = false
        try store.db.query("SELECT 1 FROM fts WHERE fts MATCH ? LIMIT 1", [.text(pattern)]) { _ in found = true }
        return found
    }

    /// The query's words as an FTS5 OR-query.
    public static func ftsQuery(_ text: String, prefixLast: Bool = false) -> String? {
        let words = terms(text)
        guard !words.isEmpty else { return nil }
        return patterns(words, prefixLast: prefixLast).joined(separator: " OR ")
    }

    static let kindWords: [String: FileKind] = [
        "screenshot": .screenshot, "screenshots": .screenshot, "photo": .image, "photos": .image, "picture": .image,
        "pictures": .image, "image": .image, "images": .image, "pdf": .pdf, "pdfs": .pdf, "paper": .pdf,
        "papers": .pdf, "document": .doc, "documents": .doc, "note": .doc, "notes": .doc, "video": .video,
        "videos": .video, "clip": .video, "movie": .video, "audio": .audio, "song": .audio, "podcast": .audio,
        "voice": .audio, "sound": .audio,
    ]

    /// Kinds the query asks for ("…in a video", "screenshot of…"): a soft boost, not a filter.
    static func kindHints(_ text: String) -> Set<FileKind> {
        Set(MultilingualSearchNormalizer.queryTerms(text).compactMap { kindWords[$0] })
    }
}
