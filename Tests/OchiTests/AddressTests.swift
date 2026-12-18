import Foundation
import Testing

@testable import Ochi

@Suite struct AddressParserTests {
    @Test func plainStreetAddressIsACandidate() {
        #expect(AddressParser.candidate(in: "1 Infinite Loop, Cupertino, CA 95014") != nil)
    }

    @Test func lowercaseAddressIsACandidate() {
        #expect(AddressParser.candidate(in: "stephansplatz 3, wien") == "Stephansplatz 3, Wien")
    }

    @Test func trimsBeforeMatching() {
        #expect(AddressParser.candidate(in: "  1 Infinite Loop, Cupertino, CA 95014\n") != nil)
    }

    @Test func addressBuriedInProseIsNotACandidate() {
        let prose = """
            Thanks for the note — we ended up moving the whole team last quarter and it took \
            most of the summer to settle in, but everyone seems happy with it now. If you are \
            ever nearby, the new office is at 1 Infinite Loop, Cupertino, CA 95014.
            """
        #expect(AddressParser.candidate(in: prose) == nil)
    }

    @Test func bareCityIsNotACandidate() {
        #expect(AddressParser.candidate(in: "Berlin") == nil)
        #expect(AddressParser.candidate(in: "Vienna") == nil)
    }

    @Test func cityWithAStateIsACandidate() {
        #expect(AddressParser.candidate(in: "Cupertino, CA 95014") != nil)
    }

    @Test func ordinaryTextIsNotACandidate() {
        #expect(AddressParser.candidate(in: "let x = 1") == nil)
        #expect(AddressParser.candidate(in: "https://example.com/a/b") == nil)
        #expect(AddressParser.candidate(in: "#4F46E5") == nil)
        #expect(AddressParser.candidate(in: "") == nil)
    }

    @Test func overlongTextIsNotScanned() {
        let padding = String(repeating: "x", count: AddressParser.maxLength)
        #expect(AddressParser.candidate(in: "1 Infinite Loop, Cupertino, CA 95014 " + padding) == nil)
    }

    @Test func candidateIsTheMatchNotTheWholeClip() throws {
        let candidate = try #require(
            AddressParser.candidate(in: "Apple Park\n1 Infinite Loop, Cupertino, CA 95014")
        )
        #expect(!candidate.contains("Apple Park"))
        #expect(candidate.contains("Infinite Loop"))
    }
}

@Suite struct AddressDetectionTests {
    static let sample = ResolvedAddress(
        title: "1 Infinite Loop",
        subtitle: "Cupertino, CA",
        latitude: 37.3318,
        longitude: -122.0312
    )

    private func refiner(
        geocode: @escaping @Sendable (String) async -> ResolvedAddress? = { _ in sample }
    ) -> AddressGeocodeRefiner {
        AddressGeocodeRefiner(geocode: geocode, pace: .zero)
    }

    @Test func resolvedAddressBecomesAnAddressClip() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("1 Infinite Loop, Cupertino, CA 95014"), source: "test")

        try await refineAll(refiner(), in: store)

        let record = try #require(await store.records().first)
        #expect(record.kind == .address)
        #expect(record.addressTitle == "1 Infinite Loop")
        #expect(record.latitude == Self.sample.latitude)
        #expect(record.previewText == "1 Infinite Loop, Cupertino, CA 95014")
    }

    @Test func proseIsStampedWithoutGeocoding() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("just some notes to myself"), source: "test")

        let calls = Tally()
        try await refineAll(refiner(geocode: { _ in
            await calls.increment()
            return Self.sample
        }), in: store)

        let record = try #require(await store.records().first)
        #expect(record.kind == .text)
        #expect(record.isRefined(by: AddressGeocodeRefiner.stampKey))
        #expect(await calls.value == 0)
    }

    @Test func unresolvedAddressIsStampedAndStaysText() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("1 Nonexistent Street, Nowhere, ZZ 00000"), source: "test")

        try await refineAll(refiner(geocode: { _ in nil }), in: store)

        let record = try #require(await store.records().first)
        #expect(record.kind == .text)
        #expect(record.isRefined(by: AddressGeocodeRefiner.stampKey))
        #expect(try await store.pending(
            kinds: [.text],
            key: AddressGeocodeRefiner.stampKey,
            blockedBy: [],
            limit: 32
        ).isEmpty)
    }

    @Test func aDisabledDrainTouchesNothing() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("1 Infinite Loop, Cupertino, CA 95014"), source: "test")

        let drain = RefinementDrain(refiner: refiner(), store: store, isEnabled: false)
        await drain.kick()
        await drain.settle()

        let record = try #require(await store.records().first)
        #expect(record.kind == .text)
        #expect(!record.isRefined(by: AddressGeocodeRefiner.stampKey))
    }

    @Test func aClaimedRowIsDeclinedButStillStamped() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("let x = 1"), source: "test")
        let id = try #require(await store.records().first?.id)
        try await store.apply(
            ClipPatch(id: id, kind: .code, detail: .code(language: "swift")),
            key: CodeDetectRefiner.stampKey,
            claimed: [.text]
        )

        try await store.apply(
            ClipPatch(id: id, kind: .address, detail: .address(Self.sample)),
            key: AddressGeocodeRefiner.stampKey,
            claimed: [.text]
        )

        let record = try #require(await store.records().first)
        #expect(record.kind == .code)
        #expect(record.addressTitle == nil)
        #expect(record.isRefined(by: AddressGeocodeRefiner.stampKey))
    }
}
