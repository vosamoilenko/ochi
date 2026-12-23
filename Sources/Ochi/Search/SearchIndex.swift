import Accelerate
import Darwin
import Foundation

/// One vector per clip, kept beside the history. Stored in a contiguous row-major matrix so
/// similarity search executes as a single Accelerate BLAS `cblas_sgemv` over all clips plus an
/// O(N) top-K selection. New vectors are appended in batches; small deletions swap-remove in place
/// and truncate the file so nothing derived from a deleted or vaulted clip stays on disk without
/// rewriting the entire matrix.
actor SearchIndex {
    static let fileName = "search-vectors.bin"
    private static let appendBatchSize = 32
    static let defaultSearchLimit = 64

    struct Item: Sendable {
        let id: UUID
        let text: String
    }

    struct Hit: Sendable, Equatable {
        let id: UUID
        let score: Float
    }

    private let file: URL
    private let embed: @Sendable (String) async throws -> [Float]
    private let dimension: Int

    /// Parallel contiguous storage: `ids[row]` has stamp `stamps[row]` and vector at
    /// `matrix[(row * dimension)..<((row + 1) * dimension)]`.
    private var ids: [UUID] = []
    private var stamps: [UInt64] = []
    private var matrix = ContiguousArray<Float>()
    private var rowByID: [UUID: Int] = [:]

    init(file: URL, dimension: Int, embed: @escaping @Sendable (String) async throws -> [Float]) {
        self.file = file
        self.dimension = dimension
        self.embed = embed
        let loaded = Self.read(file, dimension: dimension)
        ids = loaded.ids
        stamps = loaded.stamps
        matrix = loaded.matrix
        rowByID = loaded.rowByID
        if loaded.needsRepair {
            if ids.isEmpty {
                try? FileManager.default.removeItem(at: file)
            } else {
                Self.truncate(file, to: loaded.validByteCount)
            }
        }
    }

    var count: Int { ids.count }

    /// Makes the index hold exactly `items`. Cancelling keeps what is already embedded and flushes
    /// any buffered disk writes.
    func sync(_ items: [Item]) async throws {
        var live = Set<UUID>()
        live.reserveCapacity(items.count)
        var itemStamps: [UInt64] = []
        itemStamps.reserveCapacity(items.count)
        var stale = Set<UUID>()

        for item in items {
            live.insert(item.id)
            let s = Self.stamp(item.text)
            itemStamps.append(s)
            if let row = rowByID[item.id], stamps[row] != s {
                stale.insert(item.id)
            }
        }

        var deadRows: [Int] = []
        for row in 0..<ids.count {
            let id = ids[row]
            if !live.contains(id) || stale.contains(id) {
                deadRows.append(row)
            }
        }

        if !deadRows.isEmpty {
            // Fast path: when removing a small fraction of rows, swap-remove with the tail and
            // patch only the moved slots + ftruncate instead of rewriting the whole vector file.
            if deadRows.count <= max(32, ids.count / 16), try swapRemoveOnDisk(deadRows: deadRows) {
                // In-place compaction + truncate succeeded.
            } else {
                compact(keeping: { live.contains($0) && !stale.contains($0) })
                try rewrite()
            }
        }

        var pending = Data()
        var pendingCount = 0
        let recordSize = 24 + dimension * 2
        pending.reserveCapacity(recordSize * Self.appendBatchSize)

        let flushPending: () throws -> Void = { [self] in
            guard !pending.isEmpty else { return }
            try self.append(pending)
            pending.removeAll(keepingCapacity: true)
            pendingCount = 0
        }

        do {
            for (item, stamp) in zip(items, itemStamps) where rowByID[item.id] == nil {
                try Task.checkCancellation()
                let vector = try await embed(item.text)
                guard vector.count == dimension else { continue }
                try Task.checkCancellation()
                insertInMemory(id: item.id, stamp: stamp, vector: vector)
                Self.appendRecord(id: item.id, stamp: stamp, vector: vector, to: &pending)
                pendingCount += 1
                if pendingCount >= Self.appendBatchSize {
                    try flushPending()
                }
            }
            try flushPending()
        } catch {
            // Preserve vectors already embedded before cancellation or a transient embed error.
            try? flushPending()
            throw error
        }
    }

    /// Scores indexed clips against `query` in one BLAS matrix-vector multiply + O(N) top-K selection.
    func search(_ query: String, limit: Int = SearchIndex.defaultSearchLimit) async throws -> [Hit] {
        guard !ids.isEmpty else { return [] }
        let wanted = try await embed(query)
        guard wanted.count == dimension else { return [] }
        return score(against: wanted, limit: limit)
    }

    /// Pure vector scoring path (also usable by benchmarks and callers with a precomputed query vector).
    func score(against wanted: [Float], limit: Int = SearchIndex.defaultSearchLimit) -> [Hit] {
        let n = ids.count
        guard n > 0, wanted.count == dimension else { return [] }
        var scores = [Float](repeating: 0, count: n)
        matrix.withUnsafeBufferPointer { mat in
            wanted.withUnsafeBufferPointer { vec in
                scores.withUnsafeMutableBufferPointer { out in
                    guard let mBase = mat.baseAddress,
                          let vBase = vec.baseAddress,
                          let oBase = out.baseAddress
                    else { return }
                    cblas_sgemv(
                        CblasRowMajor,
                        CblasNoTrans,
                        Int32(n),
                        Int32(dimension),
                        1.0,
                        mBase,
                        Int32(dimension),
                        vBase,
                        1,
                        0.0,
                        oBase,
                        1
                    )
                }
            }
        }

        let k = min(max(limit, 1), n)
        if k >= n {
            var hits: [Hit] = []
            hits.reserveCapacity(n)
            for i in 0..<n {
                hits.append(Hit(id: ids[i], score: scores[i]))
            }
            hits.sort { $0.score > $1.score }
            return hits
        }

        // O(N + K log K) min-heap selection with a fast running threshold: skips >99% of rows without touching the heap.
        var heapScores = [Float](repeating: -.infinity, count: k)
        var heapRows = [Int](repeating: 0, count: k)
        var heapSize = 0
        var minScore: Float = -.infinity

        scores.withUnsafeBufferPointer { sBuf in
            for i in 0..<n {
                let s = sBuf[i]
                if heapSize < k {
                    var idx = heapSize
                    heapSize += 1
                    while idx > 0 {
                        let parent = (idx - 1) >> 1
                        if heapScores[parent] <= s { break }
                        heapScores[idx] = heapScores[parent]
                        heapRows[idx] = heapRows[parent]
                        idx = parent
                    }
                    heapScores[idx] = s
                    heapRows[idx] = i
                    if heapSize == k { minScore = heapScores[0] }
                } else if s > minScore {
                    // Replace root and sift down.
                    var idx = 0
                    while true {
                        let left = (idx << 1) + 1
                        if left >= k { break }
                        let right = left + 1
                        let smallest = (right < k && heapScores[right] < heapScores[left]) ? right : left
                        if s <= heapScores[smallest] { break }
                        heapScores[idx] = heapScores[smallest]
                        heapRows[idx] = heapRows[smallest]
                        idx = smallest
                    }
                    heapScores[idx] = s
                    heapRows[idx] = i
                    minScore = heapScores[0]
                }
            }
        }

        var hits: [Hit] = []
        hits.reserveCapacity(heapSize)
        for i in 0..<heapSize {
            hits.append(Hit(id: ids[heapRows[i]], score: heapScores[i]))
        }
        hits.sort { $0.score > $1.score }
        return hits
    }

    func erase() {
        ids.removeAll()
        stamps.removeAll()
        matrix.removeAll()
        rowByID.removeAll()
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: Memory

    private func insertInMemory(id: UUID, stamp: UInt64, vector: [Float]) {
        if let existing = rowByID[id] {
            stamps[existing] = stamp
            let start = existing * dimension
            for j in 0..<dimension {
                matrix[start + j] = vector[j]
            }
            return
        }
        let row = ids.count
        ids.append(id)
        stamps.append(stamp)
        matrix.append(contentsOf: vector)
        rowByID[id] = row
    }

    /// Removes `deadRows` (sorted ascending) by swapping with the live tail in memory and
    /// overwriting only the moved slots on disk, then truncating the tail. Returns `false` if the
    /// on-disk file is missing or unexpectedly sized so the caller falls back to a full rewrite.
    private func swapRemoveOnDisk(deadRows: [Int]) throws -> Bool {
        let recordSize = 24 + dimension * 2
        let expectedBytes = ids.count * recordSize
        let fd = Darwin.open(file.path, O_RDWR)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, Int(st.st_size) == expectedBytes else { return false }

        var patchedSlots: [Int] = []
        patchedSlots.reserveCapacity(deadRows.count)

        // Process dead rows from highest index to lowest so tail swaps never invalidate earlier indices.
        for row in deadRows.reversed() {
            let lastRow = ids.count - 1
            let deadID = ids[row]
            rowByID.removeValue(forKey: deadID)
            if row != lastRow {
                let movedID = ids[lastRow]
                let movedStamp = stamps[lastRow]
                ids[row] = movedID
                stamps[row] = movedStamp
                rowByID[movedID] = row
                let dstBase = row * dimension
                let srcBase = lastRow * dimension
                matrix.withUnsafeMutableBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    base.advanced(by: dstBase).update(from: base.advanced(by: srcBase), count: dimension)
                }
                patchedSlots.append(row)
            }
            ids.removeLast()
            stamps.removeLast()
            matrix.removeLast(dimension)
        }

        if ids.isEmpty {
            guard ftruncate(fd, 0) == 0 else { return false }
            return true
        }

        var recordBuf = Data()
        recordBuf.reserveCapacity(recordSize)
        let remaining = ids.count
        for slot in patchedSlots where slot < remaining {
            recordBuf.removeAll(keepingCapacity: true)
            let base = slot * dimension
            Self.appendRecord(
                id: ids[slot],
                stamp: stamps[slot],
                vector: matrix[base..<(base + dimension)],
                to: &recordBuf
            )
            let offset = off_t(slot * recordSize)
            let wrote = recordBuf.withUnsafeBytes { raw -> Int in
                guard let ptr = raw.baseAddress else { return -1 }
                return pwrite(fd, ptr, raw.count, offset)
            }
            guard wrote == recordSize else { return false }
        }
        guard ftruncate(fd, off_t(remaining * recordSize)) == 0 else { return false }
        return true
    }

    private func compact(keeping shouldKeep: (UUID) -> Bool) {
        var newIDs: [UUID] = []
        var newStamps: [UInt64] = []
        var newMatrix = ContiguousArray<Float>()
        var newRowByID: [UUID: Int] = [:]
        newIDs.reserveCapacity(ids.count)
        newStamps.reserveCapacity(stamps.count)
        newMatrix.reserveCapacity(matrix.count)
        newRowByID.reserveCapacity(ids.count)

        for row in 0..<ids.count {
            let id = ids[row]
            guard shouldKeep(id) else { continue }
            let nextRow = newIDs.count
            newIDs.append(id)
            newStamps.append(stamps[row])
            let base = row * dimension
            newMatrix.append(contentsOf: matrix[base..<(base + dimension)])
            newRowByID[id] = nextRow
        }

        ids = newIDs
        stamps = newStamps
        matrix = newMatrix
        rowByID = newRowByID
    }

    // MARK: File

    private func rewrite() throws {
        let recordSize = 24 + dimension * 2
        var data = Data()
        data.reserveCapacity(ids.count * recordSize)
        for row in 0..<ids.count {
            let base = row * dimension
            Self.appendRecord(
                id: ids[row],
                stamp: stamps[row],
                vector: matrix[base..<(base + dimension)],
                to: &data
            )
        }
        try data.write(to: file, options: .atomic)
    }

    private func append(_ chunk: Data) throws {
        guard let handle = try? FileHandle(forWritingTo: file) else {
            try chunk.write(to: file, options: .atomic)
            return
        }
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: chunk)
    }

    private static func appendRecord<C: Collection>(
        id: UUID,
        stamp: UInt64,
        vector: C,
        to data: inout Data
    ) where C.Element == Float {
        let dim = vector.count
        let oldCount = data.count
        let recordSize = 24 + dim * 2
        data.count = oldCount + recordSize
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress?.advanced(by: oldCount) else { return }
            withUnsafeBytes(of: id.uuid) { base.copyMemory(from: $0.baseAddress!, byteCount: 16) }
            withUnsafeBytes(of: stamp) { base.advanced(by: 16).copyMemory(from: $0.baseAddress!, byteCount: 8) }
            let dstPtr = base.advanced(by: 24)
            let converted = vector.withContiguousStorageIfAvailable { src -> Bool in
                guard let srcPtr = src.baseAddress else { return false }
                var srcBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: srcPtr),
                    height: 1,
                    width: vImagePixelCount(dim),
                    rowBytes: dim * MemoryLayout<Float>.stride
                )
                var dstBuf = vImage_Buffer(
                    data: dstPtr,
                    height: 1,
                    width: vImagePixelCount(dim),
                    rowBytes: dim * MemoryLayout<UInt16>.stride
                )
                return vImageConvert_PlanarFtoPlanar16F(&srcBuf, &dstBuf, 0) == kvImageNoError
            } ?? false
            if !converted {
                var offset = 0
                for v in vector {
                    let h = Float16(v)
                    withUnsafeBytes(of: h) { dstPtr.advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: 2) }
                    offset += 2
                }
            }
        }
    }

    private struct Loaded {
        var ids: [UUID] = []
        var stamps: [UInt64] = []
        var matrix = ContiguousArray<Float>()
        var rowByID: [UUID: Int] = [:]
        var validByteCount = 0
        var needsRepair = false
    }

    /// Reads all complete records; a partial trailing record from an interrupted write is truncated
    /// rather than discarding the entire vector index.
    private static func read(_ file: URL, dimension: Int) -> Loaded {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), !data.isEmpty else { return Loaded() }
        let header = 24
        let size = header + dimension * 2
        let completeRecords = data.count / size
        let validByteCount = completeRecords * size
        let needsRepair = validByteCount != data.count

        var loaded = Loaded(validByteCount: validByteCount, needsRepair: needsRepair)
        guard completeRecords > 0 else { return loaded }

        loaded.ids.reserveCapacity(completeRecords)
        loaded.stamps.reserveCapacity(completeRecords)
        loaded.matrix = ContiguousArray<Float>(repeating: 0, count: completeRecords * dimension)
        loaded.rowByID.reserveCapacity(completeRecords)

        data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            loaded.matrix.withUnsafeMutableBufferPointer { matBuf in
                guard let matBase = matBuf.baseAddress else { return }
                let halfRowBytes = dimension * MemoryLayout<UInt16>.stride
                let floatRowBytes = dimension * MemoryLayout<Float>.stride
                for r in 0..<completeRecords {
                    let start = r * size
                    let id = UUID(uuid: raw.loadUnaligned(fromByteOffset: start, as: uuid_t.self))
                    let stamp = raw.loadUnaligned(fromByteOffset: start + 16, as: UInt64.self)
                    let targetRow: Int
                    if let existing = loaded.rowByID[id] {
                        loaded.stamps[existing] = stamp
                        targetRow = existing
                    } else {
                        targetRow = loaded.ids.count
                        loaded.ids.append(id)
                        loaded.stamps.append(stamp)
                        loaded.rowByID[id] = targetRow
                    }
                    var srcBuf = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: rawBase.advanced(by: start + header)),
                        height: 1,
                        width: vImagePixelCount(dimension),
                        rowBytes: halfRowBytes
                    )
                    var dstBuf = vImage_Buffer(
                        data: matBase.advanced(by: targetRow * dimension),
                        height: 1,
                        width: vImagePixelCount(dimension),
                        rowBytes: floatRowBytes
                    )
                    vImageConvert_Planar16FtoPlanarF(&srcBuf, &dstBuf, 0)
                }
            }
        }
        if loaded.ids.count < completeRecords {
            loaded.matrix.removeLast((completeRecords - loaded.ids.count) * dimension)
        }
        return loaded
    }

    private static func truncate(_ file: URL, to byteCount: Int) {
        guard let handle = try? FileHandle(forUpdating: file) else { return }
        defer { try? handle.close() }
        try? handle.truncate(atOffset: UInt64(byteCount))
    }

    /// FNV-1a, not `Hasher`: the stamp is compared across launches.
    private static func stamp(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
    }
}
