import Foundation
import Testing
@testable import PerglassesCore

@Suite struct SearchServiceExtensionTests {
    @Test func perSegmentSearchReturnsMultiplePassagesFromSameFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesPerSegmentTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfPath = dir.appendingPathComponent("design.pdf").path
        try Data("stub".utf8).write(to: URL(fileURLWithPath: pdfPath))

        let store = try IndexStore(directory: dir)
        let fileID = try store.insert(Candidate(path: pdfPath, kind: .pdf, size: 120, mtime: 10, inode: 1, device: 1))
        try store.addSegment(
            file: fileID,
            kind: .page,
            modality: .text,
            loc: 2,
            text: "Perglasses uses EmbeddingGemma for on-device multimodal search."
        )
        let seg1 = store.db.lastInsertID
        try store.addSegment(
            file: fileID,
            kind: .page,
            modality: .text,
            loc: 7,
            text: "Perglasses pairs with XAG for multi-hop evidence chains."
        )
        let seg2 = store.db.lastInsertID

        let searcher = try Searcher(store: store, loadVectors: false)

        let perFileHits = try searcher.search("Perglasses", queryVector: nil, limit: 10, perSegment: false)
        #expect(perFileHits.count == 1)

        let perSegmentHits = try searcher.search("Perglasses", queryVector: nil, limit: 10, perSegment: true)
        #expect(perSegmentHits.count == 2)
        let segIDs = Set(perSegmentHits.map(\.segmentID))
        #expect(segIDs == Set([seg1, seg2]))

        let texts = try searcher.texts(ofSegments: [seg1, seg2])
        #expect(texts[seg1]?.contains("EmbeddingGemma") == true)
        #expect(texts[seg2]?.contains("multi-hop") == true)
    }

    @Test func batchTextsFiltersOutSecretFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesBatchTextsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let publicFile = dir.appendingPathComponent("notes.txt").path
        let secretFile = dir.appendingPathComponent(".env").path
        try Data("public".utf8).write(to: URL(fileURLWithPath: publicFile))
        try Data("secret".utf8).write(to: URL(fileURLWithPath: secretFile))

        let store = try IndexStore(directory: dir)
        let pubID = try store.insert(Candidate(path: publicFile, kind: .doc, size: 10, mtime: 1, inode: 1, device: 1))
        try store.addSegment(file: pubID, kind: .chunk, modality: .text, loc: 1, text: "visible note content")
        let pubSeg = store.db.lastInsertID

        let secID = try store.insert(Candidate(path: secretFile, kind: .doc, size: 10, mtime: 1, inode: 2, device: 1))
        try store.addSegment(file: secID, kind: .chunk, modality: .text, loc: 1, text: "should never be returned")
        let secSeg = store.db.lastInsertID

        let searcher = try Searcher(store: store, loadVectors: false)
        let texts = try searcher.texts(ofSegments: [pubSeg, secSeg])
        #expect(texts[pubSeg] == "visible note content")
        #expect(texts[secSeg] == nil)
    }
}
