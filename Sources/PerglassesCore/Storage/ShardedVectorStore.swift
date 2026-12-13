import Foundation

/// A single root/domain-partitioned vector shard backed by `mmap` (`VectorStorage`) plus optional
/// symmetric `Int8` quantized first-stage routing (`Int8QuantizedStorage`) for large shards.
final class VectorShard {
    let key: String
    let matrix: VectorStorage
    let quantized: Int8QuantizedStorage?
    let rowFile: [Int64]
    let rowSegment: [Int64]
    let rowModality: [Modality]
    let rowSetsScale: [Bool]
    var lastUsedTick: UInt64

    var rowCount: Int { rowFile.count }
    var byteFootprint: Int { matrix.byteFootprint + (quantized?.byteFootprint ?? 0) }

    init(
        key: String,
        matrix: VectorStorage,
        quantized: Int8QuantizedStorage?,
        rowFile: [Int64],
        rowSegment: [Int64],
        rowModality: [Modality],
        rowSetsScale: [Bool],
        tick: UInt64
    ) {
        self.key = key
        self.matrix = matrix
        self.quantized = quantized
        self.rowFile = rowFile
        self.rowSegment = rowSegment
        self.rowModality = rowModality
        self.rowSetsScale = rowSetsScale
        self.lastUsedTick = tick
    }

    /// Scores every row in this shard using exact `Float16` -> `Float32` Accelerate dot products.
    func exactScores(for query: [Float]) -> [Float] {
        let rows = rowFile.count
        var scores = [Float](repeating: 0, count: rows)
        guard rows > 0 else { return scores }
        query.withUnsafeBufferPointer { queryPtr in
            scores.withUnsafeMutableBufferPointer { scoresPtr in
                var row = 0
                while row < rows {
                    let count = min(VectorStorage.blockRows, rows - row)
                    Vectors.floats(
                        fromHalf: matrix.halves + row * Vectors.dimension,
                        count: count * Vectors.dimension,
                        to: matrix.block
                    )
                    Vectors.scores(
                        of: matrix.block,
                        count: count,
                        query: queryPtr.baseAddress!,
                        into: scoresPtr.baseAddress! + row
                    )
                    row += count
                }
            }
        }
        return scores
    }

    /// Two-stage scoring for large shards:
    /// 1. Coarse `Int8` scan across all rows in this shard (producing unbiased per-shard distribution stats).
    /// 2. Exact `Float16` -> `Float32` rescoring on the top `candidateBudget` allowed rows.
    func quantizedRoutedScores(
        for query: [Float],
        candidateBudget: Int,
        allowed: (Int64) -> Bool
    ) -> (scores: [Float], rescoredIndices: [Int], usedQuantized: Bool) {
        guard let quantized else {
            let exact = exactScores(for: query)
            let indices = rowFile.indices.filter { allowed(rowFile[$0]) }
            return (exact, indices, false)
        }
        var scores = quantized.coarseScores(for: query)
        let allowedIndices = rowFile.indices.filter { allowed(rowFile[$0]) }
        guard !allowedIndices.isEmpty else {
            return (scores, [], true)
        }

        let budget = max(1, min(candidateBudget, allowedIndices.count))
        let topIndices: [Int]
        if budget >= allowedIndices.count {
            topIndices = allowedIndices
        } else {
            // Partial top-K selection without sorting the full shard.
            topIndices = Self.topKIndices(allowedIndices, scores: scores, k: budget)
        }

        // Exact Float16 -> Float32 rescore ONLY on the shortlisted candidates.
        let dim = Vectors.dimension
        var exactBuf = [Float](repeating: 0, count: topIndices.count)
        query.withUnsafeBufferPointer { queryPtr in
            exactBuf.withUnsafeMutableBufferPointer { outPtr in
                var offset = 0
                while offset < topIndices.count {
                    let batch = min(VectorStorage.blockRows, topIndices.count - offset)
                    for i in 0..<batch {
                        let r = topIndices[offset + i]
                        Vectors.floats(
                            fromHalf: matrix.halves + r * dim,
                            count: dim,
                            to: matrix.block + i * dim
                        )
                    }
                    Vectors.scores(
                        of: matrix.block,
                        count: batch,
                        query: queryPtr.baseAddress!,
                        into: outPtr.baseAddress! + offset
                    )
                    offset += batch
                }
            }
        }
        for (i, rowIdx) in topIndices.enumerated() {
            scores[rowIdx] = exactBuf[i]
        }
        return (scores, topIndices, true)
    }

