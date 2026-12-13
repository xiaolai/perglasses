import Foundation
import Testing
@testable import PerglassesCore

@Suite("Phase 2 (v0.5): Root-Sharded VectorStorage, Per-Shard zGate, Int8 Routing & Estate Hygiene")
struct ShardedVectorAndEstateTests {
    private func makeFixtureDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesShards-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func normalizedVector(seed: Int, targetBasis: Int? = nil, blend: Float = 0.0) -> [Float] {
        var v = [Float](repeating: 0, count: Vectors.dimension)
        // Deterministic pseudo-random unit direction spread across dimensions
        var state = UInt64(bitPattern: Int64(seed &* 6364136223846793005 &+ 1442695040888963407))
        for d in 0..<Vectors.dimension {
            state = state &* 2862933555777941757 &+ 3037000493
            let raw = Float(Int32(truncatingIfNeeded: state >> 33)) / Float(Int32.max)
            v[d] = raw
        }
        if let targetBasis, blend > 0 {
            let idx = targetBasis % Vectors.dimension
            v[idx] += blend * 10.0
        }
        var normSq: Float = 0
        for x in v { normSq += x * x }
        let invNorm = 1.0 / max(normSq.squareRoot(), 1e-6)
        for d in 0..<Vectors.dimension { v[d] *= invNorm }
        return v
    }

    private func writeIndexedDoc(
        store: IndexStore,
        at url: URL,
        inode: UInt64,
        kind: FileKind = .doc,
        size: Int64? = nil,
        mtime: Double = Date().timeIntervalSince1970,
        text: String,
        vector: [Float]? = nil
    ) throws -> Int64 {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        let candidate = Candidate(
            path: url.path,
            kind: kind,
            size: size ?? Int64(text.utf8.count),
            mtime: mtime,
            inode: inode,
            device: 1
        )
        let id = try store.insert(candidate)
        try store.addSegment(
            file: id,
            kind: .chunk,
            modality: vector == nil ? .none : .text,
            loc: 1,
            text: text,
            vector: vector
        )
        try store.finish(id, state: "done")
        return id
    }

    @Test("Root-sharded VectorStorage loads ONLY authorized shard and isolates per-shard zGate statistics")
    func rootShardedVectorsIsolateMemoryAndPerShardZGate() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let rootA = root.appendingPathComponent("rootA", isDirectory: true)
        let rootB = root.appendingPathComponent("rootB", isDirectory: true)

        let store = try IndexStore(directory: indexDir)
        let queryVec = normalizedVector(seed: 777, targetBasis: 11, blend: 2.0)

        // Populate rootA with 1 matching doc + 25 neutral docs
        let matchA = rootA.appendingPathComponent("target-a.txt")
        _ = try writeIndexedDoc(store: store, at: matchA, inode: 1, text: "authorized alpha note", vector: queryVec)
        for i in 0..<25 {
            let url = rootA.appendingPathComponent("bg-a-\(i).txt")
            _ = try writeIndexedDoc(store: store, at: url, inode: UInt64(10 + i), text: "background alpha \(i)", vector: normalizedVector(seed: 100 + i))
        }

        // Measure z-score in rootA BEFORE rootB exists
        let scopeA = SearchScopePolicy(roots: [rootA.path])
        let searcher1 = try Searcher(store: store, loadVectors: false)
        let hitsBefore = try searcher1.search("semantic probe", queryVector: queryVec, limit: 5, scope: scopeA)
        let zBefore = try #require(hitsBefore.first?.z)
        #expect(searcher1.shardedVectors.loadedShardCount == 1)
        #expect(searcher1.vectorsLoaded == false) // Never loaded the global matrix!

        // Now populate rootB with 120 docs that ALL have identical queryVec (would destroy global z-score!)
        try store.db.transaction {
            for i in 0..<120 {
                let url = rootB.appendingPathComponent("skew-b-\(i).txt")
                try FileManager.default.createDirectory(at: rootB, withIntermediateDirectories: true)
                try Data("skew \(i)".utf8).write(to: url)
                let id = try store.insert(Candidate(path: url.path, kind: .doc, size: 16, mtime: 1000, inode: UInt64(1000 + i), device: 1))
                try store.addSegment(file: id, kind: .chunk, modality: .text, loc: 1, text: "skew b \(i)", vector: queryVec)
            }
        }

        // Search rootA again: ONLY rootA shard is loaded, resident RSS stays small, and z-score is IDENTICAL (0% leakage!)
        let searcher2 = try Searcher(store: store, loadVectors: false)
        let hitsAfter = try searcher2.search("semantic probe", queryVector: queryVec, limit: 5, scope: scopeA)
        let zAfter = try #require(hitsAfter.first?.z)
        #expect(searcher2.shardedVectors.loadedShardCount == 1)
        #expect(searcher2.shardedVectors.totalLoadedVectors == 26)
        #expect(searcher2.residentShardBytes < 10 * 1024 * 1024)
        #expect(abs(zAfter - zBefore) < 0.0001)

