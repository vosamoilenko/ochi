import Foundation
import Testing

@testable import Ochi
@testable import OchiWire

@MainActor
@Suite("The nclip commands") struct NClipCommandTests {
    private func clip(
        _ index: Int,
        favorite: Bool = false,
        vaulted: Bool = false,
        text: String? = nil
    ) -> Clip {
        Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10_000 - Double(index)),
            isFavorite: favorite,
            sourceBundleID: "com.apple.dt.Xcode",
            text: text ?? "clip \(index)",
            isVaulted: vaulted
        )
    }

    private func model(_ clips: [Clip]) -> AppModel {
        AppModel(clips: clips, startExpanded: true)
    }

    private func clips(_ response: WireResponse) -> [WireClip] {
        guard case .clips(let clips) = response else { return [] }
        return clips
    }

    private func error(_ response: WireResponse) -> WireError? {
        guard case .error(let error) = response else { return nil }
        return error
    }

    // MARK: Indexing

    @Test func indexOneIsTheNewestClip() {
        let model = model([clip(2), clip(0), clip(1)])
        let listed = clips(NClipCommands.answer(.list(limit: 10), model: model))
        #expect(listed.map(\.preview) == ["clip 0", "clip 1", "clip 2"])
        #expect(listed.map(\.index) == [1, 2, 3])

        guard case .text(let payload) = NClipCommands.answer(.get(index: 1, reveal: false), model: model)
        else { return #expect(Bool(false), "expected a payload") }
        #expect(payload == "clip 0")
    }

    @Test func anIndexPastTheEndIsNoSuchClipRatherThanTheLastOne() {
        let model = model([clip(0), clip(1)])
        #expect(error(NClipCommands.answer(.get(index: 3, reveal: false), model: model))?.code == .noSuchClip)
        #expect(error(NClipCommands.answer(.remove(index: 9), model: model))?.code == .noSuchClip)
    }

    @Test func theCLIDoesNotInheritThePanelsFilter() {
        let model = model([clip(0), clip(1)])
        model.send(.select(.images))
        #expect(model.visibleClips.isEmpty)
        #expect(clips(NClipCommands.answer(.list(limit: 10), model: model)).count == 2)
    }

    @Test func listRespectsTheLimit() {
        let model = model((0..<10).map { clip($0) })
        #expect(clips(NClipCommands.answer(.list(limit: 3), model: model)).count == 3)
        #expect(clips(NClipCommands.answer(.list(limit: 0), model: model)).isEmpty)
    }

    // MARK: Search

    @Test func searchUsesTheSamePredicateAsThePanel() {
        let clips = [clip(0, text: "alpha beta"), clip(1, text: "gamma")]
        let model = model(clips)
        let found = self.clips(NClipCommands.answer(.search(query: "BETA", limit: 10), model: model))
        #expect(found.map(\.preview) == ["alpha beta"])
        #expect(clips[0].matchesSearch("BETA"))
        #expect(!clips[1].matchesSearch("BETA"))
    }

    @Test func aSearchResultsIndexIsTheOneGetTakes() {
        let model = model([clip(0, text: "gamma"), clip(1, text: "delta"), clip(2, text: "alpha")])
        let found = clips(NClipCommands.answer(.search(query: "alpha", limit: 10), model: model))
        #expect(found.map(\.index) == [3])
        #expect(NClipCommands.answer(.get(index: 3, reveal: false), model: model) == .text("alpha"))
    }

    @Test func textInsideAScreenshotIsSearchable() {
        var shot = clip(0)
        shot.imageText = "Error: card_declined"
        #expect(shot.matchesSearch("CARD_DECLINED"))
    }

    // MARK: Secrets

    @Test func aVaultedClipListsMaskedAndGetsRefused() {
        let model = model([clip(0, vaulted: true, text: ClipStore.vaultMask)])
        let row = clips(NClipCommands.answer(.list(limit: 10), model: model)).first
        #expect(row?.isVaulted == true)
        #expect(row?.preview == ClipStore.vaultMask)

        for reveal in [false, true] {
            let response = NClipCommands.answer(.get(index: 1, reveal: reveal), model: model)
            #expect(error(response)?.code == .secretWithheld)
        }
    }

    @Test func textThatLooksLikeAKeyIsNotWithheld() {
        let model = model([clip(0, text: "sk-live-1234567890abcdef")])

        let row = clips(NClipCommands.answer(.list(limit: 10), model: model)).first
        #expect(row?.isVaulted == false)
        #expect(
            NClipCommands.answer(.get(index: 1, reveal: false), model: model)
                == .text("sk-live-1234567890abcdef")
        )
    }

    @Test func aVaultedClipIsNotPasted() {
        let model = model([clip(0, vaulted: true, text: ClipStore.vaultMask)])
        #expect(error(NClipCommands.answer(.paste(index: 1), model: model))?.code == .secretWithheld)
    }

    // MARK: Mutations

    @Test func removeRefusesAStarredClip() {
        let model = model([clip(0, favorite: true), clip(1)])
        #expect(error(NClipCommands.answer(.remove(index: 1), model: model))?.code == .refused)
        #expect(model.clips.count == 2)

        #expect(NClipCommands.answer(.remove(index: 2), model: model) == .ok)
        #expect(model.clips.count == 1)
    }

    @Test func starSetsAndTogglesTheSameFlagTheShelfDraws() {
        let model = model([clip(0)])
        #expect(NClipCommands.answer(.star(index: 1, on: nil), model: model) == .ok)
        #expect(model.clips[0].isFavorite)
        #expect(NClipCommands.answer(.star(index: 1, on: true), model: model) == .ok)
        #expect(model.clips[0].isFavorite)
        #expect(NClipCommands.answer(.star(index: 1, on: false), model: model) == .ok)
        #expect(!model.clips[0].isFavorite)
    }

    @Test func pushGoesThroughTheCapturePath() {
        let model = model([])
        #expect(NClipCommands.answer(.push(text: "hello from a shell"), model: model) == .ok)
        #expect(model.clips.isEmpty)
        #expect(error(NClipCommands.answer(.push(text: ""), model: model))?.code == .refused)
    }

    @Test func pingAnswersWithoutTouchingTheShelf() {
        #expect(NClipCommands.answer(.ping, model: model([])) == .ok)
    }

    @Test func searchHandlesASCIIFoldingUnicodeAndAllFields() {
        let clip = Clip(
            id: UUID(),
            kind: .file,
            createdAt: Date(),
            isFavorite: false,
            sourceBundleID: "com.apple.finder",
            text: "Café Привіт 👋 HelloWorld",
            colorHex: "#AbCdEf",
            fileName: "Report_Final.PDF",
            filePaths: ["/Users/demo/Docs/Quarter4.xlsx"],
            linkTitle: "Swift Evolution",
            linkSiteName: "GitHub.com",
            addressTitle: "Stephansplatz",
            addressSubtitle: "Wien, Österreich"
        )
        #expect(clip.matchesSearch("   "))
        #expect(clip.matchesSearch("  helloworld  "))
        #expect(clip.matchesSearch("abcdef"))
        #expect(clip.matchesSearch("report_final.pdf"))
        #expect(clip.matchesSearch("quarter4.XLSX"))
        #expect(clip.matchesSearch("SWIFT EVOLUTION"))
        #expect(clip.matchesSearch("github.com"))
        #expect(clip.matchesSearch("stephansplatz"))
        #expect(clip.matchesSearch("CAFÉ"))
        #expect(clip.matchesSearch("привіт"))
        #expect(clip.matchesSearch("österreich"))
        #expect(clip.matchesSearch("👋"))
        #expect(!clip.matchesSearch("not-present"))
    }

    @Test func clipsStaySortedNewestFirstAcrossAllMutations() async throws {
        let older = Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 100),
            isFavorite: false,
            sourceBundleID: "com.apple.Terminal",
            text: "older"
        )
        let newer = Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 200),
            isFavorite: false,
            sourceBundleID: "com.apple.Terminal",
            text: "newer"
        )
        // init sorts unsorted input
        let m = AppModel(clips: [older, newer])
        #expect(m.newestClip?.id == newer.id)
        #expect(m.visibleClips.map(\.id) == [newer.id, older.id])

        // deliver bumps the pasted clip to the front
        m.deliver([older]) { nil }
        #expect(m.newestClip?.id == older.id)
        #expect(m.visibleClips.map(\.id) == [older.id, newer.id])

        // bumpRecency (via pasteFromCLI with no PasteService attached) bumps the clip to the front
        m.pasteFromCLI(newer)
        #expect(m.newestClip?.id == newer.id)
        #expect(m.visibleClips.map(\.id) == [newer.id, older.id])

        // refresh() from ClipStore keeps newest first
        let store = try ClipStore.inMemory(vault: StubSecretVault())
        try await store.upsert(.text("first"), source: "test", now: Date(timeIntervalSince1970: 10))
        try await store.upsert(.text("second"), source: "test", now: Date(timeIntervalSince1970: 20))
        let backed = AppModel(store: store)
        await backed.refresh()
        #expect(backed.newestClip?.text == "second")
        #expect(backed.visibleClips.map(\.text) == ["second", "first"])
    }

    @Test func readOnlyModeRefusesMutationsAndAllowsReads() {
        let model = model([clip(0), clip(1)])
        #expect(NClipCommands.answer(.ping, model: model, allowMutations: false) == .ok)
        #expect(clips(NClipCommands.answer(.list(limit: 10), model: model, allowMutations: false)).count == 2)
        #expect(NClipCommands.answer(.get(index: 1, reveal: false), model: model, allowMutations: false) == .text("clip 0"))

        for mutation in [WireRequest.push(text: "x"), .paste(index: 1), .remove(index: 1), .star(index: 1, on: true)] {
            #expect(error(NClipCommands.answer(mutation, model: model, allowMutations: false))?.code == .refused)
        }
        #expect(model.clips.count == 2)
    }
}
