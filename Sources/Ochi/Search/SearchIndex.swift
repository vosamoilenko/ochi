import Accelerate
import Foundation

/// One vector per clip, kept beside the history. New vectors are appended; removing any rewrites the file,
/// so nothing derived from a deleted or vaulted clip stays on disk.
actor SearchIndex {
    static let fileName = "search-vectors.bin"

    struct Item: Sendable {
        let id: UUID
        let text: String
    }

    struct Hit: Sendable, Equatable {
        let id: UUID
        let score: Float
    }

    private struct Entry {
        let stamp: UInt64
        let vector: [Float]
    }

    private let file: URL
    private let embed: @Sendable (String) async throws -> [Float]
    private let dimension: Int
    private var entries: [UUID: Entry]

    init(file: URL, dimension: Int, embed: @escaping @Sendable (String) async throws -> [Float]) {
        self.file = file
        self.dimension = dimension
        self.embed = embed
        if let saved = Self.read(file, dimension: dimension) {
            entries = saved
        } else {
            entries = [:]
            try? FileManager.default.removeItem(at: file)
        }
    }

    var count: Int { entries.count }

    /// Makes the index hold exactly `items`. Cancelling keeps what is already embedded.
    func sync(_ items: [Item]) async throws {
        let live = Set(items.map(\.id))
        let stamps = items.map { Self.stamp($0.text) }
        let stale = zip(items, stamps).filter { item, stamp in
            entries[item.id].map { $0.stamp != stamp } ?? false
        }.map(\.0.id)
        let dead = entries.keys.filter { !live.contains($0) } + stale
        if !dead.isEmpty {
            for id in dead { entries[id] = nil }
            try rewrite()
        }

        for (item, stamp) in zip(items, stamps) where entries[item.id] == nil {
            try Task.checkCancellation()
            let entry = Entry(stamp: stamp, vector: try await embed(item.text))
            try Task.checkCancellation()
            entries[item.id] = entry
            try append(Self.record(item.id, entry))
        }
    }

    func search(_ query: String) async throws -> [Hit] {
        guard !entries.isEmpty else { return [] }
        let wanted = try await embed(query)
        return entries
            .map { Hit(id: $0.key, score: vDSP.dot(wanted, $0.value.vector)) }
            .sorted { $0.score > $1.score }
    }

    func erase() {
        entries = [:]
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: File

    private func rewrite() throws {
        var data = Data()
        for (id, entry) in entries { data.append(Self.record(id, entry)) }
        try data.write(to: file, options: .atomic)
    }

    private func append(_ record: Data) throws {
        guard let handle = try? FileHandle(forWritingTo: file) else {
            try record.write(to: file, options: .atomic)
            return
        }
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: record)
    }

    private static func record(_ id: UUID, _ entry: Entry) -> Data {
        var data = withUnsafeBytes(of: id.uuid) { Data($0) }
        withUnsafeBytes(of: entry.stamp) { data.append(contentsOf: $0) }
        entry.vector.map(Float16.init).withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// `nil` when the file cannot be trusted and has to go.
    private static func read(_ file: URL, dimension: Int) -> [UUID: Entry]? {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        let header = 24
        let size = header + dimension * 2
        // A partial tail means the app stopped mid-write; appending after it would shift every later record.
        guard data.count.isMultiple(of: size) else { return nil }
        return data.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count, by: size).reduce(into: [:]) { entries, start in
                let id = UUID(uuid: raw.loadUnaligned(fromByteOffset: start, as: uuid_t.self))
                entries[id] = Entry(
                    stamp: raw.loadUnaligned(fromByteOffset: start + 16, as: UInt64.self),
                    vector: (0..<dimension).map {
                        Float(raw.loadUnaligned(fromByteOffset: start + header + $0 * 2, as: Float16.self))
                    }
                )
            }
        }
    }

    /// FNV-1a, not `Hasher`: the stamp is compared across launches.
    private static func stamp(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
    }
}
