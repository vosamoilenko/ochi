import Foundation
import Testing

@testable import Ochi

@Suite("Refinement precedence")
struct RefinementPrecedenceTests {
    private let address = AddressGeocodeRefiner.stampKey
    private let code = CodeDetectRefiner.stampKey

    private func store(_ text: String = "let x = 1") async throws -> ClipStore {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text(text), source: "test")
        return store
    }

    private func pending(_ store: ClipStore, _ key: String, blockedBy: [String]) async throws -> [ClipRecord] {
        try await store.pending(kinds: [.text], key: key, blockedBy: blockedBy, limit: 32)
    }

    // MARK: The order itself

    @Test func onlyOverlappingRefinersBlock() {
        let refiners = ClipTypes.refiners(blobs: nil, code: CodeSettings())
        let allOn: (String) -> Bool = { _ in true }

        #expect(ClipTypes.blockers(before: 0, in: refiners, isEnabled: allOn).isEmpty)
        #expect(ClipTypes.blockers(before: 1, in: refiners, isEnabled: allOn) == [address])
        #expect(ClipTypes.blockers(before: 2, in: refiners, isEnabled: allOn).isEmpty)
    }

    @Test func aDisabledRefinerDoesNotBlock() {
        let refiners = ClipTypes.refiners(blobs: nil, code: CodeSettings())
        let mapsOff: (String) -> Bool = { $0 != AddressGeocodeRefiner.stampKey }

        #expect(ClipTypes.blockers(before: 1, in: refiners, isEnabled: mapsOff).isEmpty)
    }

    // MARK: The work list

    @Test func codeWaitsForAddressOnAnUnstampedRow() async throws {
        let store = try await store()

        #expect(try await pending(store, address, blockedBy: []).count == 1)
        #expect(try await pending(store, code, blockedBy: [address]).isEmpty)
    }

    @Test func aStampedRowIsReleasedToTheRefinerBehindIt() async throws {
        let store = try await store()
        let record = try #require(await store.records().first)

        try await store.apply(.stamped(record.id), key: address, claimed: [.text])

        #expect(try await pending(store, code, blockedBy: [address]).count == 1)
    }

    @Test func withTheLeaderDisabledTheRowGoesStraightToCode() async throws {
        let store = try await store()
        #expect(try await pending(store, code, blockedBy: []).count == 1)
    }

    @Test func theLeaderClaimsAContestedClipAndTheFollowerTakesItWhenTheLeaderIsOff() async throws {
        let greedy = FakeRefiner(verdict: {
            ClipPatch(id: $0.id, kind: .code, detail: .code(language: "swift"))
        })
        let resolved = ResolvedAddress(
            title: "1 Infinite Loop",
            subtitle: "Cupertino, CA",
            latitude: 37.3318,
            longitude: -122.0312
        )
        let leader = AddressGeocodeRefiner(geocode: { _ in resolved }, pace: .zero)

        let contested = try await store("1 Infinite Loop, Cupertino, CA 95014")
        try await refineAll(leader, in: contested)
        try await refineAll(greedy, in: contested, blockedBy: [address])
        #expect(try await contested.records().first?.kind == .address)

        let uncontested = try await store("1 Infinite Loop, Cupertino, CA 95014")
        try await refineAll(greedy, in: uncontested, blockedBy: [])
        #expect(try await uncontested.records().first?.kind == .code)
    }

    // MARK: Reset

    @Test func aCodeResetLetsTheLeaderClaimTheRowOnceItIsOn() async throws {
        let store = try await store("1 Infinite Loop, Cupertino, CA 95014")
        let greedy = FakeRefiner(verdict: {
            ClipPatch(id: $0.id, kind: .code, detail: .code(language: "swift"))
        })

        try await refineAll(greedy, in: store, blockedBy: [])
        #expect(try await store.records().first?.kind == .code)
        #expect(try await pending(store, address, blockedBy: []).isEmpty)

        try await store.reset(
            key: FakeRefiner.stampKey,
            produced: greedy.producedKinds,
            claimed: greedy.claimedKinds,
            slot: greedy.detailSlot
        )
        #expect(try await pending(store, address, blockedBy: []).count == 1)
    }

    @Test func aCodeResetWithMapsOffJustRejudgesCode() async throws {
        let store = try await store("git rebase -i main")

        try await refineAll(CodeDetectRefiner(), in: store)
        #expect(try await store.records().first?.kind == .code)

        try await store.reset(key: code, produced: [.code], claimed: [.text], slot: .code)
        var strict = CodeSettings()
        strict.sensitivity = .strict
        try await refineAll(CodeDetectRefiner(tuning: strict.tuning), in: store)

        #expect(try await store.records().first?.kind == .text)
    }

    @Test func aCodeResetDoesNotPutAnAlreadyJudgedRowBackOnTheAddressList() async throws {
        let store = try await store()
        let id = try #require(await store.records().first?.id)
        try await store.apply(.stamped(id), key: address, claimed: [.text])
        try await refineAll(CodeDetectRefiner(), in: store, blockedBy: [address])

        try await store.reset(key: code, produced: [.code], claimed: [.text], slot: .code)

        #expect(try await pending(store, address, blockedBy: []).isEmpty)
        #expect(try await pending(store, code, blockedBy: [address]).count == 1)
    }
}
