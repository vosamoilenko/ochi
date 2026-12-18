import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite("Batch delete confirmation") struct DeleteConfirmTests {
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

    /// Built collapsed and toggled open: the hotkey is the only path that sets `keyboardEnabled`,
    /// and on an expanded panel it closes it.
    private func keyModel(_ clips: [Clip]) -> AppModel {
        let model = AppModel(clips: clips)
        model.send(.hotkey)
        return model
    }

    // MARK: The rule

    @Test func theTwoHelpersAreTheTwoPanels() {
        #expect(!model([clip(0)]).undoIsReachable)
        #expect(keyModel([clip(0)]).undoIsReachable)
    }

    @Test func oneCardNeedsNoConfirmation() {
        #expect(!DeleteConfirm.required(forTargetCount: 1, undoAvailable: false))
        #expect(!DeleteConfirm.required(forTargetCount: 1, undoAvailable: true))
    }

    @Test func twoCardsIsABatchOnlyWhereUndoCannotReach() {
        #expect(DeleteConfirm.required(forTargetCount: 2, undoAvailable: false))
        #expect(!DeleteConfirm.required(forTargetCount: 2, undoAvailable: true))
    }

    @Test func aLargeSetFollowsTheSameRule() {
        #expect(DeleteConfirm.required(forTargetCount: 159, undoAvailable: false))
        #expect(!DeleteConfirm.required(forTargetCount: 159, undoAvailable: true))
    }

    @Test func nothingIsNotABatch() {
        #expect(!DeleteConfirm.required(forTargetCount: 0, undoAvailable: false))
        #expect(!DeleteConfirm.required(forTargetCount: 0, undoAvailable: true))
    }

    @Test func theUnstatedAnswerIsTheCautiousOne() {
        let clips = (0..<3).map { clip($0) }
        let model = keyModel(clips)
        model.send(.selectAll)

        #expect(model.requestDelete(model.selectedClips) == false)
        #expect(model.isConfirmingDelete)
        #expect(model.clips.count == 3)
    }

    // MARK: Single cards are untouched

    @Test func aSingleCardStillGoesImmediately() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)

        #expect(model.deleteFromCard(clips[1]) == true)
        #expect(model.pendingDelete == nil)
        #expect(model.clips.count == 2)
    }

    @Test func theKeyboardSingleDeleteIsAlsoInstant() {
        let clips = (0..<3).map { clip($0) }
        let model = keyModel(clips)
        model.send(.moveSelection(.next))

        model.deleteSelected()
        #expect(model.pendingDelete == nil)
        #expect(model.clips.count == 2)
    }

    // MARK: The question — pointer-only panel

    @Test func aPullArmsTheQuestionRatherThanDeleting() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)

        #expect(model.deleteFromCard(clips[0]) == false)
        #expect(model.isConfirmingDelete)
        #expect(model.pendingDeleteCount == 4)
        #expect(model.clips.count == 4)
    }

    @Test func everyCardInTheSetIsMarked() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.extendSelection(clips[0].id))
        model.send(.extendSelection(clips[1].id))
        model.deleteFromCard(clips[0])

        #expect(model.isPendingDelete(clips[0]))
        #expect(model.isPendingDelete(clips[1]))
        #expect(!model.isPendingDelete(clips[2]))
    }

    @Test func nothingIsMarkedAtRest() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        #expect(!model.isConfirmingDelete)
        #expect(model.pendingDeleteCount == nil)
        #expect(!model.isPendingDelete(clips[0]))
    }

    @Test func theHoverTapStillArmsTheQuestion() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)

        model.deleteFromPointer()
        #expect(model.isConfirmingDelete)
        #expect(model.pendingDeleteCount == 4)
        #expect(model.clips.count == 4)
    }

    // MARK: The question is not asked where ⌘Z can answer it

    @Test func aPullOnAKeyPanelDeletesOnTheSpot() {
        let clips = (0..<4).map { clip($0) }
        let model = keyModel(clips)
        model.send(.selectAll)

        #expect(model.deleteFromCard(clips[0]) == true)
        #expect(!model.isConfirmingDelete)
        #expect(model.pendingDelete == nil)
        #expect(model.clips.isEmpty)
    }

    @Test func theKeyboardBatchDeleteIsInstant() {
        let clips = (0..<4).map { clip($0) }
        let model = keyModel(clips)
        model.send(.selectAll)

        model.deleteSelected()
        #expect(model.pendingDelete == nil)
        #expect(model.clips.isEmpty)
    }

    @Test func favoritesStillSurviveOnTheKeyPanel() {
        let clips = [clip(0), clip(1, favorite: true), clip(2)]
        let model = keyModel(clips)
        model.send(.selectAll)

        model.deleteSelected()
        #expect(model.pendingDelete == nil)
        #expect(model.clips.map(\.id) == [clips[1].id])
    }

    @Test func anAllFavoriteSetDoesNothingOnTheKeyPanel() {
        let clips = [clip(0, favorite: true), clip(1, favorite: true)]
        let model = keyModel(clips)
        model.send(.selectAll)

        #expect(model.requestDelete(model.selectedClips, undoAvailable: true) == false)
        #expect(model.pendingDelete == nil)
        #expect(model.clips.count == 2)
    }

    @Test func aKeyPanelBatchLeavesReturnUnclaimed() {
        let clips = (0..<4).map { clip($0) }
        let model = keyModel(clips)
        model.send(.selectAll)
        model.deleteSelected()

        #expect(model.confirmPendingDelete() == false)
    }

    // MARK: Answering it

    @Test func confirmingDeletesTheSet() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)

        model.deleteFromCard(clips[0])
        #expect(model.confirmPendingDelete() == true)
        #expect(model.clips.isEmpty)
        #expect(!model.isConfirmingDelete)
    }

    @Test func cancellingKeepsEverything() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)
        model.deleteFromCard(clips[0])

        model.cancelPendingDelete()
        #expect(model.pendingDelete == nil)
        #expect(model.clips.count == 4)
    }

    @Test func confirmingWhenNothingIsPendingIsANoOp() {
        let clips = (0..<2).map { clip($0) }
        let model = model(clips)
        #expect(model.confirmPendingDelete() == false)
        #expect(model.clips.count == 2)
    }

    @Test func cancellingWhenNothingIsPendingIsANoOp() {
        let clips = (0..<2).map { clip($0) }
        let model = model(clips)
        model.cancelPendingDelete()
        #expect(model.pendingDelete == nil)
        #expect(model.clips.count == 2)
    }

    @Test func favoritesSurviveTheBatchTheyWereGatheredInto() {
        let clips = [clip(0), clip(1, favorite: true), clip(2)]
        let model = model(clips)
        model.send(.selectAll)

        model.deleteFromCard(clips[0])
        #expect(model.pendingDeleteCount == 2)

        model.confirmPendingDelete()
        #expect(model.clips.map(\.id) == [clips[1].id])
    }

    // MARK: The expiry

    @Test func theExpiryCancelsRatherThanDeletes() async {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.pendingDeleteExpiry = .zero
        model.send(.selectAll)
        model.deleteSelected()

        await model.settlePendingDeleteExpiry()
        #expect(model.pendingDelete == nil)
        #expect(model.clips.count == 3)
    }

    // MARK: Re-arming

    @Test func repeatingTheSameRequestDoesNotRestartTheClock() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)

        model.deleteSelected()
        let first = model.pendingDelete
        model.deleteSelected()
        model.deleteSelected()
        #expect(model.pendingDelete == first)
        #expect(model.clips.count == 3)
    }

    @Test func aimingAtADifferentSetRearms() {
        let clips = (0..<4).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)
        model.deleteSelected()
        #expect(model.pendingDeleteCount == 4)

        model.send(.clearSelection)
        model.send(.extendSelection(clips[0].id))
        model.send(.extendSelection(clips[1].id))
        model.deleteSelected()

        #expect(model.pendingDeleteCount == 2)
        #expect(model.clips.count == 4)
    }

    // MARK: Taking the brake off

    @Test func collapsingThePanelAbandonsTheQuestion() async {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)
        model.deleteSelected()

        model.send(.dismiss)
        #expect(model.pendingDelete == nil)
        await model.settlePendingDeleteExpiry()
        #expect(model.clips.count == 3)
    }

    @Test func clearingTheSelectionAbandonsTheQuestion() async {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)
        model.deleteSelected()

        model.send(.clearSelection)
        #expect(model.pendingDelete == nil)
        await model.settlePendingDeleteExpiry()
        #expect(model.clips.count == 3)
    }

    @Test func copyingFromACardAbandonsTheQuestion() {
        let clips = (0..<3).map { clip($0) }
        let model = model(clips)
        model.send(.selectAll)
        model.deleteSelected()

        model.copyFromCard(clips[2])
        #expect(model.pendingDelete == nil)
        #expect(model.clips.count == 3)
    }
}
