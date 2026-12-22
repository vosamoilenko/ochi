import Accelerate
import Foundation

/// One vector per clip, kept beside the history. Stored in a contiguous row-major matrix so
/// similarity search executes as a single Accelerate `vDSP_mmul` over all clips. New vectors are
/// appended in batches; removing any rewrites the file so nothing derived from a deleted or vaulted
/// clip stays on disk.
actor SearchIndex {
    static let fileName = "search-vectors.bin"
    private static let appendBatchSize = 32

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

        let hasDead = ids.contains { !live.contains($0) || stale.contains($0) }
        if hasDead {
            compact(keeping: { live.contains($0) && !stale.contains($0) })
            try rewrite()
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

    /// Scores every indexed clip against `query` in one matrix-vector multiply.
    func search(_ query: String) async throws -> [Hit] {
        guard !ids.isEmpty else { return [] }
        let wanted = try await embed(query)
        guard wanted.count == dimension else { return [] }
        return score(against: wanted)
    }

    /// Pure vector scoring path (also usable by benchmarks and callers with a precomputed query vector).
    func score(against wanted: [Float]) -> [Hit] {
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
                    vDSP_mmul(
                        mBase, 1,
                        vBase, 1,
                        oBase, 1,
                        vDSP_Length(n),
                        1,
                        vDSP_Length(dimension)
                    )
                }
            }
        }
        var hits: [Hit] = []
        hits.reserveCapacity(n)
        for i in 0..<n {
            hits.append(Hit(id: ids[i], score: scores[i]))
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
        withUnsafeBytes(of: id.uuid) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: stamp) { data.append(contentsOf: $0) }
        var half = [Float16]()
        half.reserveCapacity(vector.count)
        for v in vector { half.append(Float16(v)) }
        half.withUnsafeBytes { data.append(contentsOf: $0) }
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
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return Loaded() }
        let header = 24
        let size = header + dimension * 2
        let completeRecords = data.count / size
        let validByteCount = completeRecords * size
        let needsRepair = validByteCount != data.count

        var loaded = Loaded(validByteCount: validByteCount, needsRepair: needsRepair)
        guard completeRecords > 0 else { return loaded }

        loaded.ids.reserveCapacity(completeRecords)
        loaded.stamps.reserveCapacity(completeRecords)
        loaded.matrix.reserveCapacity(completeRecords * dimension)
        loaded.rowByID.reserveCapacity(completeRecords)

        data.withUnsafeBytes { raw in
            for r in 0..<completeRecords {
                let start = r * size
                let id = UUID(uuid: raw.loadUnaligned(fromByteOffset: start, as: uuid_t.self))
                let stamp = raw.loadUnaligned(fromByteOffset: start + 16, as: UInt64.self)
                if let existing = loaded.rowByID[id] {
                    loaded.stamps[existing] = stamp
                    let base = existing * dimension
                    for j in 0..<dimension {
                        loaded.matrix[base + j] = Float(
                            raw.loadUnaligned(fromByteOffset: start + header + j * 2, as: Float16.self)
                        )
                    }
                } else {
                    let row = loaded.ids.count
                    loaded.ids.append(id)
                    loaded.stamps.append(stamp)
                    for j in 0..<dimension {
                        loaded.matrix.append(Float(
                            raw.loadUnaligned(fromByteOffset: start + header + j * 2, as: Float16.self)
                        ))
                    }
                    loaded.rowByID[id] = row
                }
            }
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
