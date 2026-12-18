import Foundation
import Testing

@testable import Ochi

@Suite struct DetailStorageTests {
    private let preview = LinkPreview(
        title: "Example",
        siteName: "example.com",
        summary: "A page",
        imageFilename: "og.png",
        iconFilename: "icon.png"
    )

    private func linkRow(in store: ClipStore) async throws -> UUID {
        try await store.upsert(.link(url: "https://example.com"), source: "a")
        return try await store.records()[0].id
    }

    @Test func anUnfurlReadsBackThroughTheSameAccessors() async throws {
        let store = try ClipStore.inMemory()
        let id = try await linkRow(in: store)
        try await store.apply(
            ClipPatch(id: id, kind: nil, detail: .link(preview)),
            key: LinkUnfurlRefiner.stampKey,
            claimed: [.link]
        )

        let record = try await store.records()[0]
        #expect(record.linkTitle == "Example")
        #expect(record.linkSiteName == "example.com")
        #expect(record.linkImageFilename == "og.png")
        #expect(record.linkIconFilename == "icon.png")
    }

    @Test func imageTextReadsBackIncludingTheEmptyResult() async throws {
        for text in ["TOTAL  $42.00", ""] {
            let store = try ClipStore.inMemory()
            try await store.upsert(.image(data: Data("png".utf8), type: "public.png"), source: "a")
            let id = try await store.records()[0].id
            try await store.apply(
                ClipPatch(id: id, kind: nil, detail: .imageText(text)),
                key: ImageTextRefiner.stampKey,
                claimed: [.image]
            )

            let record = try await store.records()[0]
            #expect(record.imageText == text)
            #expect(record.kind == .image)
            #expect(record.isRefined(by: ImageTextRefiner.stampKey))
        }
    }

    @Test func anImageWithNoBlobIsStampedRatherThanRetried() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.image(data: Data("png".utf8), type: "public.png"), source: "a")
        var record = try await store.records()[0]

        let patch = await ImageTextRefiner(blobs: nil).refine(record)
        try await store.apply(patch, key: ImageTextRefiner.stampKey, claimed: [.image])

        record = try await store.records()[0]
        #expect(record.isRefined(by: ImageTextRefiner.stampKey))
        #expect(record.imageText == nil)
    }

    @Test func theImageRefinerIsNeverBlocked() {
        let refiners = ClipTypes.refiners(blobs: nil, code: CodeSettings())
        let index = try! #require(refiners.firstIndex { $0.key == ImageTextRefiner.stampKey })
        let blockers = ClipTypes.blockers(before: index, in: refiners, isEnabled: { _ in true })
        #expect(blockers.isEmpty)
    }

    @Test func aGeocodeReadsBackThroughTheSameAccessors() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("1 Infinite Loop"), source: "a")
        let id = try await store.records()[0].id
        let resolved = ResolvedAddress(
            title: "Apple Park",
            subtitle: "Cupertino, CA",
            latitude: 37.3,
            longitude: -122
        )
        try await store.apply(
            ClipPatch(id: id, kind: .address, detail: .address(resolved)),
            key: AddressGeocodeRefiner.stampKey,
            claimed: [.text]
        )

        let record = try await store.records()[0]
        #expect(record.kind == .address)
        #expect(record.addressTitle == "Apple Park")
        #expect(record.addressSubtitle == "Cupertino, CA")
        #expect(record.latitude == 37.3)
        #expect(record.longitude == -122)
        #expect(record.previewText == "1 Infinite Loop")
    }

    @Test func linkBlobsStayLiveWithoutBeingNamedByHand() async throws {
        let store = try ClipStore.inMemory()
        let id = try await linkRow(in: store)
        try await store.apply(
            ClipPatch(id: id, kind: nil, detail: .link(preview)),
            key: LinkUnfurlRefiner.stampKey,
            claimed: [.link]
        )
        #expect(try await store.liveBlobFilenames() == ["og.png", "icon.png"])
    }

    @Test func aResetClearsOnlyItsOwnDetail() async throws {
        let store = try ClipStore.inMemory()
        let id = try await linkRow(in: store)
        try await store.apply(
            ClipPatch(id: id, kind: nil, detail: .link(preview)),
            key: LinkUnfurlRefiner.stampKey,
            claimed: [.link]
        )

        try await store.reset(
            key: CodeDetectRefiner.stampKey,
            produced: [.code],
            claimed: [.text, .link],
            slot: .code
        )
        #expect(try await store.records()[0].linkTitle == "Example")

        try await store.reset(
            key: LinkUnfurlRefiner.stampKey,
            produced: [],
            claimed: [.link],
            slot: .link
        )
        #expect(try await store.records()[0].detail == nil)
    }

    @Test func aDeclineWritesNoDetail() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("just prose"), source: "a")
        let id = try await store.records()[0].id
        try await store.apply(.stamped(id), key: CodeDetectRefiner.stampKey, claimed: [.text])

        let record = try await store.records()[0]
        #expect(record.detail == nil)
        #expect(record.isRefined(by: CodeDetectRefiner.stampKey))
    }

    @Test func everyRefinerNamesItsOwnSwitch() {
        let refiners = ClipTypes.refiners(blobs: nil, code: CodeSettings())
        let preferences = refiners.map(\.enabledPreference)
        #expect(preferences == [.mapPreviews, .codeDetection, .linkPreviews, .imageText])
    }
}
