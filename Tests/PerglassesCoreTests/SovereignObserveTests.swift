import Foundation
import Testing
@testable import PerglassesCore

@Suite("Sovereign Observe: Fail-Closed Scope, Pre-Ranking Filter, Vector Hybrid & Freshness")
struct SovereignObserveTests {
    private func makeFixtureDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesObserve-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeIndexedDoc(
        store: IndexStore,
        at url: URL,
        inode: UInt64,
        text: String,
        vector: [Float]? = nil
    ) throws -> Int64 {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        let candidate = Candidate(
            path: url.path,
            kind: .doc,
            size: Int64(text.utf8.count),
            mtime: Date().timeIntervalSince1970,
            inode: inode,
            device: 1
        )
        let id = try store.insert(candidate)
        try store.addSegment(
            file: id,
            kind: .chunk,
            modality: vector == nil ? .none : .text,
            loc: 1,
            excerpt: String(text.prefix(120)),
            text: text,
            vector: vector
        )
        try store.finish(id, state: "done")
        return id
    }

    private func unitVector(hotIndex: Int) -> [Float] {
        var v = [Float](repeating: 0, count: Vectors.dimension)
        v[hotIndex % Vectors.dimension] = 1.0
        return v
    }

    @Test("Empty approvedRoots fails closed with 0 results and 0% cross-scope leakage")
    func emptyApprovedRootsFailsClosedWithZeroLeakage() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let docsDir = root.appendingPathComponent("docs", isDirectory: true)
        let store = try IndexStore(directory: indexDir)

        _ = try writeIndexedDoc(
            store: store,
            at: docsDir.appendingPathComponent("secret-roadmap.txt"),
            inode: 1,
            text: "sovereign architecture roadmap confidential memorandum"
        )

        // 1. Searcher with empty SearchScopePolicy returns 0 hits
        let searcher = try Searcher(store: store, loadVectors: false)
        let directHits = try searcher.search("sovereign architecture", queryVector: nil, limit: 20, scope: SearchScopePolicy(roots: []))
        #expect(directHits.isEmpty)

        // 2. ObserveService with empty approvedRoots returns 0 hits and marks scopeEmpty = true
        let observe = ObserveService(indexDirectory: indexDir, approvedRoots: [])
        let resp = try observe.search(ObserveRequest(query: "sovereign architecture", limit: 15))
        #expect(resp.ok == true)
        #expect(resp.scopeEmpty == true)
        #expect(resp.hits.isEmpty)
        #expect(resp.indexGenID > 0)

