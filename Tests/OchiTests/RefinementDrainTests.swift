import Foundation
import Testing

@testable import Ochi

@Suite("Refinement drain")
struct RefinementDrainTests {
    private func store(texts: Int = 1) async throws -> ClipStore {
        let store = try ClipStore.inMemory()
        for i in 0..<texts {
            try await store.upsert(.text("clip number \(i)"), source: "test")
        }
        return store
    }

    @Test func aDeclinedRowIsStampedAndLeavesTheWorkList() async throws {
        let store = try await store()
        let drain = RefinementDrain(refiner: FakeRefiner(), store: store, isEnabled: true)

        await drain.kick()
        await drain.settle()

        let record = try #require(await store.records().first)
        #expect(record.kind == .text)
        #expect(record.isRefined(by: FakeRefiner.stampKey))
    }

    @Test func oldRowsComeBackWhenTheyNeedWorkAgain() async throws {
        let store = try ClipStore.inMemory()
        for i in 0..<3 {
            try await store.upsert(.text("clip \(i)"), source: "test", now: Date(timeIntervalSince1970: Double(i)))
        }
        func pending(blockedBy: [String] = []) async throws -> [String?] {
            try await store.pending(kinds: [.text], key: "k", blockedBy: blockedBy, limit: 10).map(\.previewText)
        }
        // Blocked rows must stay in range for the scan that follows the blocker's stamp.
        #expect(try await pending(blockedBy: ["first"]).isEmpty)
        #expect(try await pending().count == 3)

        let rows = try await store.records()
        for row in rows { try await store.apply(.stamped(row.id), key: "k", claimed: [.text]) }
        #expect(try await pending().isEmpty)
        #expect(try await pending().isEmpty)

        let oldest = try #require(rows.last)
        _ = try await store.setText(oldest.id, "edited")
        #expect(try await pending() == ["edited"])

        try await store.apply(.stamped(oldest.id), key: "k", claimed: [.text])
        #expect(try await pending().isEmpty)
        var snapshot = try #require(try await store.snapshots([oldest.id]).first)
        snapshot.refinedAt = [:]
        try await store.delete([oldest.id])
        try await store.restore([snapshot])
        #expect(try await pending() == ["edited"])
    }

    @Test func kickIsSingleFlight() async throws {
        let store = try await store(texts: 6)
        let gate = Gate()
        let calls = Tally()
        let refiner = FakeRefiner(verdict: { record in
            await calls.increment()
            await gate.wait()
            return .stamped(record.id)
        })
        let drain = RefinementDrain(refiner: refiner, store: store, isEnabled: true)

        await drain.kick()
        await drain.kick()
        await drain.kick()
        while await calls.value < 1 { await Task.yield() }
        #expect(await calls.value == 1)

        await gate.open()
        await drain.settle()
        #expect(await calls.value == 6)
    }

    @Test func aBatchIsRequeriedSoLateArrivalsAreCaught() async throws {
        let store = try await store(texts: 2)
        let refiner = FakeRefiner(batchLimit: 1)
        let drain = RefinementDrain(refiner: refiner, store: store, isEnabled: true)

        await drain.kick()
        await drain.settle()

        #expect(try await store.records().allSatisfy { $0.isRefined(by: FakeRefiner.stampKey) })
    }

    @Test func disablingCancelsAndLeavesTheRestUnstamped() async throws {
        let store = try await store(texts: 8)
        let gate = Gate()
        let refiner = FakeRefiner(batchLimit: 1, verdict: { record in
            await gate.wait()
            return .stamped(record.id)
        })
        let drain = RefinementDrain(refiner: refiner, store: store, isEnabled: true)

        await drain.kick()
        await drain.update(refiner: refiner, isEnabled: false)
        await gate.open()
        await drain.settle()

        let stamped = try await store.records().filter { $0.isRefined(by: FakeRefiner.stampKey) }
        #expect(stamped.count < 8)
    }

    @Test func perItemCadenceRefreshesOncePerChangedRow() async throws {
        let store = try await store(texts: 6)
        let refreshes = Tally()
        let refiner = FakeRefiner(
            cadence: .perItem,
            verdict: { ClipPatch(id: $0.id, kind: .code, detail: .code(language: "swift")) }
        )
        let drain = RefinementDrain(refiner: refiner, store: store, isEnabled: true) {
            await refreshes.increment()
        }

        await drain.kick()
        await drain.settle()

        #expect(await refreshes.value == 6)
    }

    @Test func perBatchCadenceRefreshesOncePerBatch() async throws {
        let store = try await store(texts: 6)
        let refreshes = Tally()
        let refiner = FakeRefiner(
            cadence: .perBatch,
            verdict: { ClipPatch(id: $0.id, kind: .code, detail: .code(language: "swift")) }
        )
        let drain = RefinementDrain(refiner: refiner, store: store, isEnabled: true) {
            await refreshes.increment()
        }

        await drain.kick()
        await drain.settle()

        #expect(await refreshes.value == 1)
    }

    @Test func aSweepThatChangedNothingDoesNotRefresh() async throws {
        let store = try await store(texts: 6)
        let refreshes = Tally()
        let drain = RefinementDrain(refiner: FakeRefiner(), store: store, isEnabled: true) {
            await refreshes.increment()
        }

        await drain.kick()
        await drain.settle()

        #expect(await refreshes.value == 0)
    }

    @Test func resetAlwaysRefreshes() async throws {
        let store = try await store()
        let refreshes = Tally()
        let drain = RefinementDrain(refiner: FakeRefiner(), store: store, isEnabled: false) {
            await refreshes.increment()
        }

        await drain.reset()

        #expect(await refreshes.value == 1)
    }

    @Test func aDisabledDrainNeverRefines() async throws {
        let store = try await store(texts: 4)
        let calls = Tally()
        let refiner = FakeRefiner(verdict: { record in
            await calls.increment()
            return .stamped(record.id)
        })
        let drain = RefinementDrain(refiner: refiner, store: store, isEnabled: false)

        await drain.kick()
        await drain.settle()

        #expect(await calls.value == 0)
    }
}