    private static func topKIndices(_ indices: [Int], scores: [Float], k: Int) -> [Int] {
        // Maintain a min-heap of size k for O(N log k) candidate selection.
        var heap: [(idx: Int, score: Float)] = []
        heap.reserveCapacity(k + 1)

        func siftUp(_ pos: Int) {
            var child = pos
            while child > 0 {
                let parent = (child - 1) / 2
                if heap[child].score < heap[parent].score {
                    heap.swapAt(child, parent)
                    child = parent
                } else {
                    break
                }
            }
        }

        func siftDown(_ pos: Int) {
            var parent = pos
            while true {
                let left = 2 * parent + 1
                let right = left + 1
                var smallest = parent
                if left < heap.count && heap[left].score < heap[smallest].score { smallest = left }
                if right < heap.count && heap[right].score < heap[smallest].score { smallest = right }
                if smallest == parent { break }
                heap.swapAt(parent, smallest)
                parent = smallest
            }
        }

        for idx in indices {
            let s = scores[idx]
            if heap.count < k {
                heap.append((idx, s))
                siftUp(heap.count - 1)
            } else if s > heap[0].score {
                heap[0] = (idx, s)
                siftDown(0)
            }
        }
        return heap.map(\.idx)
    }
}

/// Manages root/domain-partitioned `VectorShard`s with bounded resident RSS (LRU `munmap` eviction),
/// strict per-shard `zGate` isolation, and coarse Int8 candidate routing above `quantizedRoutingThreshold`.
public final class ShardedVectorStore {
    /// Default RSS cap across active shards (~150 MB working set budget).
    public static let defaultMaxResidentBytes = 150 * 1024 * 1024
    /// Default row threshold above which a shard enables coarse Int8 first-stage candidate routing.
    public static let defaultQuantizedRoutingThreshold = 4_096

    private let store: IndexStore
    public var maxResidentBytes: Int {
        didSet {
            evictIfNeeded(incomingBytes: 0, keeping: [])
        }
    }
    public var quantizedRoutingThreshold: Int

    private var shards: [String: VectorShard] = [:]
    private var tick: UInt64 = 0
    public private(set) var lastQueryUsedQuantizedRouting = false

    public init(
        store: IndexStore,
        maxResidentBytes: Int = ShardedVectorStore.defaultMaxResidentBytes,
        quantizedRoutingThreshold: Int = ShardedVectorStore.defaultQuantizedRoutingThreshold
    ) {
        self.store = store
        self.maxResidentBytes = max(4 * 1024 * 1024, maxResidentBytes)
        self.quantizedRoutingThreshold = max(16, quantizedRoutingThreshold)
    }

    public var loadedShardKeys: [String] {
        shards.keys.sorted()
    }

    public var loadedShardCount: Int {
        shards.count
    }

    public var residentBytes: Int {
        shards.values.reduce(0) { $0 + $1.byteFootprint }
    }

    public var totalLoadedVectors: Int {
        shards.values.reduce(0) { $0 + $1.rowCount }
    }

    public func releaseAll() {
        shards.removeAll()
    }

