import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite("The favorite lock") struct FavoriteLockTests {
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

    // MARK: One card

    @Test func pullingAStarredCardDownDeletesNothing() {
        let clips = [clip(0), clip(1, favorite: true), clip(2)]
        let model = model(clips)

        #expect(model.deleteFromCard(clips[1]) == false)
        #expect(model.clips.count == 3)
        #expect(model.pendingDelete == nil)
    }

    @Test func unstarringUnlocksTheCard() {
        let clips = [clip(0), clip(1, favorite: true)]
        let model = model(clips)

        model.toggleFavorite(clips[1].id)
        #expect(model.deleteFromCard(clips[1]) == true)
        #expect(model.clips.count == 1)
    }

    @Test func theKeyboardDeleteLeavesAStarredCardAndItsCursorAlone() {
        let clips = [clip(0), clip(1, favorite: true), clip(2)]
        // Collapsed: `.hotkey` is a toggle and is the only input that enables the keyboard.
        let model = AppModel(clips: clips)
        model.send(.hotkey)
        model.send(.moveSelection(.next))

        #expect(model.state.cursorClipID == clips[1].id)
        model.deleteSelected()

        #expect(model.clips.count == 3)
        #expect(model.state.cursorClipID == clips[1].id)
    }

    @Test func thePointerDeleteRespectsTheLock() {
        let clips = [clip(0, favorite: true), clip(1)]
        let model = model(clips)
        model.send(.hover(clips[0].id))

        model.deleteFromPointer()
        #expect(model.clips.count == 2)
    }

    @Test func theBareDeleteCallIsAlsoLocked() {
        let clips = [clip(0, favorite: true), clip(1)]
        let model = model(clips)

        model.delete(clips.map(\.id))
        #expect(model.clips.map(\.id) == [clips[0].id])
    }

    // MARK: Batches

    @Test func aMixedBatchDeletesOnlyTheUnstarredHalf() {
        let clips = (0..<9).map { clip($0, favorite: $0 == 2 || $0 == 5) }
        let model = model(clips)
        model.send(.selectAll)

        #expect(model.deleteFromCard(clips[0]) == false)
        #expect(model.pendingDeleteCount == 7)

        #expect(model.confirmPendingDelete())
        #expect(model.clips.map(\.id) == [clips[2].id, clips[5].id])
    }

    @Test func aStarredCardIsNotMarkedPending() {
        let clips = (0..<4).map { clip($0, favorite: $0 == 1) }
        let model = model(clips)
        model.send(.selectAll)
        model.deleteFromCard(clips[0])

        #expect(model.isPendingDelete(clips[0]))
        #expect(!model.isPendingDelete(clips[1]))
    }

    @Test func anEntirelyStarredBatchArmsNoQuestion() {
        let clips = (0..<3).map { clip($0, favorite: true) }
        let model = model(clips)
        model.send(.selectAll)

        #expect(model.deleteFromCard(clips[0]) == false)
        #expect(model.pendingDelete == nil)
        #expect(model.clips.count == 3)
    }

    @Test func starringDuringTheQuestionStillSavesTheCard() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)
        model.deleteFromCard(clips[0])
        #expect(model.pendingDeleteCount == 3)

        model.toggleFavorite(clips[1].id)
        #expect(model.confirmPendingDelete())
        #expect(model.clips.map(\.id) == [clips[1].id])
    }

    // MARK: The toolbar toggle

    @Test func theStarButtonNarrowsTheShelfToFavorites() {
        let clips = (0..<4).map { clip($0, favorite: $0 == 1) }
        let model = model(clips)

        #expect(!model.isShowingFavorites)
        model.toggleFavoritesFilter()

        #expect(model.isShowingFavorites)
        #expect(model.visibleClips.map(\.id) == [clips[1].id])
    }

    @Test func theStarButtonTogglesBackToRecent() {
        let model = model((0..<4).map { clip($0, favorite: $0 == 1) })
        model.send(.select(.images))
        model.toggleFavoritesFilter()
        model.toggleFavoritesFilter()

        #expect(model.state.filter == .recent)
        #expect(model.visibleClips.count == 4)
    }
}

@MainActor
@Suite("The favorite toggle") struct FavoriteToggleTests {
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

    @Test func pressingFTwiceReturnsTheCardToUnstarred() {
        let clips = (0..<3).map { clip($0) }
        let model = AppModel(clips: clips)
        model.send(.hotkey)

        model.toggleFavoriteSelected()
        #expect(model.clips[0].isFavorite)
        model.toggleFavoriteSelected()
        #expect(!model.clips[0].isFavorite)
    }

    @Test func theGestureAlsoTogglesBothWays() {
        let clips = (0..<3).map { clip($0) }
        let model = AppModel(clips: clips, startExpanded: true)

        model.favoriteFromCard(clips[0])
        #expect(model.clips[0].isFavorite)
        // The stale value, as a tile holds it.
        model.favoriteFromCard(clips[0])
        #expect(!model.clips[0].isFavorite)
    }

    @Test func aGatheredSetClearsOnTheSecondPress() {
        let clips = (0..<3).map { clip($0) }
        let model = AppModel(clips: clips, startExpanded: true)
        model.send(.selectAll)

        model.toggleFavoriteSelected()
        #expect(model.clips.allSatisfy { $0.isFavorite })
        model.toggleFavoriteSelected()
        #expect(model.clips.allSatisfy { !$0.isFavorite })
    }

    @Test func aMixedSetStarsRatherThanFlippingEachCard() {
        let clips = (0..<3).map { clip($0, favorite: $0 == 1) }
        let model = AppModel(clips: clips, startExpanded: true)
        model.send(.selectAll)

        model.toggleFavoriteSelected()
        #expect(model.clips.allSatisfy { $0.isFavorite })
    }

    // MARK: ⌥F

    @Test func optionFIsTheFavoritesFilter() {
        let stroke = KeyStroke(keyCode: 3, characters: "f", modifiers: [.option])
        #expect(keyCommand(for: stroke, isSearching: false) == .toggleFavoritesFilter)
    }

    @Test func optionFStillReachesTheShelfWhileSearching() {
        let stroke = KeyStroke(keyCode: 3, characters: "f", modifiers: [.option])
        #expect(keyCommand(for: stroke, isSearching: true) == .toggleFavoritesFilter)
    }

    @Test func bareFStillStarsTheCard() {
        let stroke = KeyStroke(keyCode: 3, characters: "f")
        #expect(keyCommand(for: stroke, isSearching: false) == .favoriteSelected)
    }

    @Test func onlyOptionFIsClaimed() {
        #expect(
            keyCommand(
                for: KeyStroke(keyCode: 3, characters: "f", modifiers: [.option, .shift]),
                isSearching: false
            ) != .toggleFavoritesFilter
        )
        #expect(
            keyCommand(
                for: KeyStroke(keyCode: 8, characters: "c", modifiers: [.option]),
                isSearching: false
            ) != .toggleFavoritesFilter
        )
    }

    @Test func theTapDrivenPanelClaimsOptionF() {
        let stroke = KeyStroke(keyCode: 3, characters: "f", modifiers: [.option])
        #expect(
            panelClaimsFromTap(stroke, mappedTo: keyCommand(for: stroke, isSearching: false))
        )
    }
}