        // 3. Filter-only queries also fail closed when scope is empty
        let filterHits = try searcher.search("kind:doc", queryVector: nil, limit: 20, scope: SearchScopePolicy(roots: []))
        #expect(filterHits.isEmpty)
    }

    @Test("Pre-ranking scope filtering ensures 1,200 out-of-scope high-BM25 docs never starve in-scope hits")
    func preRankingScopeFilteringNeverStarvesInScopeHits() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        let allowedDir = root.appendingPathComponent("allowed", isDirectory: true)
        let excludedSubdir = allowedDir.appendingPathComponent("private", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: excludedSubdir, withIntermediateDirectories: true)

        let store = try IndexStore(directory: indexDir)

        // Insert 1,200 out-of-scope docs (exceeding the legacy LIMIT 1000 cap!) with high term frequency
        try store.db.transaction {
            for i in 1...1_200 {
                let path = outsideDir.appendingPathComponent("flood-\(i).txt").path
                let candidate = Candidate(path: path, kind: .doc, size: 120, mtime: 1000, inode: UInt64(i), device: 1)
                let fid = try store.insert(candidate)
                try store.addSegment(
                    file: fid,
                    kind: .chunk,
                    modality: .none,
                    loc: 1,
                    text: "quantum ledger quantum ledger quantum ledger quantum ledger flood \(i)"
                )
            }
        }
        // Insert an excluded-subfolder doc with high term frequency
        let excludedFile = excludedSubdir.appendingPathComponent("excluded-secret.txt")
        _ = try writeIndexedDoc(
            store: store,
            at: excludedFile,
            inode: 9_001,
            text: "quantum ledger quantum ledger excluded private record"
        )
        // Insert 1 modest in-scope doc
        let targetFile = allowedDir.appendingPathComponent("valid-note.txt")
        _ = try writeIndexedDoc(
            store: store,
            at: targetFile,
            inode: 9_002,
            text: "Brief mention of quantum ledger inside the authorized project folder."
        )

        let observe = ObserveService(
            indexDirectory: indexDir,
            approvedRoots: [allowedDir.path],
            excludedFolders: [excludedSubdir.path]
        )
        let resp = try observe.search(ObserveRequest(query: "quantum ledger", limit: 5))
        #expect(resp.ok == true)
        #expect(resp.scopeEmpty == false)
        #expect(resp.hits.count == 1)
        #expect(FolderSelection.realPath(resp.hits[0].hit.path) == FolderSelection.realPath(targetFile.path))

        // Verify perSegment mode also enforces pre-ranking scope with zero leakage
        let segResp = try observe.search(ObserveRequest(query: "quantum ledger", limit: 5, perSegment: true))
        #expect(segResp.hits.count == 1)
        #expect(FolderSelection.realPath(segResp.hits[0].hit.path) == FolderSelection.realPath(targetFile.path))
    }

    @Test("ObserveService enables real semantic vector search and falls back gracefully to BM25")
    func vectorHybridSearchOverObserveServiceAndGracefulBM25Fallback() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let allowedDir = root.appendingPathComponent("allowed", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        let store = try IndexStore(directory: indexDir)
        try store.setMeta("vector_source", "test-embedder-v1")

        let vecTarget = unitVector(hotIndex: 7)
        let targetDoc = allowedDir.appendingPathComponent("alpine-sunset.txt")
        _ = try writeIndexedDoc(
            store: store,
            at: targetDoc,
            inode: 1,
            text: "Crisp orange sky over high rocky ridge at dusk.",
            vector: vecTarget
        )
        // Add 25 orthogonal background docs inside allowedDir so z-score deviation is well-calibrated
        for i in 0..<25 {
            let bgDoc = allowedDir.appendingPathComponent("filler-\(i).txt")
            _ = try writeIndexedDoc(
                store: store,
                at: bgDoc,
                inode: UInt64(10 + i),
                text: "Routine accounting ledger entry number \(i).",
                vector: unitVector(hotIndex: 20 + i)
            )
        }
        // Add an identical-vector doc OUTSIDE approvedRoots — must NEVER leak!
        let outsideDoc = outsideDir.appendingPathComponent("out-of-scope-twin.txt")
        _ = try writeIndexedDoc(
            store: store,
            at: outsideDoc,
            inode: 99,
            text: "Out-of-scope identical vector document.",
            vector: vecTarget
        )

        // 1. Real vector search finds targetDoc even with ZERO keyword overlap ("mountain twilight")
        let vectorObserve = ObserveService(
            indexDirectory: indexDir,
            approvedRoots: [allowedDir.path],
            queryEmbedder: { query, _, expectedSource in
                #expect(expectedSource == "test-embedder-v1")
                return query.contains("twilight") ? vecTarget : nil
            }
        )
        let vecResp = try vectorObserve.search(ObserveRequest(query: "mountain twilight", limit: 5))
        #expect(vecResp.ok == true)
        #expect(vecResp.meaningUsed == true)
        #expect(vecResp.hits.count == 1)
        #expect(FolderSelection.realPath(vecResp.hits[0].hit.path) == FolderSelection.realPath(targetDoc.path))
        #expect((vecResp.hits[0].hit.cosine ?? 0) > 0.99)

        // 2. When embedder is unavailable (returns nil), gracefully falls back to BM25 FTS5
        let bm25Observe = ObserveService(
            indexDirectory: indexDir,
            approvedRoots: [allowedDir.path],
            queryEmbedder: { _, _, _ in nil }
        )
        let kwResp = try bm25Observe.search(ObserveRequest(query: "rocky ridge dusk", limit: 5))
        #expect(kwResp.ok == true)
        #expect(kwResp.meaningUsed == false)
        #expect(kwResp.hits.count == 1)
        #expect(FolderSelection.realPath(kwResp.hits[0].hit.path) == FolderSelection.realPath(targetDoc.path))
    }

    @Test("include_text caps default excerpts cleanly to prevent full-file exfiltration")
    func includeTextCapsDefaultExcerptToPreventExfiltration() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let docsDir = root.appendingPathComponent("docs", isDirectory: true)
        let store = try IndexStore(directory: indexDir)

        let hugeBody = "sovereign-marker " + String(repeating: "alpha beta gamma delta ", count: 900)
        #expect(hugeBody.count > 15_000)
        _ = try writeIndexedDoc(store: store, at: docsDir.appendingPathComponent("giant.txt"), inode: 1, text: hugeBody)

        let observe = ObserveService(indexDirectory: indexDir, approvedRoots: [docsDir.path])

        // Default cap (1200 chars)
        let defaultResp = try observe.search(ObserveRequest(query: "sovereign-marker", includeText: true))
        let first = try #require(defaultResp.hits.first)
        let excerpt = try #require(first.text)
        #expect(first.textTruncated == true)
        #expect(excerpt.count <= ObserveService.defaultMaxExcerptChars)
        #expect(excerpt.hasSuffix("…"))

        // Attempting to request 1,000,000 chars is still clamped to hardMaxExcerptChars (4000)
        let clampedResp = try observe.search(ObserveRequest(query: "sovereign-marker", includeText: true, maxExcerptChars: 1_000_000))
        let clampedText = try #require(clampedResp.hits.first?.text)
        #expect(clampedText.count <= ObserveService.hardMaxExcerptChars)
        #expect(clampedResp.hits.first?.textTruncated == true)

        // includeText: false omits segment text completely
        let noTextResp = try observe.search(ObserveRequest(query: "sovereign-marker", includeText: false))
        #expect(noTextResp.hits.first?.text == nil)
    }

    @Test("Monotonic indexGenID increments on mutations and returns stale error on mismatch")
    func indexGenIDIncrementsOnMutationsAndDetectsStale() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let docsDir = root.appendingPathComponent("docs", isDirectory: true)
        let store = try IndexStore(directory: indexDir)

        let g0 = try store.indexGenID()
        #expect(g0 == 0)

        let fileA = docsDir.appendingPathComponent("a.txt")
        let idA = try writeIndexedDoc(store: store, at: fileA, inode: 1, text: "epoch freshness baseline document")
        let g1 = try store.indexGenID()
        #expect(g1 > g0)

        let observe = ObserveService(indexDirectory: indexDir, approvedRoots: [docsDir.path])
        let firstResp = try observe.search(ObserveRequest(query: "epoch freshness"))
        #expect(firstResp.ok == true)
        #expect(firstResp.indexGenID == g1)

        // Matching expected_index_gen_id succeeds
        let matchingResp = try observe.search(ObserveRequest(query: "epoch freshness", expectedIndexGenID: g1))
        #expect(matchingResp.ok == true)
        #expect(matchingResp.indexGenID == g1)

        // Mutate the index (move, add, delete) -> indexGenID strictly increases
        let movedA = docsDir.appendingPathComponent("a-renamed.txt")
        try FileManager.default.moveItem(at: fileA, to: movedA)
        try store.move(idA, to: movedA.path)
        let g2 = try store.indexGenID()
        #expect(g2 > g1)

        // Passing outdated expected_index_gen_id fails cleanly with error_code = "stale"
        let staleResp = try observe.search(ObserveRequest(query: "epoch freshness", expectedIndexGenID: g1))
        #expect(staleResp.ok == false)
        #expect(staleResp.errorCode == "stale")
        #expect(staleResp.expectedIndexGenID == g1)
        #expect(staleResp.indexGenID == g2)
        #expect(staleResp.hits.isEmpty)

        // Delete increments indexGenID again
        try store.delete(idA)
        let g3 = try store.indexGenID()
        #expect(g3 > g2)
    }

    @Test("Caller-supplied roots can only narrow and NEVER widen approvedRoots")
    func callerRootsCanOnlyNarrowNeverWidenApprovedScope() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let approvedDir = root.appendingPathComponent("approved", isDirectory: true)
        let subA = approvedDir.appendingPathComponent("subA", isDirectory: true)
        let subB = approvedDir.appendingPathComponent("subB", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        let store = try IndexStore(directory: indexDir)

        _ = try writeIndexedDoc(store: store, at: subA.appendingPathComponent("a.txt"), inode: 1, text: "narrowing verification token")
        _ = try writeIndexedDoc(store: store, at: subB.appendingPathComponent("b.txt"), inode: 2, text: "narrowing verification token")
        _ = try writeIndexedDoc(store: store, at: outsideDir.appendingPathComponent("c.txt"), inode: 3, text: "narrowing verification token")

        let observe = ObserveService(indexDirectory: indexDir, approvedRoots: [approvedDir.path])

        // Narrowing to subA returns only subA
        let narrowed = try observe.search(ObserveRequest(query: "narrowing verification", callerRoots: [subA.path]))
        #expect(narrowed.hits.count == 1)
        #expect(narrowed.hits[0].hit.path.hasSuffix("a.txt"))

        // Attempting to widen to outsideDir returns 0 hits (fail closed!)
        let widened = try observe.search(ObserveRequest(query: "narrowing verification", callerRoots: [outsideDir.path]))
        #expect(widened.scopeEmpty == true)
        #expect(widened.hits.isEmpty)

        // Explicit empty callerRoots returns 0 hits
        let emptyCaller = try observe.search(ObserveRequest(query: "narrowing verification", callerRoots: []))
        #expect(emptyCaller.scopeEmpty == true)
        #expect(emptyCaller.hits.isEmpty)
    }

    @Test("Forge P0-2: Caller root narrowing CANNOT reopen excluded directories or their subfolders")
    func callerRootNarrowingCannotReopenExcludedDirectories() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let approvedDir = root.appendingPathComponent("approved", isDirectory: true)
        let excludedDir = approvedDir.appendingPathComponent("private", isDirectory: true)
        let excludedSub = excludedDir.appendingPathComponent("vault", isDirectory: true)
        let store = try IndexStore(directory: indexDir)

        _ = try writeIndexedDoc(store: store, at: approvedDir.appendingPathComponent("public.txt"), inode: 1, text: "exclusion bypass marker")
        _ = try writeIndexedDoc(store: store, at: excludedDir.appendingPathComponent("secret1.txt"), inode: 2, text: "exclusion bypass marker")
        _ = try writeIndexedDoc(store: store, at: excludedSub.appendingPathComponent("secret2.txt"), inode: 3, text: "exclusion bypass marker")

        let observe = ObserveService(
            indexDirectory: indexDir,
            approvedRoots: [approvedDir.path],
            excludedFolders: [excludedDir.path]
        )

        // Baseline search sees only public.txt
        let base = try observe.search(ObserveRequest(query: "exclusion bypass marker"))
        #expect(base.hits.count == 1)
        #expect(base.hits[0].hit.path.hasSuffix("public.txt"))

        // Narrowing directly to excludedDir or excludedDir/vault MUST fail closed with 0 hits!
        let directExcluded = try observe.search(ObserveRequest(query: "exclusion bypass marker", callerRoots: [excludedDir.path]))
        #expect(directExcluded.scopeEmpty == true)
        #expect(directExcluded.hits.isEmpty)

        let nestedExcluded = try observe.search(ObserveRequest(query: "exclusion bypass marker", callerRoots: [excludedSub.path]))
        #expect(nestedExcluded.scopeEmpty == true)
        #expect(nestedExcluded.hits.isEmpty)
    }

    @Test("Forge P0-3: Segment text fetch re-verifies scope and ranked path ownership against rowid reuse")
    func segmentTextFetchRejectsOutOfScopeAndReusedPaths() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let approvedDir = root.appendingPathComponent("approved", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        let store = try IndexStore(directory: indexDir)

        let approvedFile = approvedDir.appendingPathComponent("ok.txt")
        let outsideFile = outsideDir.appendingPathComponent("secret.txt")
        let okID = try writeIndexedDoc(store: store, at: approvedFile, inode: 1, text: "authorized document body")
        let secretID = try writeIndexedDoc(store: store, at: outsideFile, inode: 2, text: "confidential out of scope body")

        var okSeg: Int64 = 0
        var secretSeg: Int64 = 0
        try store.db.query("SELECT id FROM segments WHERE file = ? AND kind = 'chunk' LIMIT 1", [.int(okID)]) { okSeg = $0.int(0) }
        try store.db.query("SELECT id FROM segments WHERE file = ? AND kind = 'chunk' LIMIT 1", [.int(secretID)]) { secretSeg = $0.int(0) }

        let searcher = try Searcher(store: store, loadVectors: false)
        let scope = SearchScopePolicy(roots: [approvedDir.path])

        // Out-of-scope segment MUST be dropped even when passed directly to `texts(ofSegments:scope:)`
        let scopedTexts = try searcher.texts(
            ofSegments: [okSeg, secretSeg],
            scope: scope,
            expectedPathsBySegment: [okSeg: approvedFile.path, secretSeg: approvedFile.path]
        )
        #expect(scopedTexts[okSeg]?.contains("authorized document body") == true)
        #expect(scopedTexts[secretSeg] == nil)

        // Mismatched expected path (simulating concurrent delete + rowid reuse to another file) MUST also be dropped!
        let mismatchedTexts = try searcher.texts(
            ofSegments: [okSeg],
            scope: scope,
            expectedPathsBySegment: [okSeg: approvedDir.appendingPathComponent("different.txt").path]
        )
        #expect(mismatchedTexts[okSeg] == nil)
    }

    @Test("Forge P1-5: Scoped keyword ranking with >500 authorized files still pushes kind filter before BM25 LIMIT")
    func scopedKeywordSearchOver500FilesNeverStarvesAuthorizedKind() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let docsDir = root.appendingPathComponent("docs", isDirectory: true)
        let store = try IndexStore(directory: indexDir)

        // Insert 550 high-frequency `.photo` files + 1 `.doc` file inside the same approved root.
        // Because authorized count > 500, Searcher uses the `files` SQL join path instead of `IN (...)`.
        try store.db.transaction {
            for i in 1...550 {
                let p = docsDir.appendingPathComponent("img-\(i).jpg").path
                let fid = try store.insert(Candidate(path: p, kind: .image, size: 100, mtime: 1_800_000_000, inode: UInt64(i), device: 1))
                try store.addSegment(
                    file: fid,
                    kind: .ocr,
                    modality: .none,
                    loc: nil,
                    text: "starvationtoken starvationtoken starvationtoken starvationtoken",
                    vector: nil
                )
                try store.finish(fid, state: "done")
            }
            let targetPath = docsDir.appendingPathComponent("needle.txt").path
            let docID = try store.insert(Candidate(path: targetPath, kind: .doc, size: 100, mtime: 1_800_000_000, inode: 9_999, device: 1))
            try store.addSegment(
                file: docID,
                kind: .chunk,
                modality: .none,
                loc: 0,
                text: "single mention of starvationtoken in authorized document",
                vector: nil
            )
            try store.finish(docID, state: "done")
        }

        let searcher = try Searcher(store: store, loadVectors: false)
        let scope = SearchScopePolicy(roots: [docsDir.path], requireExistingFile: false)
        let hits = try searcher.search("starvationtoken", queryVector: nil, kinds: [.doc], limit: 5, scope: scope)
        #expect(hits.count == 1)
        #expect(hits[0].path.hasSuffix("needle.txt"))
        #expect(hits[0].kind == .doc)
    }

    @Test("Forge P1-4: ObserveService checks code index generation independently from main index")
    func codeAndMainIndexFreshnessAreIndependent() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let docsDir = root.appendingPathComponent("docs", isDirectory: true)
        let codeDir = root.appendingPathComponent("code", isDirectory: true)

        let mainStore = try IndexStore(directory: indexDir, file: IndexStore.mainFile)
        let codeStore = try IndexStore(directory: indexDir, file: IndexStore.codeFile)
        _ = try writeIndexedDoc(store: mainStore, at: docsDir.appendingPathComponent("note.txt"), inode: 1, text: "main note")
        _ = try writeIndexedDoc(store: codeStore, at: codeDir.appendingPathComponent("main.swift"), inode: 2, text: "func alpha() {}")
        let codeGen1 = try codeStore.indexGenID()
        let mainGen1 = try mainStore.indexGenID()

        let observe = ObserveService(indexDirectory: indexDir, approvedRoots: [docsDir.path], approvedCodeRoots: [codeDir.path])
        #expect(try observe.checkFreshness(expectedIndexGenID: mainGen1, code: false).matches == true)
        #expect(try observe.checkFreshness(expectedIndexGenID: codeGen1, code: true).matches == true)

        // Mutate ONLY codeStore -> code freshness fails while main freshness stays valid
        _ = try writeIndexedDoc(store: codeStore, at: codeDir.appendingPathComponent("beta.swift"), inode: 3, text: "func beta() {}")
        #expect(try observe.checkFreshness(expectedIndexGenID: mainGen1, code: false).matches == true)
        let codeFresh = try observe.checkFreshness(expectedIndexGenID: codeGen1, code: true)
        #expect(codeFresh.matches == false)
        #expect(codeFresh.currentIndexGenID > codeGen1)
    }
}
