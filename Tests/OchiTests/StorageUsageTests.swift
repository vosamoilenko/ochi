import Foundation
import Testing

@testable import Ochi

@Suite("Storage usage")
struct StorageUsageTests {
    private func makeRoot() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "StorageUsageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ byteCount: Int, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 0x41, count: byteCount).write(to: url)
    }

    private func allocatedSizeOfEverything(under root: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: keys)
            let bytes = values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? values?.fileSize
            total += Int64(bytes ?? 0)
        }
        return total
    }

    @Test("An empty directory measures zero")
    func emptyDirectory() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(StorageUsage.measure(root: root) == .zero)
    }

    @Test("A missing directory measures zero rather than failing")
    func missingDirectory() {
        let missing = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "StorageUsageTests-absent-\(UUID().uuidString)")

        #expect(StorageUsage.measure(root: missing) == .zero)
    }

    @Test("The search model and its vectors count as search, not database")
    func searchBucket() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        try write(8_192, to: root.appending(path: "\(SearchModel.folderName)/vocabulary.bin"))
        try write(4_096, to: root.appending(path: SearchIndex.fileName))

        let usage = StorageUsage.measure(root: root)
        #expect(usage.search == allocatedSizeOfEverything(under: root))
        #expect(usage.database == 0)
        #expect(usage.total == usage.search)
    }

    @Test("Unfinished captures count as captures, not database")
    func captureBucket() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        try write(4_096, to: root.appending(path: "\(StorageUsage.captureFolder)/Unfinished/take.mp4"))

        let usage = StorageUsage.measure(root: root)
        #expect(usage.database == 0)
        #expect(usage.capture > 0)
        #expect(usage.total == allocatedSizeOfEverything(under: root))
    }

    @Test("Each tree lands in its own bucket, and the root's files are the database")
    func buckets() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        try write(4_096, to: root.appending(path: "clips.store"))
        try write(4_096, to: root.appending(path: "clips.store-wal"))
        try write(4_096, to: root.appending(path: "blobs/a.png"))
        try write(4_096, to: root.appending(path: "thumbs/a.png"))

        let usage = StorageUsage.measure(root: root)

        // Allocated size, which the file system is free to round up.
        #expect(usage.database >= 8_192)
        #expect(usage.blobs >= 4_096)
        #expect(usage.thumbnails >= 4_096)
        #expect(usage.total == usage.database + usage.blobs + usage.thumbnails)
    }

    @Test("Nested blob files count, and subdirectories are not counted as database files")
    func nesting() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        try write(4_096, to: root.appending(path: "blobs/nested/deep.png"))

        let usage = StorageUsage.measure(root: root)

        #expect(usage.blobs >= 4_096)
        #expect(usage.database == 0)
    }

    @Test("A subdirectory that is neither blobs nor thumbs still counts, as database")
    func foreignSubdirectory() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        try write(4_096, to: root.appending(path: "clips.store"))
        try write(4_096, to: root.appending(path: "files/quarterly-report.pdf"))

        let usage = StorageUsage.measure(root: root)

        #expect(usage.database >= 8_192)
        #expect(usage.blobs == 0)
        #expect(usage.thumbnails == 0)
    }

    @Test("The vault's row names the Keychain and admits it is outside the total")
    func theVaultRowStatesTheOmission() {
        #expect(StorageUsage.vaultRowLabel.isEmpty == false)
        #expect(StorageUsage.vaultRowDetail.contains("Keychain"))
        #expect(StorageUsage.vaultRowDetail.contains("not counted above"))
    }

    @Test("The total is the three walked buckets, and nothing beyond them")
    func theTotalIsTheWalkedBuckets() {
        let usage = StorageUsage(database: 3, thumbnails: 5, blobs: 7)
        #expect(usage.total == 15)
    }

    @Test("The three buckets sum to the whole directory, counting nothing twice")
    func bucketsSumToTheDirectory() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        try write(4_096, to: root.appending(path: "clips.store"))
        try write(4_096, to: root.appending(path: "annotations/a.png.json"))
        try write(4_096, to: root.appending(path: "blobs/a.png"))
        try write(4_096, to: root.appending(path: "thumbs/a.png"))

        let usage = StorageUsage.measure(root: root)

        #expect(usage.total == allocatedSizeOfEverything(under: root))
        #expect(usage.total == usage.database + usage.blobs + usage.thumbnails)
        #expect(usage.database >= 8_192)
    }

    @Test("Formatting reads in disk units")
    func formatting() {
        #expect(StorageUsage.formatted(0).isEmpty == false)
        #expect(StorageUsage.formatted(5_000_000).contains("MB"))
    }
}
