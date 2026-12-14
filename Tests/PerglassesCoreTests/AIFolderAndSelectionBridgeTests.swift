import Foundation
import Testing
@testable import PerglassesCore

@Suite("AI Folders (Schema v7), ActiveSelection Bridge & Observe Context Retrieval")
struct AIFolderAndSelectionBridgeTests {
    private func makeFixtureDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesAIFolder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeIndexedDoc(
        store: IndexStore,
        at url: URL,
        inode: UInt64,
        pages: [(loc: Double, text: String)]
    ) throws -> (fileID: Int64, segmentIDs: [Int64]) {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let combined = pages.map(\.text).joined(separator: "\n")
        try Data(combined.utf8).write(to: url)
        let candidate = Candidate(
            path: url.path,
            kind: .pdf,
            size: Int64(combined.utf8.count),
            mtime: Date().timeIntervalSince1970,
            inode: inode,
            device: 1
        )
        let fileID = try store.insert(candidate)
        for page in pages {
            try store.addSegment(
                file: fileID,
                kind: .page,
                modality: .none,
                loc: page.loc,
                excerpt: String(page.text.prefix(120)),
                text: page.text,
                vector: nil
            )
        }
        try store.finish(fileID, state: "done")
        var segIDs: [Int64] = []
        try store.db.query("SELECT id FROM segments WHERE file = ? AND kind != 'name' ORDER BY id ASC", [.int(fileID)]) {
            segIDs.append($0.int(0))
        }
        return (fileID, segIDs)
    }

    @Test("AIFolder CRUD, search, and duplicate-name upsert in IndexStore v7")
    func aiFolderCRUDAndSearch() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try IndexStore(directory: root.appendingPathComponent("index"))

        let created = try store.saveAIFolder(AIFolder(
            name: "Q4 Invoices",
            mode: .hybrid,
            query: "invoice vendor tax",
            pinnedPaths: ["/tmp/a.pdf", "/tmp/b.pdf", "/tmp/a.pdf"]
        ))
        #expect(created.pinnedPaths.count == 2)

        let fetched = try store.aiFolder(id: created.id)
        #expect(fetched?.name == "Q4 Invoices")
        #expect(fetched?.mode == .hybrid)

        let byName = try store.aiFolder(named: "q4 invoices")
        #expect(byName?.id == created.id)

        let matched = try store.searchAIFolders(matching: "vendor")
        #expect(matched.count == 1)
        #expect(matched.first?.id == created.id)

        // Updating by duplicate name upserts cleanly without throwing UNIQUE constraint error
        let updated = try store.saveAIFolder(AIFolder(
            name: "Q4 Invoices",
            mode: .pinned,
            query: "invoice",
            pinnedPaths: ["/tmp/c.pdf"]
        ))
        #expect(updated.id == created.id)
        #expect(updated.mode == .pinned)
        #expect(updated.pinnedPaths == ["/tmp/c.pdf"])