    /// Derives a canonical root/domain shard key for `path` (grouping by top-level user domain folder).
    public static func domainShardKey(for path: String) -> String {
        let real = FolderSelection.realPath(path)
        let components = real.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return "/" }
        if components.count >= 3 && (components[0] == "Users" || components[0] == "Volumes") {
            return "/" + components.prefix(3).joined(separator: "/")
        }
        if components.count >= 2 {
            return "/" + components.prefix(2).joined(separator: "/")
        }
        return "/" + components[0]
    }

    /// Exact byte footprint required to materialize `rows` vectors in `VectorStorage` (+ optional `Int8QuantizedStorage`).
    public static func estimatedByteFootprint(rows: Int, includeQuantized: Bool) -> Int {
        guard rows > 0 else { return 0 }
        let halfBytes = rows * Vectors.dimension * MemoryLayout<Float16>.stride
        let blockBytes = VectorStorage.blockRows * Vectors.dimension * MemoryLayout<Float>.stride
        let matrixBytes = halfBytes + blockBytes
        guard includeQuantized else { return matrixBytes }
        let quantBytes = rows * Vectors.dimension * MemoryLayout<Int8>.stride
        let alignedQuantBytes = (quantBytes + 15) & ~15
        let scaleBytes = rows * MemoryLayout<Float>.stride
        return matrixBytes + alignedQuantBytes + scaleBytes
    }

    /// Loads ONLY the shards corresponding to `scope.effectiveQueryRoots` that fit within `maxResidentBytes`.
    /// Evicts LRU shards BEFORE allocating new `mmap` regions so `residentBytes` NEVER exceeds `maxResidentBytes`.
    func loadShards(for scope: SearchScopePolicy) throws -> [VectorShard] {
        guard !scope.isEmpty else { return [] }
        var loadedKeys: [String] = []
        var activeKeys = Set<String>()

        for canonicalRoot in scope.effectiveQueryRoots {
            let key = "root:\(canonicalRoot)"
            activeKeys.insert(key)
            if let existing = shards[key] {
                tick &+= 1
                existing.lastUsedTick = tick
                loadedKeys.append(key)
                continue
            }
            let spellings = Self.pathSpellings(for: canonicalRoot, in: scope)
            if let shard = try buildShardIfWithinBudget(key: key, pathSpellings: spellings, keeping: activeKeys) {
                shards[key] = shard
                loadedKeys.append(key)
            }
        }
        // Only return shards that remain resident within `maxResidentBytes`.
        return loadedKeys.compactMap { shards[$0] }
    }

    /// Scores a scoped query strictly per authorized shard:
    /// - Out-of-scope shards are never loaded or touched.
    /// - Each shard computes its own per-modality `mean` and `deviation` (zero cross-scope `zGate` leakage!).
    /// - Large shards (`>= quantizedRoutingThreshold`) use Int8 coarse routing + exact Float16 rescoring.
    /// - Enforces `residentBytes <= maxResidentBytes` BEFORE allocating any `mmap` storage; if a shard alone
    ///   exceeds `maxResidentBytes` (or a multi-root query exceeds the resident cap), scores it sequentially
    ///   or via bounded chunk streaming without exceeding `maxResidentBytes`.
    func scoreScoped(
        query: [Float],
        scope: SearchScopePolicy,
        limit: Int,
        perSegment: Bool,
        allowed: (Int64) -> Bool
    ) throws -> (
        byFile: [Int64: (z: Double, cosine: Double, segmentID: Int64)],
        bySegment: [Int64: (z: Double, cosine: Double, file: Int64)]
    ) {
        guard !scope.isEmpty else {
            lastQueryUsedQuantizedRouting = false
            return ([:], [:])
        }
        var byFile: [Int64: (z: Double, cosine: Double, segmentID: Int64)] = [:]
        var bySegment: [Int64: (z: Double, cosine: Double, file: Int64)] = [:]
        var usedQuant = false

        let roots = scope.effectiveQueryRoots
        for canonicalRoot in roots {
            let key = "root:\(canonicalRoot)"
            let shard: VectorShard?
            if let existing = shards[key] {
                tick &+= 1
                existing.lastUsedTick = tick
                shard = existing
            } else {
                let spellings = Self.pathSpellings(for: canonicalRoot, in: scope)
                // Only protect this key while evicting so a multi-root query can never exceed `maxResidentBytes`.
                if let built = try buildShardIfWithinBudget(key: key, pathSpellings: spellings, keeping: [key]) {
                    shards[key] = built
                    shard = built
                } else {
                    // Single shard exceeds `maxResidentBytes`: stream-score in bounded chunks without caching.
                    try streamScoreOversizedShard(
                        pathSpellings: spellings,
                        query: query,
                        perSegment: perSegment,
                        allowed: allowed,
                        byFile: &byFile,
                        bySegment: &bySegment
                    )
                    shard = nil
                }
            }

            guard let shard else { continue }
            let candidateBudget = max(256, min(shard.rowCount, max(limit * 16, shard.rowCount / 8)))
            let (scores, evalIndices, quantizedHit) = shard.quantizedRoutedScores(
                for: query,
                candidateBudget: candidateBudget,
                allowed: allowed
            )
            if quantizedHit { usedQuant = true }

            // Strictly per-shard zGate calibration: only authorized rows in THIS shard set the scale!
            let scaleMask = shard.rowFile.indices.map { shard.rowSetsScale[$0] && allowed(shard.rowFile[$0]) }
            let meaning = Searcher.meaning(scores, shard.rowModality, setsScale: scaleMask)

            for row in evalIndices {
                let file = shard.rowFile[row]
                let seg = shard.rowSegment[row]
                let z = meaning[row]
                let cos = Double(scores[row])
                if perSegment {
                    if z > (bySegment[seg]?.z ?? -.infinity) {
                        bySegment[seg] = (z, cos, file)
                    }
                } else {
                    if z > (byFile[file]?.z ?? -.infinity) {
                        byFile[file] = (z, cos, seg)
                    }
                }
            }
        }
        lastQueryUsedQuantizedRouting = usedQuant
        return (byFile, bySegment)
    }

    private static func pathSpellings(for canonicalRoot: String, in scope: SearchScopePolicy) -> [String] {
        var spellings = [canonicalRoot]
        for raw in scope.effectiveRawQueryRoots where FolderSelection.realPath(raw) == canonicalRoot {
            if !spellings.contains(raw) { spellings.append(raw) }
        }
        return spellings
    }

    private func pathRangesAndQuery(for pathSpellings: [String]) -> (pathExpr: String, params: [SQLValue])? {
        var seenFrom = Set<String>()
        var ranges: [(from: String, to: String)] = []
        for s in pathSpellings {
            for r in IndexStore.pathRanges(under: s) where seenFrom.insert(r.from).inserted {
                ranges.append(r)
            }
        }
        guard !ranges.isEmpty else { return nil }
        let pathExpr = ranges.map { _ in "(f.path >= ? AND f.path < ?)" }.joined(separator: " OR ")
        let params: [SQLValue] = ranges.flatMap { [.text($0.from), .text($0.to)] }
        return (pathExpr, params)
    }

    /// Builds a shard ONLY if its estimated mmap footprint fits within `maxResidentBytes`.
    /// Evicts LRU shards BEFORE allocating `VectorStorage` so peak resident bytes never exceed `maxResidentBytes`.
    private func buildShardIfWithinBudget(
        key: String,
        pathSpellings: [String],
        keeping protectedKeys: Set<String>
    ) throws -> VectorShard? {
        guard let (pathExpr, params) = pathRangesAndQuery(for: pathSpellings) else { return nil }

        var count = 0
        try store.db.query("""
            SELECT COUNT(*) FROM segments s JOIN files f ON f.id = s.file
            WHERE s.vec IS NOT NULL AND (\(pathExpr))
            """, params) { count = Int($0.int(0)) }
        guard count > 0 else { return nil }

        let useQuantized = count >= quantizedRoutingThreshold
        var incomingBytes = Self.estimatedByteFootprint(rows: count, includeQuantized: useQuantized)
        var effectiveQuantized = useQuantized
        if incomingBytes > maxResidentBytes && effectiveQuantized {
            // Try without Int8 sidecar before falling back to bounded streaming.
            let unquantizedBytes = Self.estimatedByteFootprint(rows: count, includeQuantized: false)
            if unquantizedBytes <= maxResidentBytes {
                effectiveQuantized = false
                incomingBytes = unquantizedBytes
            }
        }
        guard incomingBytes <= maxResidentBytes else {
            return nil
        }

        // Evict BEFORE allocating `VectorStorage` / `Int8QuantizedStorage`!
        evictIfNeeded(incomingBytes: incomingBytes, keeping: protectedKeys)
        if residentBytes + incomingBytes > maxResidentBytes {
            evictIfNeeded(incomingBytes: incomingBytes, keeping: [])
        }
        guard residentBytes + incomingBytes <= maxResidentBytes else {
            return nil
        }

        guard let matrix = VectorStorage(rows: count) else { return nil }
        let quantStorage = effectiveQuantized ? Int8QuantizedStorage(rows: count) : nil
        let rowBytes = Vectors.dimension * MemoryLayout<Float16>.stride
        let steps = IndexOptions()

        var rowFile: [Int64] = []
        var rowSegment: [Int64] = []
        var rowModality: [Modality] = []
        var rowSetsScale: [Bool] = []
        rowFile.reserveCapacity(count)
        rowSegment.reserveCapacity(count)
        rowModality.reserveCapacity(count)
        rowSetsScale.reserveCapacity(count)

        try store.db.query("""
            SELECT s.id, s.file, s.modality, s.vec, s.kind, s.loc, f.kind, CAST(json_extract(f.info, '$.pages') AS INTEGER)
            FROM segments s JOIN files f ON f.id = s.file
            WHERE s.vec IS NOT NULL AND (\(pathExpr))
            ORDER BY s.id
            """, params) { row in
            let idx = rowFile.count
            guard idx < count else { return }
            let dst = matrix.halves + idx * Vectors.dimension
            guard row.copyBlob(3, to: dst, bytes: rowBytes) else { return }
            quantStorage?.quantizeRow(idx, fromHalf: dst)
            rowSegment.append(row.int(0))
            rowFile.append(row.int(1))
            rowModality.append(Modality(rawValue: row.text(2) ?? "") ?? .none)
            let (kind, place) = (row.text(4), row.isNull(5) ? 0 : Int(row.double(5)))
            let later = row.text(6) == "pdf"
                ? kind != SegmentKind.chunk.rawValue && Int(row.int(7)) > steps.bigPDFPages && place > steps.pdfStep
                : kind == SegmentKind.chunk.rawValue && place > steps.docStep
            rowSetsScale.append(!later)
        }

        tick &+= 1
        return VectorShard(
            key: key,
            matrix: matrix,
            quantized: quantStorage,
            rowFile: rowFile,
            rowSegment: rowSegment,
            rowModality: rowModality,
            rowSetsScale: rowSetsScale,
            tick: tick
        )
    }

    /// Streams an oversized shard (> `maxResidentBytes`) in small reusable Float16->Float32 scratch batches
    /// without allocating a full shard `VectorStorage` or caching it in `shards`.
    private func streamScoreOversizedShard(
        pathSpellings: [String],
        query: [Float],
        perSegment: Bool,
        allowed: (Int64) -> Bool,
        byFile: inout [Int64: (z: Double, cosine: Double, segmentID: Int64)],
        bySegment: inout [Int64: (z: Double, cosine: Double, file: Int64)]
    ) throws {
        guard let (pathExpr, params) = pathRangesAndQuery(for: pathSpellings) else { return }
        let dim = Vectors.dimension
        let rowBytes = dim * MemoryLayout<Float16>.stride
        let steps = IndexOptions()
        let batchCap = 64

        var halfScratch = [Float16](repeating: 0, count: batchCap * dim)
        var floatScratch = [Float](repeating: 0, count: batchCap * dim)
        var batchScores = [Float](repeating: 0, count: batchCap)
        var batchCount = 0

        var allScores: [Float] = []
        var allFile: [Int64] = []
        var allSegment: [Int64] = []
        var allModality: [Modality] = []
        var allSetsScale: [Bool] = []

        func flushBatch() {
            guard batchCount > 0 else { return }
            let n = batchCount
            halfScratch.withUnsafeBufferPointer { hPtr in
                floatScratch.withUnsafeMutableBufferPointer { fPtr in
                    query.withUnsafeBufferPointer { qPtr in
                        batchScores.withUnsafeMutableBufferPointer { sPtr in
                            Vectors.floats(fromHalf: hPtr.baseAddress!, count: n * dim, to: fPtr.baseAddress!)
                            Vectors.scores(of: fPtr.baseAddress!, count: n, query: qPtr.baseAddress!, into: sPtr.baseAddress!)
                        }
                    }
                }
            }
            allScores.append(contentsOf: batchScores[0..<n])
            batchCount = 0
        }

        try store.db.query("""
            SELECT s.id, s.file, s.modality, s.vec, s.kind, s.loc, f.kind, CAST(json_extract(f.info, '$.pages') AS INTEGER)
            FROM segments s JOIN files f ON f.id = s.file
            WHERE s.vec IS NOT NULL AND (\(pathExpr))
            ORDER BY s.id
            """, params) { row in
            let copied: Bool = halfScratch.withUnsafeMutableBufferPointer { hPtr in
                row.copyBlob(3, to: hPtr.baseAddress! + batchCount * dim, bytes: rowBytes)
            }
            guard copied else { return }
            allSegment.append(row.int(0))
            allFile.append(row.int(1))
            allModality.append(Modality(rawValue: row.text(2) ?? "") ?? .none)
            let (kind, place) = (row.text(4), row.isNull(5) ? 0 : Int(row.double(5)))
            let later = row.text(6) == "pdf"
                ? kind != SegmentKind.chunk.rawValue && Int(row.int(7)) > steps.bigPDFPages && place > steps.pdfStep
                : kind == SegmentKind.chunk.rawValue && place > steps.docStep
            allSetsScale.append(!later)
            batchCount += 1
            if batchCount == batchCap {
                flushBatch()
            }
        }
        flushBatch()

        guard !allScores.isEmpty else { return }
        let scaleMask = allFile.indices.map { allSetsScale[$0] && allowed(allFile[$0]) }
        let meaning = Searcher.meaning(allScores, allModality, setsScale: scaleMask)
        for row in allFile.indices where allowed(allFile[row]) {
            let file = allFile[row]
            let seg = allSegment[row]
            let z = meaning[row]
            let cos = Double(allScores[row])
            if perSegment {
                if z > (bySegment[seg]?.z ?? -.infinity) {
                    bySegment[seg] = (z, cos, file)
                }
            } else {
                if z > (byFile[file]?.z ?? -.infinity) {
                    byFile[file] = (z, cos, seg)
                }
            }
        }
    }

    private func evictIfNeeded(incomingBytes: Int, keeping protectedKeys: Set<String>) {
        while residentBytes + incomingBytes > maxResidentBytes {
            let candidate = shards.values
                .filter { !protectedKeys.contains($0.key) }
                .min(by: { $0.lastUsedTick < $1.lastUsedTick })
            guard let victim = candidate else { break }
            shards.removeValue(forKey: victim.key)
        }
    }
}
