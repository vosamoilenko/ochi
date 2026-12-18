import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite("The bottom pane") struct BottomPaneTests {
    private let before = UUID()
    private let after = UUID()

    private func expanded() -> PanelState { PanelState(presentation: .expanded) }

    // MARK: One at a time

    @Test func editingOpensTheContentPaneAndLeavingItCloses() {
        var state = expanded()

        state = reduce(state, .beginEditing)
        #expect(state.bottomPane == .content)

        state = reduce(state, .cancelEdit)
        #expect(state.bottomPane == nil)
    }

    @Test func openingOneModeDisplacesTheOther() {
        var state = expanded()
        state = reduce(state, .beginEditing)

        state = reduce(state, .toggleVault)
        #expect(state.bottomPane == .vault)

        state = reduce(state, .beginEditing)
        #expect(state.bottomPane == .content)
    }

    @Test func leavingContentEndsEditingAndDiscardConfirmation() {
        var state = expanded()
        state = reduce(state, .beginEditing)
        state = reduce(state, .beginEditing)
        state = reduce(state, .editDirtyChanged(true))
        state = reduce(state, .escape)

        state = reduce(state, .toggleVault)

        #expect(!state.isEditing)
        #expect(!state.isConfirmingDiscard)
    }

    // MARK: Backing out

    @Test func escapeClosesTheSlabFirst() {
        var state = expanded()
        state.selection = [before, after]
        state = reduce(state, .toggleVault)

        state = reduce(state, .escape, visible: [before, after])

        #expect(state.bottomPane == nil)
        #expect(state.selection == [before, after])
    }

    @Test func aCollapsingPanelTakesTheSlabWithIt() {
        var state = expanded()
        state = reduce(state, .beginEditing)

        state = reduce(state, .dismiss)

        #expect(state.bottomPane == nil)
    }

    @Test func aCollapsingPanelEndsEditingAndDiscardConfirmation() {
        var state = expanded()
        state = reduce(state, .beginEditing)
        state = reduce(state, .editDirtyChanged(true))
        state = reduce(state, .escape)

        state = reduce(state, .dismiss)

        #expect(!state.isEditing)
        #expect(!state.isConfirmingDiscard)
    }

    @Test func clearingTheSelectionLeavesTheContentPaneOpen() {
        var state = expanded()
        state = reduce(state, .beginEditing)

        state = reduce(state, .clearSelection)

        #expect(state.bottomPane == .content)
    }
}
