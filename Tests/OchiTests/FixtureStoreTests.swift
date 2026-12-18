import Foundation
import Testing

@testable import Ochi

/// `.serialized` because two tests `setenv` `NOTCH_SEED_FIXTURE` and `NOTCH_SEED_NO_STAMP`, and the
/// environment is process-global.
@Suite(.serialized) struct FixtureStoreTests {
    private func seeded() async throws -> (store: ClipStore, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = try ClipStore.inMemory()
        try await FixtureStore.seed(into: store, blobs: try BlobStore(root: root), root: root)
        return (store, root)
    }

    @Test func everyKindGetsACard() async throws {
        let (store, root) = try await seeded()
        defer { try? FileManager.default.removeItem(at: root) }
        let kinds = Set(try await store.records().map(\.kind))
        #expect(kinds == Set(ClipKind.allCases))
    }

    @Test func nothingCollapsesIntoAnythingElse() async throws {
        let (store, root) = try await seeded()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try await store.records().count == 8)
    }

    @Test func theFileCardPointsAtFilesThatExist() async throws {
        let (store, root) = try await seeded()
        defer { try? FileManager.default.removeItem(at: root) }
        let record = try #require(try await store.records().first { $0.kind == .file })
        let paths = try #require(record.filePaths)
        #expect(!paths.isEmpty)
        #expect(paths.allSatisfy(FileManager.default.fileExists(atPath:)))
    }

    @Test func everyNamedBlobWasActuallyWritten() async throws {
        let (store, root) = try await seeded()
        defer { try? FileManager.default.removeItem(at: root) }
        let blobs = try BlobStore(root: root)
        let names = try await store.liveBlobFilenames()
        #expect(names.count == 3)
        for name in names {
            #expect(await blobs.blobData(name) != nil, "missing blob \(name)")
        }
    }

    @Test func seedingTwiceChangesNothing() async throws {
        let (store, root) = try await seeded()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await store.records()
        try await FixtureStore.seed(into: store, blobs: try BlobStore(root: root), root: root)
        #expect(try await store.records() == before)
    }

    @Test func noRowIsLeftForARefinerToPickUp() async throws {
        let (store, root) = try await seeded()
        defer { try? FileManager.default.removeItem(at: root) }
        for key in [LinkUnfurlRefiner.stampKey, CodeDetectRefiner.stampKey, AddressGeocodeRefiner.stampKey] {
            let pending = try await store.pending(
                kinds: Set(ClipKind.allCases),
                key: key,
                blockedBy: [],
                limit: 100
            )
            #expect(pending.isEmpty, "\(key) still has \(pending.count) rows")
        }
    }

    @Test func theBacklogKnobUnretiresTheWorkListWithoutUnrefiningTheRows() async throws {
        setenv("NOTCH_SEED_NO_STAMP", "1", 1)
        defer { unsetenv("NOTCH_SEED_NO_STAMP") }
        let (store, root) = try await seeded()
        defer { try? FileManager.default.removeItem(at: root) }

        let pending = try await store.pending(
            kinds: Set(ClipKind.allCases),
            key: LinkUnfurlRefiner.stampKey,
            blockedBy: [],
            limit: 500
        )
        #expect(!pending.isEmpty, "the knob is meant to leave the work list intact")
        #expect(pending.contains { $0.detail != nil },
                "attachDetails still ran, so a drain over these rows applies no change")
    }

    @Test func everyCopyOfTheFixtureIsADistinctShelf() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ClipStore.inMemory()
        try await FixtureStore.seed(into: store, blobs: try BlobStore(root: root), root: root, copies: 3)

        let records = try await store.records()
        #expect(records.count == 24)
        #expect(Set(records.map(\.kind)) == Set(ClipKind.allCases))
        #expect(records.filter { $0.kind == .code }.count == 3)
        #expect(records.filter { $0.kind == .address }.count == 3)
    }

    @Test func theEnvironmentSeamIsReadAndGated() {
        setenv("NOTCH_SEED_FIXTURE", "1", 1)
        defer { unsetenv("NOTCH_SEED_FIXTURE") }
        #expect(DebugOptions.storeDirectory == nil)
        #expect(DebugOptions.seedFixture == false)

        setenv("NOTCH_STORE_DIR", "~/notch-fixture-test", 1)
        defer { unsetenv("NOTCH_STORE_DIR") }
        #expect(DebugOptions.storeDirectory?.path.hasSuffix("/notch-fixture-test") == true)
        #expect(DebugOptions.storeDirectory?.path.contains("~") == false)
        #expect(DebugOptions.seedFixture)
    }
}
