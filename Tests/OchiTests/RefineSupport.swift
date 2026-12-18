import Foundation
import Testing

@testable import Ochi

/// Synchronous, with no clock: polling a detached task on 20 ms sleeps was flaky.
@discardableResult
func refineAll(
    _ refiner: any ClipRefiner,
    in store: ClipStore,
    blockedBy: [String] = [],
    rounds: Int = 50
) async throws -> Int {
    var applied = 0
    for _ in 0..<rounds {
        let pending = try await store.pending(
            kinds: refiner.claimedKinds,
            key: refiner.key,
            blockedBy: blockedBy,
            limit: refiner.batchLimit
        )
        if pending.isEmpty { return applied }
        for record in pending {
            let patch = await refiner.refine(record)
            try await store.apply(patch, key: refiner.key, claimed: refiner.claimedKinds)
            applied += 1
        }
    }
    Issue.record("\(refiner.key) did not drain in \(rounds) rounds — a refiner is not stamping")
    return applied
}

struct FakeRefiner: ClipRefiner {
    static let stampKey = "test.fake"

    let enabledPreference = RefinerPreference.always
    let claimedKinds: Set<ClipKind>
    let producedKinds: Set<ClipKind>
    let detailSlot: ClipDetail.Slot?
    let refreshCadence: RefreshCadence
    let batchLimit: Int
    let verdict: @Sendable (ClipRecord) async -> ClipPatch

    init(
        claims: Set<ClipKind> = [.text],
        produces: Set<ClipKind> = [.code],
        slot: ClipDetail.Slot? = .code,
        cadence: RefreshCadence = .perBatch,
        batchLimit: Int = 64,
        verdict: @escaping @Sendable (ClipRecord) async -> ClipPatch = { .stamped($0.id) }
    ) {
        self.claimedKinds = claims
        self.producedKinds = produces
        self.detailSlot = slot
        self.refreshCadence = cadence
        self.batchLimit = batchLimit
        self.verdict = verdict
    }

    func refine(_ record: ClipRecord) async -> ClipPatch { await verdict(record) }
}

actor Tally {
    private(set) var value = 0
    func increment() { value += 1 }
}

actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}
