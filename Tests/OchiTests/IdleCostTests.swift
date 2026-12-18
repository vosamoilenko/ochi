import AppKit
import Foundation
import SwiftData
import Testing

@testable import Ochi

struct IdleCostTests {
    // MARK: - the capture poll's change-count gate

    /// Never `.general`: these run alongside a real clipboard.
    private func scratchPasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("NotchClipboardTests.poll.\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    @MainActor
    @Test func theGateReadsNothingWhenTheChangeCountHasNotMoved() {
        let pasteboard = scratchPasteboard()
        pasteboard.setString("hello", forType: .string)
        let count = pasteboard.changeCount

        #expect(PasteboardReading.current(ifChangedFrom: count, pasteboard: pasteboard, debug: false) == nil)
    }

    @MainActor
    @Test func theGateStillReadsWhenTheChangeCountHasMoved() throws {
        let pasteboard = scratchPasteboard()
        pasteboard.setString("hello", forType: .string)

        let reading = try #require(
            PasteboardReading.current(ifChangedFrom: -1, pasteboard: pasteboard, debug: false)
        )
        #expect(reading.changeCount == pasteboard.changeCount)
        #expect(reading.snapshot.plainText == "hello")
    }

    @MainActor
    @Test func theGateReportsTheCountItsSnapshotWasTakenUnder() throws {
        let pasteboard = scratchPasteboard()
        pasteboard.setString("first", forType: .string)
        let first = try #require(
            PasteboardReading.current(ifChangedFrom: -1, pasteboard: pasteboard, debug: false)
        )
        pasteboard.clearContents()
        pasteboard.setString("second", forType: .string)
        let second = try #require(
            PasteboardReading.current(ifChangedFrom: first.changeCount, pasteboard: pasteboard, debug: false)
        )

        #expect(second.snapshot.plainText == "second")
        #expect(second.changeCount > first.changeCount)
    }

    @Test func aCaptureLandsWhenTheCountMovesAndNotWhenItDoesNot() async throws {
        let service = ClipboardService(store: try ClipStore.inMemory(), initialChangeCount: 0)
        let reading = { (count: Int, text: String) in
            PasteboardReading(
                changeCount: count,
                snapshot: PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: text),
                sourceBundleID: "com.apple.Terminal"
            )
        }
        #expect(await service.handle(reading(1, "hello")) == .text("hello"))
        #expect(await service.handle(reading(1, "different")) == nil)
        #expect(await service.handle(reading(2, "later")) == .text("later"))
    }

    // MARK: - prune's narrow read

    @Test func theNarrowRowProjectionPrunesTheSameSetAsAWholeRecord() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let records = (0..<10).map { index in
            ClipRecord(
                id: UUID(),
                contentHash: "hash-\(index)",
                kind: index.isMultiple(of: 3) ? .image : .text,
                createdAt: now,
                lastCopiedAt: now.addingTimeInterval(-Double(index)),
                isFavorite: index == 1 || index == 8,
                sourceBundleID: "com.apple.Terminal",
                byteSize: 0
            )
        }

        #expect(
            Retention.idsToPrune(records, limitPerKind: 2)
                == Retention.idsToPrune(records.map(Retention.Row.init), limitPerKind: 2)
        )
    }

    @Test func pruningKeepsExactlyTheRetentionLimit() async throws {
        let store = try ClipStore.inMemory()
        // 10 is `Preferences.retentionRange.lowerBound`; a smaller limit is clamped up to it.
        try await store.setRetentionLimit(10)
        for index in 0..<16 {
            try await store.upsert(
                .text("clip \(index)"),
                source: "com.apple.Terminal",
                now: Date(timeIntervalSince1970: 1_000 + Double(index))
            )
        }

        let survivors = try await store.records()
        #expect(survivors.count == 10)
        #expect(Set(survivors.map(\.contentHash)).count == 10)
    }

    // MARK: - the batched deliver

    @MainActor
    @Test func aPastedBatchKeepsItsGatheredOrderAcrossTwoPastes() async throws {
        let clips = (0..<9).map { index in
            Clip(
                id: UUID(),
                kind: .text,
                createdAt: Date(timeIntervalSince1970: 10_000 - Double(index)),
                isFavorite: false,
                sourceBundleID: "com.apple.TextEdit",
                text: "clip \(index)"
            )
        }
        let model = AppModel(clips: clips)
        let gathered = clips.map(\.id)

        // `work` delivers nothing, so a `.auto` paste never types into the frontmost app.
        model.deliver(clips) { nil }
        let first = model.clips.sorted { $0.createdAt > $1.createdAt }.map(\.id)
        model.deliver(clips) { nil }
        let second = model.clips.sorted { $0.createdAt > $1.createdAt }.map(\.id)

        #expect(first == gathered)
        #expect(second == gathered)
    }

    @Test func theBatchedTouchWritesEveryStamp() async throws {
        let store = try ClipStore.inMemory()
        for index in 0..<4 {
            try await store.upsert(
                .text("clip \(index)"),
                source: "com.apple.Terminal",
                now: Date(timeIntervalSince1970: 1_000 + Double(index))
            )
        }
        let ids = try await store.records().map(\.id)
        let base = Date(timeIntervalSince1970: 5_000)
        let stamps = Dictionary(
            uniqueKeysWithValues: ids.enumerated().map { ($1, base.addingTimeInterval(-0.001 * Double($0))) }
        )

        try await store.touch(stamps.merging([UUID(): base], uniquingKeysWith: { first, _ in first }))

        let written = Dictionary(
            uniqueKeysWithValues: try await store.records().map { ($0.id, $0.lastCopiedAt) }
        )
        for (id, stamp) in stamps {
            #expect(written[id]?.timeIntervalSince1970 == stamp.timeIntervalSince1970)
        }
    }
}