        try store.deleteAIFolder(id: created.id)
        #expect(try store.aiFolders().isEmpty)
    }

    @Test("QueryFilterParser parses kind:aifolder, 类型:智能文件夹, and in:@<name>")
    func queryFilterParserSupportsAIFolders() {
        let parsedKind = QueryFilterParser.parse("kind:aifolder quarterly")
        #expect(parsedKind.filters.kinds == [.aiFolder])
        #expect(parsedKind.freeText == "quarterly")

        let parsedCJK = QueryFilterParser.parse("类型:智能文件夹 发票")
        #expect(parsedCJK.filters.kinds == [.aiFolder])
        #expect(parsedCJK.freeText == "发票")

        let parsedIn = QueryFilterParser.parse("in:@Q4Invoices revenue")
        #expect(parsedIn.filters.folders == [.aiFolder(id: nil, name: "Q4Invoices")])
        #expect(parsedIn.freeText == "revenue")
    }

    @Test("ObserveService scopes search to AI Folder pinned paths while staying fail-closed")
    func observeServiceScopingWithAIFolderRemainsFailClosed() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index")
        let allowedDir = root.appendingPathComponent("allowed")
        let outsideDir = root.appendingPathComponent("outside")
        let store = try IndexStore(directory: indexDir)

        let docA = allowedDir.appendingPathComponent("alpha-contract.pdf")
        let docB = allowedDir.appendingPathComponent("beta-contract.pdf")
        let docOut = outsideDir.appendingPathComponent("secret-contract.pdf")

        _ = try writeIndexedDoc(store: store, at: docA, inode: 1, pages: [(1, "aurora nebula contract clause alpha")])
        _ = try writeIndexedDoc(store: store, at: docB, inode: 2, pages: [(1, "aurora nebula contract clause beta")])
        _ = try writeIndexedDoc(store: store, at: docOut, inode: 3, pages: [(1, "aurora nebula contract clause outside")])

        // Pin docA (in-scope) and docOut (out-of-scope); docB is NOT pinned.
        let folder = try store.saveAIFolder(AIFolder(
            name: "AuroraContracts",
            mode: .pinned,
            query: "aurora nebula",
            pinnedPaths: [docA.path, docOut.path]
        ))

        let observe = ObserveService(indexDirectory: indexDir, approvedRoots: [allowedDir.path])
        let resp = try observe.search(ObserveRequest(query: "aurora nebula", limit: 10, aiFolderID: folder.id))
        #expect(resp.ok == true)
        #expect(resp.hits.count == 1)
        #expect(resp.hits.first?.hit.path == docA.path)
    }

    @Test("ActiveSearchContextStore writes 0600 permissions and ObserveService.getSelection enforces scope & budgets")
    func activeSelectionBridgeAndGetSelection() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index")
        let allowedDir = root.appendingPathComponent("allowed")
        let outsideDir = root.appendingPathComponent("outside")
        let store = try IndexStore(directory: indexDir)

        let docA = allowedDir.appendingPathComponent("report-a.pdf")
        let docB = allowedDir.appendingPathComponent("report-b.pdf")
        let docOut = outsideDir.appendingPathComponent("outside.pdf")

        let (_, segsA) = try writeIndexedDoc(store: store, at: docA, inode: 10, pages: [(1, "Quarterly revenue grew 42% in EMEA region.")])
        let (_, segsB) = try writeIndexedDoc(store: store, at: docB, inode: 11, pages: [(2, "APAC infrastructure latency fell to 12ms.")])
        let (_, segsOut) = try writeIndexedDoc(store: store, at: docOut, inode: 12, pages: [(1, "TOP SECRET OUTSIDE ROOT")])

        let gen = try store.indexGenID()
        let snapshot = ActiveSearchContext(
            sessionID: "sess-123",
            surface: "deep_search",
            query: "quarterly revenue",
            indexGenID: gen,
            selectedItems: [
                ActiveSearchItem(path: docA.path, fileKind: "pdf", segmentID: segsA[0], loc: 1, excerpt: "Quarterly revenue"),
                ActiveSearchItem(path: docOut.path, fileKind: "pdf", segmentID: segsOut[0], loc: 1, excerpt: "TOP SECRET"),
            ],
            allResultItems: [
                ActiveSearchItem(path: docA.path, fileKind: "pdf", segmentID: segsA[0], loc: 1, excerpt: "Quarterly revenue"),
                ActiveSearchItem(path: docB.path, fileKind: "pdf", segmentID: segsB[0], loc: 2, excerpt: "APAC latency"),
                ActiveSearchItem(path: docOut.path, fileKind: "pdf", segmentID: segsOut[0], loc: 1, excerpt: "TOP SECRET"),
            ],
            deepRelations: [ActiveSearchRelation(subject: "EMEA", relation: "grew", object: "42%", evidenceIDs: [1])]
        )
        try ActiveSearchContextStore.write(snapshot, to: indexDir)

        // Verify strict 0600 permissions
        let attrs = try FileManager.default.attributesOfItem(atPath: ActiveSearchContextStore.fileURL(in: indexDir).path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let observe = ObserveService(indexDirectory: indexDir, approvedRoots: [allowedDir.path])

        // Selected scope returns ONLY docA (docOut is stripped fail-closed!)
        let selResp = try observe.getSelection(ObserveSelectionRequest(scope: .selected, sessionID: "sess-123"))
        #expect(selResp.ok == true)
        #expect(selResp.sessionID == "sess-123")
        #expect(selResp.surface == "deep_search")
        #expect(selResp.items.count == 1)
        #expect(selResp.items.first?.path == docA.path)
        #expect(selResp.items.first?.text?.contains("42%") == true)
        #expect(selResp.deepRelations.count == 1)

        // All scope returns docA + docB, never docOut
        let allResp = try observe.getSelection(ObserveSelectionRequest(scope: .all, sessionID: "sess-123"))
        #expect(allResp.ok == true)
        #expect(allResp.items.count == 2)
        #expect(Set(allResp.items.map(\.path)) == Set([docA.path, docB.path]))

        // Session mismatch returns structured error
        let badSess = try observe.getSelection(ObserveSelectionRequest(scope: .selected, sessionID: "wrong-session"))
        #expect(badSess.ok == false)
        #expect(badSess.errorCode == "session_mismatch")

        // Stale index_gen_id returns stale
        let stale = try observe.getSelection(ObserveSelectionRequest(scope: .selected, expectedIndexGenID: gen + 99))
        #expect(stale.ok == false)
        #expect(stale.errorCode == "stale")
    }

    @Test("ObserveService.readContext reads exact page_range and segment_ids fail-closed")
    func readContextReadsExactPagesFailClosed() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index")
        let allowedDir = root.appendingPathComponent("allowed")
        let outsideDir = root.appendingPathComponent("outside")
        let store = try IndexStore(directory: indexDir)

        let doc = allowedDir.appendingPathComponent("manual.pdf")
        let docOut = outsideDir.appendingPathComponent("forbidden.pdf")
        let (_, segs) = try writeIndexedDoc(store: store, at: doc, inode: 20, pages: [
            (1, "Page one introduction"),
            (2, "Page two architecture"),
            (3, "Page three deployment"),
            (4, "Page four appendix"),
        ])
        _ = try writeIndexedDoc(store: store, at: docOut, inode: 21, pages: [(1, "FORBIDDEN")])

        let observe = ObserveService(indexDirectory: indexDir, approvedRoots: [allowedDir.path])

        // Page range 2...3 returns only pages 2 and 3
        let rangeResp = try observe.readContext(ObserveReadContextRequest(
            items: [
                ObserveReadContextItemRequest(path: doc.path, pageRange: 2...3),
                ObserveReadContextItemRequest(path: docOut.path, pageRange: 1...2),
            ]
        ))
        #expect(rangeResp.ok == true)
        #expect(rangeResp.passages.count == 2)
        #expect(rangeResp.passages.map(\.loc) == [2.0, 3.0])
        #expect(rangeResp.passages[0].text.contains("architecture"))
        #expect(rangeResp.passages[1].text.contains("deployment"))

        // Explicit segment IDs
        let segResp = try observe.readContext(ObserveReadContextRequest(
            items: [ObserveReadContextItemRequest(path: doc.path, segmentIDs: [segs[3]])]
        ))
        #expect(segResp.ok == true)
        #expect(segResp.passages.count == 1)
        #expect(segResp.passages[0].text.contains("appendix"))
    }
}