        // Releasing vectors frees mmap shards cleanly
        searcher2.releaseVectors()
        #expect(searcher2.residentShardBytes == 0)
        #expect(searcher2.shardedVectors.loadedShardCount == 0)
    }

    @Test("Coarse Int8 quantized routing + exact Float16 rescoring keeps >=98% top-5 recall and <40ms p95 latency")
    func coarseInt8QuantizedRoutingMaintainsHighRecallAndSpeed() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let docsDir = root.appendingPathComponent("corpus", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let store = try IndexStore(directory: indexDir)
        let totalDocs = 512
        var targetVectors: [(path: String, vec: [Float])] = []

        try store.db.transaction {
            for i in 0..<totalDocs {
                let url = docsDir.appendingPathComponent("doc-\(i).txt")
                let vec: [Float]
                if i < 20 {
                    vec = normalizedVector(seed: 5000 + i, targetBasis: i * 17 + 3, blend: 2.5)
                    targetVectors.append((url.path, vec))
                } else {
                    vec = normalizedVector(seed: 9000 + i)
                }
                let id = try store.insert(Candidate(path: url.path, kind: .doc, size: 64, mtime: 1000, inode: UInt64(i + 1), device: 1))
                try store.addSegment(file: id, kind: .chunk, modality: .text, loc: 1, text: "corpus document \(i)", vector: vec)
            }
        }

        let scope = SearchScopePolicy(roots: [docsDir.path], requireExistingFile: false)

        // Exact Float16 baseline (quantizedRoutingThreshold above corpus size)
        let exactSearcher = try Searcher(store: store, loadVectors: false)
        exactSearcher.shardedVectors.quantizedRoutingThreshold = 10_000

        // Quantized routed searcher (threshold lowered to 128 so Int8 coarse routing + Float16 rescoring activates)
        let routedSearcher = try Searcher(store: store, loadVectors: false)
        routedSearcher.shardedVectors.quantizedRoutingThreshold = 128

        // Warm up shard load before timing warm-path p95 latency.
        if let first = targetVectors.first {
            _ = try routedSearcher.search("unrelated semantic query", queryVector: first.vec, limit: 5, scope: scope)
        }

        var hitsMatched = 0
        var latenciesMs: [Double] = []
        for (expectedPath, qVec) in targetVectors {
            let exactHits = try exactSearcher.search("unrelated semantic query", queryVector: qVec, limit: 5, scope: scope)
            let start = DispatchTime.now().uptimeNanoseconds
            let routedHits = try routedSearcher.search("unrelated semantic query", queryVector: qVec, limit: 5, scope: scope)
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
            latenciesMs.append(elapsedMs)

            #expect(routedSearcher.shardedVectors.lastQueryUsedQuantizedRouting == true)
            #expect(exactHits.first?.path == expectedPath)
            if routedHits.prefix(5).contains(where: { $0.path == expectedPath }) {
                hitsMatched += 1
            }
            // Exact Float16 rescoring guarantees identical top-1 cosine precision
            if let eCos = exactHits.first?.cosine, let rCos = routedHits.first?.cosine {
                #expect(abs(eCos - rCos) < 0.001)
            }
        }

        let recall = Double(hitsMatched) / Double(targetVectors.count)
        #expect(recall >= 0.98, "Quantized routing recall regressed below 98%: \(recall)")
        latenciesMs.sort()
        let p95 = latenciesMs[Int(Double(latenciesMs.count - 1) * 0.95)]
        #if DEBUG
        let maxP95Ms = 80.0
        #else
        let maxP95Ms = 40.0
        #endif
        #expect(p95 < maxP95Ms, "Quantized semantic query p95 exceeded \(maxP95Ms)ms: \(p95)ms")
    }

    @Test("EstateHygieneQuery fails closed on empty roots and detects duplicates + large stale files inside approved roots only")
    func estateHygieneQueryFailsClosedAndDetectsDuplicatesAndLargeStaleFiles() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let approvedDir = root.appendingPathComponent("approved", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        let store = try IndexStore(directory: indexDir)

        let now: Double = 1_800_000_000
        let staleTime = now - 120 * 86_400 // 120 days old

        // Duplicate screen recordings inside approvedDir (same kind & size >= 1MB)
        let oldDup = approvedDir.appendingPathComponent("Screen Recording Copy.mov")
        let newOrig = approvedDir.appendingPathComponent("Screen Recording Master.mov")
        _ = try writeIndexedDoc(store: store, at: oldDup, inode: 1, kind: .video, size: 12 * 1024 * 1024, mtime: now - 10 * 86_400, text: "demo recording")
        _ = try writeIndexedDoc(store: store, at: newOrig, inode: 2, kind: .video, size: 12 * 1024 * 1024, mtime: now - 1 * 86_400, text: "demo recording")

        // Large stale export inside approvedDir (80MB, 120 days old)
        let largeStale = approvedDir.appendingPathComponent("old-export-2025.pdf")
        _ = try writeIndexedDoc(store: store, at: largeStale, inode: 3, kind: .pdf, size: 80 * 1024 * 1024, mtime: staleTime, text: "old export")

        // Out-of-scope large stale file (MUST NEVER appear in report!)
        let outsideStale = outsideDir.appendingPathComponent("private-backup.mov")
        _ = try writeIndexedDoc(store: store, at: outsideStale, inode: 4, kind: .video, size: 200 * 1024 * 1024, mtime: staleTime, text: "outside")

        // 1. Empty scope fails closed
        let emptyReport = try EstateHygieneQuery.analyze(store: store, scope: SearchScopePolicy(roots: []))
        #expect(emptyReport.scopeEmpty == true)
        #expect(emptyReport.findings.isEmpty)

        // 2. Scoped query returns ONLY the older duplicate + large stale export from approvedDir
        let report = try EstateHygieneQuery.analyze(
            store: store,
            scope: SearchScopePolicy(roots: [approvedDir.path]),
            options: EstateHygieneOptions(now: now)
        )
        #expect(report.scopeEmpty == false)
        #expect(report.findings.count == 2)
        #expect(report.totalReclaimableBytes == (80 + 12) * 1024 * 1024)
        #expect(report.findings.contains { $0.category == .largeStaleFile && $0.path.hasSuffix("old-export-2025.pdf") })
        #expect(report.findings.contains { $0.category == .duplicateMedia && $0.path.hasSuffix("Screen Recording Copy.mov") && $0.keptReferencePath?.hasSuffix("Screen Recording Master.mov") == true })
        #expect(!report.findings.contains { $0.path.hasSuffix("private-backup.mov") })
    }

    @Test("Forge P1-6: ShardedVectorStore NEVER exceeds maxResidentBytes even across multi-root queries or oversized shards")
    func shardedVectorStoreEnforcesHardResidentByteCap() throws {
        let root = try makeFixtureDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let indexDir = root.appendingPathComponent("index", isDirectory: true)
        let shardA = root.appendingPathComponent("shardA", isDirectory: true)
        let shardB = root.appendingPathComponent("shardB", isDirectory: true)
        let store = try IndexStore(directory: indexDir)

        let query = normalizedVector(seed: 13)
        // Populate 2 roots with 40 vectors each (each VectorStorage has ~3.14MB block + rows, so 2 shards > 6MB)
        for i in 1...40 {
            let vA = (i == 7) ? query : normalizedVector(seed: 100 + i)
            let vB = (i == 9) ? query : normalizedVector(seed: 500 + i)
            _ = try writeIndexedDoc(store: store, at: shardA.appendingPathComponent("a-\(i).txt"), inode: UInt64(i), text: "a doc \(i)", vector: vA)
            _ = try writeIndexedDoc(store: store, at: shardB.appendingPathComponent("b-\(i).txt"), inode: UInt64(1000 + i), text: "b doc \(i)", vector: vB)
        }

        let searcher = try Searcher(store: store, loadVectors: false)
        // Cap resident budget at 4 MB — holds at most 1 shard at a time (never 2 simultaneously!)
        searcher.shardedVectors.maxResidentBytes = 4 * 1024 * 1024

        let multiScope = SearchScopePolicy(roots: [shardA.path, shardB.path], requireExistingFile: false)
        let multiHits = try searcher.search("query", queryVector: query, limit: 5, scope: multiScope)
        #expect(searcher.residentShardBytes <= searcher.shardedVectors.maxResidentBytes)
        #expect(multiHits.contains { $0.path.hasSuffix("a-7.txt") })
        #expect(multiHits.contains { $0.path.hasSuffix("b-9.txt") })

        // Now set cap below a SINGLE shard's footprint -> triggers bounded streaming fallback with 0 resident cache bloat
        searcher.shardedVectors.releaseAll()
        searcher.shardedVectors.maxResidentBytes = 1 * 1024 * 1024
        let streamHits = try searcher.search("query", queryVector: query, limit: 5, scope: SearchScopePolicy(roots: [shardA.path], requireExistingFile: false))
        #expect(searcher.residentShardBytes == 0)
        #expect(streamHits.first?.path.hasSuffix("a-7.txt") == true)
    }
}
