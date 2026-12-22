import Foundation
import Testing

@testable import Ochi

struct RetentionCostTests {
    private func addImages(_ count: Int, to store: ClipStore) async throws {
        for index in 0..<count {
            try await store.upsert(
                .image(data: Data(repeating: UInt8(index), count: 100), type: "public.png"),
                source: "test",
                now: Date(timeIntervalSince1970: 1_000 + Double(index))
            )
        }
    }

    @Test func textIsNeverPruned() async throws {
        let store = try ClipStore.inMemory()
        for index in 0..<600 {
            try await store.upsert(.text("clip \(index)"), source: "test")
        }
        #expect(try await store.records().count == 600)
        #expect(await store.retentionRowReads == 0)
    }

    @Test func anImagePastTheBudgetDropsTheOldest() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("note"), source: "test", now: .distantPast)
        try await store.setImageBudget(300)
        try await addImages(5, to: store)

        let survivors = try await store.records()
        #expect(survivors.filter { $0.kind == .image }.map(\.lastCopiedAt.timeIntervalSince1970) == [1_004, 1_003, 1_002])
        #expect(survivors.contains { $0.previewText == "note" })
    }

    @Test func loweringTheBudgetReportsWhatItPruned() async throws {
        let store = try ClipStore.inMemory()
        try await addImages(5, to: store)
        #expect(try await store.setImageBudget(300).count == 2)
        #expect(try await store.records().count == 3)
    }

    @Test func unstarringAnImagePrunesWhatItUncovered() async throws {
        let store = try ClipStore.inMemory()
        try await store.setImageBudget(300)
        try await addImages(3, to: store)
        let oldest = try #require(try await store.records().last)
        try await store.setFavorite(oldest.id, true)
        try await store.upsert(
            .image(data: Data(repeating: 9, count: 100), type: "public.png"),
            source: "test",
            now: Date(timeIntervalSince1970: 2_000)
        )
        #expect(try await store.records().count == 4)

        try await store.setFavorite(oldest.id, false)
        let survivors = try await store.records()
        #expect(survivors.count == 3)
        #expect(!survivors.contains { $0.id == oldest.id })
    }
}
