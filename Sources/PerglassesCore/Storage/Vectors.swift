import Foundation
#if os(Windows)
import WinSDK
#endif

/// Vectors are stored as 768 × float16 (1.5 KB each), kept that way in memory too, and scored as float32.
enum Vectors {
    static let dimension = 768

    static func half(_ vector: [Float]) -> Data {
        let halves = vector.map { Float16($0) }
        return halves.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

/// The vectors search scores, as stored (float16), plus room to turn `blockRows` of them into float32 at a time.
/// Half the memory of keeping float32 (70,000 vectors: 108 MB instead of 215) for ~2 ms more a query (2026-10-09).
///
/// It's mmap'd so that releasing it really frees it. Malloc keeps freed large blocks in its cache: a freed 60 MB matrix
/// (20k vectors) stayed in the app's footprint even after `malloc_zone_pressure_relief` (measured 2026-10-07), while
/// `munmap` returns it at once. (VirtualAlloc and VirtualFree on Windows.)
final class VectorStorage {
    static let blockRows = 1024
    let rows: Int
    let halves: UnsafeMutablePointer<Float16>   // rows × dimension
    let block: UnsafeMutablePointer<Float>      // blockRows × dimension
    private let raw: UnsafeMutableRawPointer
    let byteFootprint: Int

    init?(rows: Int) {
        guard rows > 0 else { return nil }
        let halfBytes = rows * Vectors.dimension * MemoryLayout<Float16>.stride
        let blockBytes = Self.blockRows * Vectors.dimension * MemoryLayout<Float>.stride
        byteFootprint = halfBytes + blockBytes
        #if os(Windows)
        guard let raw = VirtualAlloc(nil, SIZE_T(byteFootprint), DWORD(MEM_COMMIT | MEM_RESERVE), DWORD(PAGE_READWRITE))
        else { return nil }
        #else
        guard let raw = mmap(nil, byteFootprint, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), raw != MAP_FAILED
        else { return nil }
        #endif
        self.raw = raw
        self.rows = rows
        halves = raw.bindMemory(to: Float16.self, capacity: rows * Vectors.dimension)
        block = (raw + halfBytes).bindMemory(to: Float.self, capacity: Self.blockRows * Vectors.dimension)
    }

    deinit {
        #if os(Windows)
        VirtualFree(raw, 0, DWORD(MEM_RELEASE))
        #else
        munmap(raw, byteFootprint)
        #endif
    }
}

/// Compact symmetric Int8 quantized matrix (`rows × 768 Int8` + `rows × Float` scales) backed by `mmap`.
/// Used for coarse first-stage candidate routing on large shards before exact `Float16` rescoring.
final class Int8QuantizedStorage {
    let rows: Int
    let quants: UnsafeMutablePointer<Int8>   // rows × dimension
    let scales: UnsafeMutablePointer<Float>  // rows
    private let raw: UnsafeMutableRawPointer
    let byteFootprint: Int

    init?(rows: Int) {
        guard rows > 0 else { return nil }
        let quantBytes = rows * Vectors.dimension * MemoryLayout<Int8>.stride
        let alignedQuantBytes = (quantBytes + 15) & ~15
        let scaleBytes = rows * MemoryLayout<Float>.stride
        byteFootprint = alignedQuantBytes + scaleBytes
        #if os(Windows)
        guard let raw = VirtualAlloc(nil, SIZE_T(byteFootprint), DWORD(MEM_COMMIT | MEM_RESERVE), DWORD(PAGE_READWRITE))
        else { return nil }
        #else
        guard let raw = mmap(nil, byteFootprint, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), raw != MAP_FAILED
        else { return nil }
        #endif
        self.raw = raw
        self.rows = rows
        quants = raw.bindMemory(to: Int8.self, capacity: rows * Vectors.dimension)
        scales = (raw + alignedQuantBytes).bindMemory(to: Float.self, capacity: rows)
    }

    deinit {
        #if os(Windows)
        VirtualFree(raw, 0, DWORD(MEM_RELEASE))
        #else
        munmap(raw, byteFootprint)
        #endif
    }

    /// Quantizes row `rowIndex` directly from `Float16` source (`dimension` halves) into symmetric `Int8` + scale.
    func quantizeRow(_ rowIndex: Int, fromHalf src: UnsafePointer<Float16>) {
        let dim = Vectors.dimension
        var maxAbs: Float = 0
        for d in 0..<dim {
            let a = abs(Float(src[d]))
            if a > maxAbs { maxAbs = a }
        }
        let scale = max(maxAbs, 1e-6) / 127.0
        let invScale = 1.0 / scale
        scales[rowIndex] = scale
        let dst = quants + rowIndex * dim
        for d in 0..<dim {
            let scaled = (Float(src[d]) * invScale).rounded()
            let clamped = max(-127.0, min(127.0, scaled))
            dst[d] = Int8(clamped)
        }
    }

    /// Quantizes a float32 query vector into symmetric Int8 + scale and scores all rows in this shard.
    func coarseScores(for query: [Float]) -> [Float] {
        let dim = Vectors.dimension
        var qMax: Float = 0
        for v in query {
            let a = abs(v)
            if a > qMax { qMax = a }
        }
        let qScale = max(qMax, 1e-6) / 127.0
        let qInv = 1.0 / qScale
        var qInt8 = [Int8](repeating: 0, count: dim)
        for d in 0..<dim {
            let clamped = max(-127.0, min(127.0, (query[d] * qInv).rounded()))
            qInt8[d] = Int8(clamped)
        }

        var out = [Float](repeating: 0, count: rows)
        qInt8.withUnsafeBufferPointer { qPtr in
            guard let qb = qPtr.baseAddress else { return }
            for r in 0..<rows {
                let rb = quants + r * dim
                var acc0: Int32 = 0
                var acc1: Int32 = 0
                var acc2: Int32 = 0
                var acc3: Int32 = 0
                var d = 0
                while d < dim {
                    acc0 &+= Int32(rb[d]) &* Int32(qb[d])
                    acc1 &+= Int32(rb[d + 1]) &* Int32(qb[d + 1])
                    acc2 &+= Int32(rb[d + 2]) &* Int32(qb[d + 2])
                    acc3 &+= Int32(rb[d + 3]) &* Int32(qb[d + 3])
                    d += 4
                }
                let dot = acc0 &+ acc1 &+ acc2 &+ acc3
                out[r] = Float(dot) * scales[r] * qScale
            }
        }
        return out
    }
}
