import Foundation
import Testing
@testable import PerglassesCore

private final class CountingStubEmbedder: Embedder {
    var embedTextCalls = 0
    var info: WorkerInfo { WorkerInfo(model: "stub", revision: "1", runtime: "test", dtype: "f32", dim: 4, textOnly: false, loadSeconds: 0) }

    func embedTexts(_ texts: [String]) throws -> [[Float]] {
        embedTextCalls += texts.count
        return texts.map { _ in [0.5, 0.5, 0.5, 0.5] }
    }

    func embedImages(_ paths: [String], budget: Int) throws -> [Embedding] {
        paths.map { _ in Embedding(vector: [0.5, 0.5, 0.5, 0.5], error: nil) }
    }

    func embedAudio(_ paths: [String]) throws -> [Embedding] {
        paths.map { _ in Embedding(vector: [0.5, 0.5, 0.5, 0.5], error: nil) }
    }

    func close() {}
}

@Suite final class IncrementalSyncPathsTests {
    let base: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = caches.appendingPathComponent("PerglassesSyncPaths-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    deinit {
        try? FileManager.default.removeItem(at: base)
    }

    @discardableResult
    private func write(_ rel: String, _ text: String) throws -> URL {
        let url = base.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: false, encoding: .utf8)
        return url
    }

    @Test func singleFileAddDeleteMoveAndSiblingIsolation() throws {
        let root = base.appendingPathComponent("root")
        let indexDir = base.appendingPathComponent("index")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: indexDir, withIntermediateDirectories: true)

        let alpha = try write("root/dirA/alpha.md", "Alpha initial content for embedding.")
        _ = try write("root/dirB/sibling.md", "Sibling file in unrelated directory.")

        let embedder = CountingStubEmbedder()
        let store = try IndexStore(directory: indexDir)
        let indexer = try Indexer(store: store, options: IndexOptions(), makeEmbedder: { embedder })

        // Initial full sync + embed
        let initial = try indexer.sync([root])
        #expect(initial.added == 2)
        try indexer.run()
        let embedsAfterInitial = embedder.embedTextCalls
        #expect(embedsAfterInitial > 0)

        let originalAlpha = try #require(try store.file(at: alpha.path))

        // 1. Single-file add in dirA; also create an unnotified file in dirB to prove dirB is NOT crawled!
        let added = try write("root/dirA/new-note.md", "Brand new note in dirA.")
        let unnotifiedSibling = try write("root/dirB/unnotified.md", "Should not be crawled by syncPaths([added]).")

        let addSummary = try indexer.syncPaths([added.path], roots: [root])
        #expect(addSummary.added == 1)
        #expect(addSummary.removed == 0)
        #expect(try store.file(at: added.path) != nil)
        #expect(try store.file(at: unnotifiedSibling.path) == nil)

        // 2. Same-volume move/rename preserves DB row ID with ZERO re-embedding!
        let movedAlpha = root.appendingPathComponent("dirA/alpha-renamed.md")
        try FileManager.default.moveItem(at: alpha, to: movedAlpha)
        let embedsBeforeMove = embedder.embedTextCalls
        let moveSummary = try indexer.syncPaths([alpha.path, movedAlpha.path], roots: [root])
        #expect(moveSummary.moved == 1)
        #expect(moveSummary.added == 0)
        #expect(moveSummary.removed == 0)
        #expect(moveSummary.queued.isEmpty)
        let movedRecord = try #require(try store.file(at: movedAlpha.path))
        #expect(movedRecord.id == originalAlpha.id)
        #expect(try store.file(at: alpha.path) == nil)
        try indexer.run(only: Set(moveSummary.queued))
        #expect(embedder.embedTextCalls == embedsBeforeMove)

        // 3. Single-file delete removes only that row immediately
        try FileManager.default.removeItem(at: added)
        let deleteSummary = try indexer.syncPaths([added.path], roots: [root])
        #expect(deleteSummary.removed == 1)
        #expect(try store.file(at: added.path) == nil)
        #expect(try store.file(at: movedAlpha.path) != nil)
    }

    @Test func directoryRenamePreservesRowIDsWithoutReEmbedding() throws {
        let root = base.appendingPathComponent("root-dir-rename")
        let indexDir = base.appendingPathComponent("index-dir-rename")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: indexDir, withIntermediateDirectories: true)

        let f1 = try write("root-dir-rename/oldDir/one.md", "Document one inside renamed folder.")
        let f2 = try write("root-dir-rename/oldDir/two.md", "Document two inside renamed folder.")

        let embedder = CountingStubEmbedder()
        let store = try IndexStore(directory: indexDir)
        let indexer = try Indexer(store: store, options: IndexOptions(), makeEmbedder: { embedder })

        _ = try indexer.sync([root])
        try indexer.run()
        let id1 = try #require(try store.file(at: f1.path)).id
        let id2 = try #require(try store.file(at: f2.path)).id

        let oldDir = root.appendingPathComponent("oldDir")
        let newDir = root.appendingPathComponent("newDir")
        try FileManager.default.moveItem(at: oldDir, to: newDir)

        let summary = try indexer.syncPaths([oldDir.path, newDir.path], roots: [root])
        #expect(summary.moved == 2)
        #expect(summary.added == 0)
        #expect(summary.removed == 0)
        #expect(summary.queued.isEmpty)
        #expect(try store.file(at: newDir.appendingPathComponent("one.md").path)?.id == id1)
        #expect(try store.file(at: newDir.appendingPathComponent("two.md").path)?.id == id2)
    }

    @Test func folderWatcherAndEngineHandleMustScanSubDirsFallback() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let watcherSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PerglassesApp/Engine/FolderWatcher.swift"),
            encoding: .utf8
        )
        #expect(watcherSrc.contains("kFSEventStreamEventFlagMustScanSubDirs"))
        #expect(watcherSrc.contains("mustScanSubDirs"))

        let engineSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PerglassesApp/Engine/Engine.swift"),
            encoding: .utf8
        )
        #expect(engineSrc.contains("sync-paths"))
        #expect(engineSrc.contains("sync-code-paths"))
        #expect(engineSrc.contains("--defer-code-sync"))
        #expect(engineSrc.contains("Rules.codeChangeMayMatter"))
        #expect(!engineSrc.contains("private static let codeNoise"))
        #expect(engineSrc.contains("incrementalPathLimit = 500"))
        #expect(engineSrc.contains("pendingWatchFullScan"))
        #expect(engineSrc.contains("pendingCodeWatchFullScan"))
    }
}
