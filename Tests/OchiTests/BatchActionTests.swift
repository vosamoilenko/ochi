import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite struct BatchActionTests {
    private func clip(_ index: Int, favorite: Bool = false) -> Clip {
        Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10_000 - Double(index)),
            isFavorite: favorite,
            sourceBundleID: "com.apple.dt.Xcode",
            text: "clip \(index)"
        )
    }

    private func model(_ clips: [Clip]) -> AppModel {
        AppModel(clips: clips, startExpanded: true)
    }

    // MARK: targets(of:)

    @Test func anUnselectedCardSpeaksOnlyForItself() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.extendSelection(clips[0].id))
        model.send(.extendSelection(clips[1].id))

        #expect(model.targets(of: clips[3]).map(\.id) == [clips[3].id])
    }

    @Test func aGatheredCardSpeaksForTheWholeSet() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.extendSelection(clips[0].id))
        model.send(.extendSelection(clips[2].id))

        #expect(Set(model.targets(of: clips[1]).map(\.id)) == Set(clips[0...2].map(\.id)))
    }

    @Test func withNothingGatheredEveryCardSpeaksForItself() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        #expect(model.targets(of: clips[1]).map(\.id) == [clips[1].id])
    }

    // MARK: Delete

    @Test func aPullOnAGatheredCardDeletesTheWholeSet() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.extendSelection(clips[0].id))
        model.send(.extendSelection(clips[2].id))

        #expect(model.deleteFromCard(clips[1]) == false)
        #expect(model.pendingDelete?.ids.count == 3)
        #expect(model.clips.count == 4)

        #expect(model.confirmPendingDelete() == true)
        #expect(model.clips.map(\.id) == [clips[3].id])
    }

    @Test func aPullOnAnUnselectedCardDeletesOnlyIt() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.extendSelection(clips[0].id))
        model.send(.extendSelection(clips[1].id))

        model.deleteFromCard(clips[3])
        #expect(model.clips.count == 3)
        #expect(!model.clips.contains { $0.id == clips[3].id })
    }

    @Test func deletingTheSetLeavesNothingGathered() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)
        model.deleteSelected()
        model.confirmPendingDelete()

        #expect(model.clips.isEmpty)
        #expect(!model.hasSelection)
    }

    @Test func deletingNothingIsANoOp() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.delete([])
        #expect(model.clips.count == 3)
    }

    // MARK: Favorite

    @Test func aMixedSetStarsRatherThanToggling() {
        let clips = [clip(0, favorite: true), clip(1), clip(2, favorite: true)]
        let model = model(clips)
        model.send(.selectAll)

        model.favoriteFromCard(clips[1])
        #expect(model.clips.allSatisfy { $0.isFavorite })
    }

    @Test func aFullyStarredSetUnstars() {
        let clips = (0..<3).map { clip($0, favorite: true) }
        let model = model(clips)
        model.send(.selectAll)

        model.favoriteFromCard(clips[0])
        #expect(model.clips.allSatisfy { !$0.isFavorite })
    }

    @Test func favoritingLeavesUnselectedCardsAlone() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.send(.extendSelection(clips[0].id))

        model.favoriteFromCard(clips[0])
        #expect(model.clips.first { $0.id == clips[0].id }?.isFavorite == true)
        #expect(model.clips.first { $0.id == clips[2].id }?.isFavorite == false)
    }

    @Test func favoritingAnEmptyBatchIsANoOp() {
        let clips = (0..<2).map { clip($0) }
        let model = model(clips)
        model.toggleFavorite([])
        #expect(model.clips.allSatisfy { !$0.isFavorite })
    }

    // MARK: The pointer path

    @Test func deleteFromPointerUsesTheHoveredCard() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.send(.hover(clips[1].id))

        model.deleteFromPointer()
        #expect(!model.clips.contains { $0.id == clips[1].id })
        #expect(model.clips.count == 2)
    }

    @Test func deleteFromPointerPrefersTheGatheredSet() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.extendSelection(clips[0].id))
        model.send(.extendSelection(clips[1].id))
        model.send(.hover(clips[3].id))

        model.deleteFromPointer()
        #expect(model.pendingDeleteCount == 2)
        model.confirmPendingDelete()
        #expect(Set(model.clips.map(\.id)) == Set([clips[2].id, clips[3].id]))
    }

    @Test func deleteFromPointerWithNoPointerAndNoSetDoesNothing() {
        let clips = (0..<2).map { clip($0) }
        let model = model(clips)
        model.send(.hover(nil))
        model.deleteFromPointer()
        #expect(model.clips.count == 2)
    }

    // MARK: Filters

    @Test func selectAllUnderAFilterDeletesOnlyWhatWasVisible() {
        // A link, not a favorite: a star locks the card against every delete path, so it cannot
        // show the batch reaching what the filter showed.
        var linked = clip(0)
        linked = Clip(
            id: linked.id,
            kind: .link,
            createdAt: linked.createdAt,
            isFavorite: false,
            sourceBundleID: linked.sourceBundleID,
            text: "https://example.com"
        )
        let clips = [linked, clip(1), clip(2)]
        let model = model(clips)
        model.send(.select(.links))
        model.send(.selectAll)

        #expect(model.state.selection.count == 1)
        model.deleteSelected()
        #expect(model.clips.count == 2)
        #expect(!model.clips.contains { $0.id == linked.id })
    }

    // MARK: The shelf itself

    @Test func theShelfIsNewestFirst() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        #expect(model.visibleClips.map(\.id) == clips.map(\.id))
    }

    @Test func aFreshModelHasItsShelfAlready() {
        let clips = (0..<3).map { clip($0) }
        #expect(AppModel(clips: clips).visibleClips.count == 3)
        #expect(AppModel(clips: clips, initialFilter: .favorites).visibleClips.isEmpty)
    }

    @Test func changingTheFilterRebuildsTheShelf() {
        let clips = [clip(0, favorite: true), clip(1), clip(2)]
        let model = model(clips)
        #expect(model.visibleClips.count == 3)

        model.send(.select(.favorites))
        #expect(model.visibleClips.map(\.id) == [clips[0].id])

        model.send(.select(.recent))
        #expect(model.visibleClips.count == 3)
    }

    @Test func typingInTheSearchFieldRebuildsTheShelf() {
        var needle = clip(0)
        needle.text = "findable"
        let model = AppModel(clips: [needle, clip(1), clip(2)])
        model.send(.hotkey)

        model.send(.beginSearch("findable"))
        #expect(model.visibleClips.map(\.id) == [needle.id])

        model.send(.endSearch)
        #expect(model.visibleClips.count == 3)
    }

    @Test func deletingRemovesTheCardFromTheShelf() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.delete(clips[1].id)
        #expect(model.visibleClips.map(\.id) == [clips[0].id, clips[2].id])
    }

    @Test func favoritingUnderTheFavoritesFilterMovesTheCardOnAndOff() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.send(.select(.favorites))
        #expect(model.visibleClips.isEmpty)

        model.toggleFavorite(clips[1].id)
        #expect(model.visibleClips.map(\.id) == [clips[1].id])

        model.toggleFavorite(clips[1].id)
        #expect(model.visibleClips.isEmpty)
    }

    @Test func reStampingAClipReordersTheShelf() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        #expect(model.visibleClips.first?.id == clips[0].id)

        model.copyFromCard(clips[2])
        #expect(model.visibleClips.first?.id == clips[2].id)
    }
}
