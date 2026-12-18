import Foundation
import Testing

@testable import Ochi

struct RetentionCostTests {
    @Test func aCaptureIntoAnUnderLimitStoreReadsNoRows() async throws {
        let store = try ClipStore.inMemory()
        for index in 0..<9 {
            try await store.upsert(.text("clip \(index)"), source: "com.apple.Terminal")
        }

        #expect(await store.retentionRowReads == 0)
    }

    @Test func anOverLimitKindStillPrunesExactlyTheSetRetentionChooses() async throws {
        let store = try ClipStore.inMemory()
        // 10 is `Preferences.retentionRange.lowerBound`; a smaller limit is clamped up to it.
        try await store.setRetentionLimit(10)
        let stamps = (0..<14).map { Date(timeIntervalSince1970: 1_000 + Double($0)) }
        for (index, stamp) in stamps.enumerated() {
            try await store.upsert(.text("clip \(index)"), source: "com.apple.Terminal", now: stamp)
        }

        let survivors = try await store.records()
        #expect(survivors.count == 10)
        #expect(Set(survivors.map(\.contentHash)).count == 10)
        #expect(await store.retentionRowReads > 0)
        let before = await store.retentionRowReads
        try await store.upsert(.text("clip 13"), source: "com.apple.Terminal", now: stamps[13])
        #expect(await store.retentionRowReads == before)
    }

    @Test func anImageBurstDoesNotReadTheTextHistory() async throws {
        let store = try ClipStore.inMemory()
        try await store.setRetentionLimit(10)
        for index in 0..<10 {
            try await store.upsert(.text("clip \(index)"), source: "com.apple.Terminal")
        }
        #expect(await store.retentionRowReads == 0)

        try await store.upsert(.color(hex: "#ff0000"), source: "com.apple.Terminal")
        for index in 10..<13 {
            try await store.upsert(.text("clip \(index)"), source: "com.apple.Terminal")
        }

        let survivors = try await store.records()
        #expect(survivors.filter { $0.kind == .text }.count == 10)
        #expect(survivors.contains { $0.kind == .color })
    }

    @Test func unstarringPrunesTheKindItUncovered() async throws {
        let store = try ClipStore.inMemory()
        try await store.setRetentionLimit(10)
        for index in 0..<10 {
            try await store.upsert(
                .text("clip \(index)"),
                source: "com.apple.Terminal",
                now: Date(timeIntervalSince1970: 1_000 + Double(index))
            )
        }
        let oldest = try #require(try await store.records().last)
        try await store.setFavorite(oldest.id, true)
        try await store.upsert(
            .text("clip 10"),
            source: "com.apple.Terminal",
            now: Date(timeIntervalSince1970: 2_000)
        )
        #expect(try await store.records().count == 11)

        try await store.setFavorite(oldest.id, false)

        let survivors = try await store.records()
        #expect(survivors.count == 10)
        #expect(!survivors.contains { $0.id == oldest.id })
    }

    @Test func starringNeverPrunes() async throws {
        let store = try ClipStore.inMemory()
        try await store.setRetentionLimit(10)
        for index in 0..<10 {
            try await store.upsert(.text("clip \(index)"), source: "com.apple.Terminal")
        }
        let id = try #require(try await store.records().first?.id)
        let before = await store.retentionRowReads

        try await store.setFavorite(id, true)

        #expect(await store.retentionRowReads == before)
        #expect(try await store.records().count == 10)
    }

    @Test func loweringTheLimitPrunesEveryKind() async throws {
        let store = try ClipStore.inMemory()
        for index in 0..<14 {
            try await store.upsert(
                .text("clip \(index)"),
                source: "com.apple.Terminal",
                now: Date(timeIntervalSince1970: 1_000 + Double(index))
            )
        }
        for index in 0..<14 {
            try await store.upsert(
                .color(hex: "#0000\(String(format: "%02x", index))"),
                source: "com.apple.Terminal",
                now: Date(timeIntervalSince1970: 2_000 + Double(index))
            )
        }

        try await store.setRetentionLimit(10)

        let survivors = try await store.records()
        #expect(survivors.filter { $0.kind == .text }.count == 10)
        #expect(survivors.filter { $0.kind == .color }.count == 10)
    }
}
