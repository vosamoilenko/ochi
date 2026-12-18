import Foundation
import Testing

@testable import Ochi

@Suite struct ClipRestoreTests {
    private func removed(
        _ store: ClipStore,
        _ text: String,
        now: Date
    ) async throws -> ClipStore.ClipSnapshot {
        try await store.upsert(.text(text), source: "test", now: now)
        let id = try #require(await store.records().first { $0.previewText == text }?.id)
        let snapshot = try #require(await store.snapshots([id]).first)
        try await store.delete([id])
        return snapshot
    }

    @Test func restoresTheRowUnderItsOriginalIdentifier() async throws {
        let store = try ClipStore.inMemory()
        let stamp = Date(timeIntervalSince1970: 1_000_000)
        let snapshot = try await removed(store, "hello", now: stamp)
        #expect(try await store.records().isEmpty)

        let restored = try await store.restore([snapshot])

        #expect(restored == [snapshot.identifier])
        let rows = try await store.records()
        #expect(rows.count == 1)
        #expect(rows.first?.id == snapshot.identifier)
        #expect(rows.first?.previewText == "hello")
    }

    @Test func restoredRowKeepsItsPlaceOnTheShelf() async throws {
        let store = try ClipStore.inMemory()
        let base = Date(timeIntervalSince1970: 1_000_000)
        let snapshot = try await removed(store, "middle", now: base)
        try await store.upsert(.text("older"), source: "test", now: base - 60)
        try await store.upsert(.text("newer"), source: "test", now: base + 60)

        try await store.restore([snapshot])

        #expect(try await store.records().map(\.previewText) == ["newer", "middle", "older"])
        #expect(try await store.records().first { $0.id == snapshot.identifier }?.lastCopiedAt == base)
    }

    @Test func restoredRowKeepsItsStarAndItsBlob() async throws {
        let store = try ClipStore.inMemory()
        let stamp = Date(timeIntervalSince1970: 1_000_000)
        try await store.upsert(
            .image(data: Data(repeating: 7, count: 32), type: "png"),
            source: "test",
            blobFilename: "shot.png",
            now: stamp
        )
        let id = try #require(await store.records().first?.id)
        try await store.setFavorite(id, true)
        let snapshot = try #require(await store.snapshots([id]).first)
        try await store.delete([id])

        try await store.restore([snapshot])

        let row = try #require(await store.records().first)
        #expect(row.isFavorite)
        #expect(row.blobFilename == "shot.png")
        #expect(row.createdAt == stamp)
        #expect(snapshot.blobFilenames == ["shot.png"])
        #expect(snapshot.heldBytes == 32)
    }

    @Test func aCollidingRestoreIsASilentNoOp() async throws {
        let store = try ClipStore.inMemory()
        let base = Date(timeIntervalSince1970: 1_000_000)
        let snapshot = try await removed(store, "hello", now: base)
        try await store.upsert(.text("hello"), source: "test", now: base + 60)
        let live = try #require(await store.records().first)

        let restored = try await store.restore([snapshot])

        #expect(restored.isEmpty)
        let rows = try await store.records()
        #expect(rows.count == 1)
        #expect(rows.first?.id == live.id)
        #expect(rows.first?.id != snapshot.identifier)
    }

    @Test func restoresABatchAndSkipsOnlyTheCollidingRow() async throws {
        let store = try ClipStore.inMemory()
        let base = Date(timeIntervalSince1970: 1_000_000)
        var snapshots: [ClipStore.ClipSnapshot] = []
        for (offset, text) in ["one", "two", "three"].enumerated() {
            snapshots.append(try await removed(store, text, now: base + Double(offset)))
        }
        try await store.upsert(.text("two"), source: "test", now: base + 500)

        let restored = try await store.restore(snapshots)

        #expect(Set(restored) == Set(snapshots.filter { $0.previewText != "two" }.map(\.identifier)))
        let rows = try await store.records()
        #expect(rows.count == 3)
        #expect(Set(rows.compactMap(\.previewText)) == ["one", "two", "three"])
        #expect(rows.first { $0.previewText == "one" }?.id == snapshots[0].identifier)
    }

    @Test func snapshotsSkipIdsWithNoRow() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("hello"), source: "test")
        let id = try #require(await store.records().first?.id)

        let snapshots = try await store.snapshots([id, UUID()])

        #expect(snapshots.map(\.identifier) == [id])
        #expect(try await store.snapshots([]).isEmpty)
        #expect(try await store.restore([]).isEmpty)
    }

    @Test func restoredRowKeepsItsRefinerStamps() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("https://example.com/a"), source: "test")
        let id = try #require(await store.records().first?.id)
        try await store.apply(
            ClipPatch(id: id, detail: .code(language: "swift")),
            key: CodeDetectRefiner.stampKey,
            claimed: [.text]
        )
        let snapshot = try #require(await store.snapshots([id]).first)
        try await store.delete([id])

        try await store.restore([snapshot])

        let row = try #require(await store.records().first)
        #expect(row.isRefined(by: CodeDetectRefiner.stampKey))
        #expect(row.codeLanguage == "swift")
    }
}
