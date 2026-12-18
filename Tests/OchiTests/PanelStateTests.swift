import Foundation
import Testing

@testable import Ochi

@Suite struct PanelKeyboardTests {
    private let a = UUID()
    private let b = UUID()
    private let c = UUID()
    private var visible: [UUID] { [a, b, c] }

    private func expandedByHotkey() -> PanelState {
        reduce(PanelState(), .hotkey, visible: visible)
    }

    // MARK: Opening

    @Test func hotkeyOpenEnablesKeyboardAndSelectsFirst() {
        let state = expandedByHotkey()
        #expect(state.isExpanded)
        #expect(state.keyboardEnabled)
        #expect(state.cursorClipID == a)
        #expect(state.lastInput == .keyboard)
    }

    @Test func hoverOpenServesTheKeyboardWithoutTakingKey() {
        let state = reduce(PanelState(), .pointerEnteredNotch, visible: visible)
        #expect(state.isExpanded)
        #expect(state.keyboardEnabled)
        #expect(!state.holdsKeyWindow)
        #expect(state.cursorClipID == a)
    }

    @Test func hotkeyClosesAHoverOpenedPanel() {
        let hovered = reduce(PanelState(), .pointerEnteredNotch, visible: visible)
        let closed = reduce(hovered, .hotkey, visible: visible)
        #expect(!closed.isExpanded)
        #expect(!closed.keyboardEnabled)
    }

    @Test func hotkeyClosesAPinnedPanelThatLostKey() {
        var state = expandedByHotkey()
        state = reduce(state, .togglePin, visible: visible)
        state = reduce(state, .resignedKey, visible: visible)
        #expect(state.isExpanded && !state.holdsKeyWindow)
        let closed = reduce(state, .hotkey, visible: visible)
        #expect(!closed.isExpanded)
    }

    @Test func hotkeyClosesAKeyboardOpenedPanel() {
        let closed = reduce(expandedByHotkey(), .hotkey, visible: visible)
        #expect(!closed.isExpanded)
        #expect(!closed.keyboardEnabled)
        #expect(closed.cursorClipID == nil)
    }

    // MARK: Selection movement

    @Test func nextAndPreviousWalkTheVisibleList() {
        var state = expandedByHotkey()
        state = reduce(state, .moveSelection(.next), visible: visible)
        #expect(state.cursorClipID == b)
        state = reduce(state, .moveSelection(.next), visible: visible)
        #expect(state.cursorClipID == c)
        state = reduce(state, .moveSelection(.previous), visible: visible)
        #expect(state.cursorClipID == b)
    }

    @Test func selectionClampsAtBothEnds() {
        var state = expandedByHotkey()
        state = reduce(state, .moveSelection(.previous), visible: visible)
        #expect(state.cursorClipID == a)
        for _ in 0..<5 { state = reduce(state, .moveSelection(.next), visible: visible) }
        #expect(state.cursorClipID == c)
    }

    @Test func arrowsWalkTheShelfOnAHoverOpenedPanel() {
        let hovered = reduce(PanelState(), .pointerEnteredNotch, visible: visible)
        let moved = reduce(hovered, .moveSelection(.next), visible: visible)
        #expect(moved.cursorClipID == b)
    }

    @Test func movingSelectionOnAnEmptyShelfSelectsNothing() {
        let state = reduce(PanelState(), .hotkey, visible: [])
        #expect(state.cursorClipID == nil)
        #expect(reduce(state, .moveSelection(.next), visible: []).cursorClipID == nil)
    }

    // MARK: One caret (ADR 0002 §6)

    @Test func thePointerAndTheKeyboardMoveTheSameCaret() {
        var state = expandedByHotkey()
        state = reduce(state, .moveSelection(.next), visible: visible)
        #expect(state.cursorClipID == b)

        state = reduce(state, .hover(c), visible: visible)
        #expect(state.cursorClipID == c, "the pointer moves the one caret")
        #expect(state.lastInput == .pointer)

        state = reduce(state, .moveSelection(.previous), visible: visible)
        #expect(state.cursorClipID == b)
        #expect(state.lastInput == .keyboard)
    }

    @Test func leavingACardKeepsTheCaret() {
        var key = expandedByHotkey()
        key = reduce(key, .hover(c), visible: visible)
        key = reduce(key, .hover(nil), visible: visible)
        #expect(key.cursorClipID == c)

        var pointer = reduce(PanelState(), .pointerEnteredNotch, visible: visible)
        pointer = reduce(pointer, .hover(c), visible: visible)
        pointer = reduce(pointer, .hover(nil), visible: visible)
        #expect(pointer.cursorClipID == c)
    }

    @Test func anOpenPaneIgnoresTheHover() {
        var state = expandedByHotkey()
        state = reduce(state, .beginEditing, visible: visible)
        #expect(state.cursorClipID == a)

        #expect(reduce(state, .hover(c), visible: visible).cursorClipID == a)
        #expect(reduce(state, .hover(nil), visible: visible).cursorClipID == a)
    }

    @Test func anOpenSessionIgnoresTheHover() {
        var state = expandedByHotkey()
        state.isEditing = true

        #expect(reduce(state, .hover(c), visible: visible).cursorClipID == a)
    }

    @Test func anOpenPaneStillFollowsTheArrowKeys() {
        var state = expandedByHotkey()
        state = reduce(state, .toggleVault, visible: visible)
        state = reduce(state, .moveSelection(.next), visible: visible)
        #expect(state.cursorClipID == b)
    }

    // MARK: Search

    @Test func firstPrintableCharacterOpensSearchSeededWithIt() {
        let state = reduce(expandedByHotkey(), .beginSearch("f"), visible: visible)
        #expect(state.isSearching)
        #expect(state.searchQuery == "f")
    }

    @Test func escapeClosesSearchBeforeItClosesThePanel() {
        var state = reduce(expandedByHotkey(), .beginSearch("ab"), visible: visible)

        state = reduce(state, .escape, visible: visible)
        #expect(!state.isSearching)
        #expect(state.searchQuery.isEmpty)
        #expect(state.isExpanded, "the first Escape must not take the panel with it")

        state = reduce(state, .escape, visible: visible)
        #expect(!state.isExpanded)
    }

    @Test func searchOpensOnAHoverOpenedPanelToo() {
        let hovered = reduce(PanelState(), .pointerEnteredNotch, visible: visible)
        #expect(reduce(hovered, .beginSearch("f"), visible: visible).isSearching)
    }

    @Test func dismissClearsSearchAndSelection() {
        var state = reduce(expandedByHotkey(), .beginSearch("q"), visible: visible)
        state = reduce(state, .dismiss, visible: visible)
        #expect(!state.isSearching)
        #expect(state.searchQuery.isEmpty)
        #expect(state.cursorClipID == nil)
        #expect(!state.keyboardEnabled)
    }

    // MARK: Editing

    @Test func editingOpensTheContentPaneItself() {
        for start in [nil, PanelState.BottomPane.vault] {
            var state = expandedByHotkey()
            state.bottomPane = start

            state = reduce(state, .beginEditing, visible: visible)

            #expect(state.isEditing)
            #expect(state.bottomPane == .content)
        }
    }

    @Test func beginningEditingEndsSearch() {
        var state = reduce(expandedByHotkey(), .beginSearch("query"), visible: visible)

        state = reduce(state, .beginEditing, visible: visible)

        #expect(state.isEditing)
        #expect(!state.isSearching)
        #expect(state.searchQuery.isEmpty)
    }

    @Test func searchCannotBeginWhileEditing() {
        var state = reduce(expandedByHotkey(), .beginEditing, visible: visible)

        state = reduce(state, .beginSearch("q"), visible: visible)

        #expect(state.isEditing)
        #expect(!state.isSearching)
    }

    @Test func escapeEndsACleanEditImmediately() {
        var state = reduce(expandedByHotkey(), .beginEditing, visible: visible)

        state = reduce(state, .escape, visible: visible)

        #expect(!state.isEditing)
        #expect(state.bottomPane == nil)
    }

    @Test func explicitEditorExitsCloseTheSlab() {
        for action in [PanelAction.saveEdit, .cancelEdit] {
            var state = reduce(expandedByHotkey(), .beginEditing, visible: visible)

            state = reduce(state, action, visible: visible)

            #expect(!state.isEditing)
            #expect(state.bottomPane == nil)
        }
    }

    @Test func aDirtyEditNeedsTwoEscapes() {
        var state = reduce(expandedByHotkey(), .beginEditing, visible: visible)
        state = reduce(state, .editDirtyChanged(true), visible: visible)

        state = reduce(state, .escape, visible: visible)
        #expect(state.isEditing)
        #expect(state.isConfirmingDiscard)

        state = reduce(state, .escape, visible: visible)
        #expect(!state.isEditing)
        #expect(!state.isConfirmingDiscard)
    }

    @Test func explicitEditorExitsClearTheWholeSession() {
        for action in [PanelAction.saveEdit, .cancelEdit] {
            var state = reduce(expandedByHotkey(), .beginEditing, visible: visible)
            state = reduce(state, .editDirtyChanged(true), visible: visible)
            state = reduce(state, .escape, visible: visible)

            state = reduce(state, action, visible: visible)

            #expect(!state.isEditing)
            #expect(!state.isEditDirty)
            #expect(!state.isConfirmingDiscard)
        }
    }

    @Test func editingIsTheTopOfTheEscapeLadder() {
        var state = expandedByHotkey()
        state.bottomPane = .content
        state.selection = [a, b]
        state.isSearching = true
        state.searchQuery = "q"
        state = reduce(state, .beginEditing, visible: visible)
        // Set after `beginEditing`, which would otherwise end the search.
        state.isSearching = true
        state.searchQuery = "q"

        state = reduce(state, .escape, visible: visible)
        #expect(!state.isEditing && state.bottomPane == nil && state.selection == [a, b])
        state = reduce(state, .escape, visible: visible)
        #expect(state.selection.isEmpty && state.isSearching)
        state = reduce(state, .escape, visible: visible)
        #expect(!state.isSearching && state.isExpanded)
        state = reduce(state, .escape, visible: visible)
        #expect(!state.isExpanded)
    }

    // MARK: Losing key (ADR 0002 §3)

    @Test func losingKeyDismissesAnUnpinnedPanel() {
        let state = reduce(expandedByHotkey(), .resignedKey, visible: visible)
        #expect(!state.isExpanded)
    }

    @Test func losingKeyLeavesAPinnedPanelOpenAndPointerOnly() {
        var state = reduce(expandedByHotkey(), .togglePin, visible: visible)
        state = reduce(state, .beginSearch("x"), visible: visible)
        state = reduce(state, .resignedKey, visible: visible)

        #expect(state.isExpanded, "pin exists precisely to survive this")
        #expect(!state.holdsKeyWindow)
        #expect(!state.isSearching)
        #expect(state.lastInput == .pointer)
    }

    // MARK: Keyboard selection — ⌘ and ⇧

    @Test func commandArrowJumpsToEitherEndOfTheShelf() {
        var state = expandedByHotkey()
        state = reduce(state, .jumpSelection(.next), visible: visible)
        #expect(state.cursorClipID == c)
        state = reduce(state, .jumpSelection(.previous), visible: visible)
        #expect(state.cursorClipID == a)
    }

    @Test func shiftArrowGathersCardsAsTheCursorWalks() {
        var state = expandedByHotkey()
        state = reduce(state, .extendSelectionBy(.next), visible: visible)
        #expect(state.cursorClipID == b)
        #expect(state.selection == [a, b])

        state = reduce(state, .extendSelectionBy(.next), visible: visible)
        #expect(state.selection == [a, b, c], "the anchor stays on the card the run began at")
    }

    @Test func shiftArrowBackOverTheAnchorShrinksTheSet() {
        var state = expandedByHotkey()
        state = reduce(state, .moveSelection(.next), visible: visible)
        state = reduce(state, .extendSelectionBy(.next), visible: visible)
        #expect(state.selection == [b, c])

        state = reduce(state, .extendSelectionBy(.previous), visible: visible)
        #expect(state.selection == [b])
        #expect(state.cursorClipID == b)
    }

    @Test func shiftCommandArrowGathersEverythingToThatEnd() {
        var state = expandedByHotkey()
        state = reduce(state, .moveSelection(.next), visible: visible)
        state = reduce(state, .extendSelectionToEdge(.next), visible: visible)
        #expect(state.selection == [b, c])
        #expect(state.cursorClipID == c)
    }

    @Test func shiftArrowMeasuresFromWhereverTheCaretIs() {
        var state = expandedByHotkey()
        state = reduce(state, .hover(b), visible: visible)
        state = reduce(state, .extendSelectionBy(.next), visible: visible)
        #expect(state.selection == [b, c])
        #expect(state.cursorClipID == c)
    }

    @Test func bareArrowDropsTheGatheredSet() {
        var state = expandedByHotkey()
        state = reduce(state, .extendSelectionBy(.next), visible: visible)
        state = reduce(state, .moveSelection(.next), visible: visible)
        #expect(state.selection.isEmpty)
        #expect(state.selectionAnchor == c)
        #expect(state.cursorClipID == c)
    }

    @Test func commandClickTogglesOneCardWithoutDisturbingTheRest() {
        var state = expandedByHotkey()
        state = reduce(state, .toggleSelection(a), visible: visible)
        state = reduce(state, .toggleSelection(c), visible: visible)
        #expect(state.selection == [a, c], "discontiguous, which a Shift-range cannot express")

        state = reduce(state, .toggleSelection(a), visible: visible)
        #expect(state.selection == [c])
        #expect(state.selectionAnchor == a, "a removal still sets the anchor, as in Finder")
    }

    @Test func commandClickWorksOnAPointerOnlyPanel() {
        var state = reduce(PanelState(), .pointerEnteredNotch, visible: visible)
        state = reduce(state, .toggleSelection(b), visible: visible)
        #expect(state.selection == [b])
    }

    @Test func keyboardSelectionMovesWorkOnAHoverOpenedPanel() {
        let hovered = reduce(PanelState(), .pointerEnteredNotch, visible: visible)
        #expect(reduce(hovered, .jumpSelection(.next), visible: visible).cursorClipID == c)
        #expect(reduce(hovered, .extendSelectionBy(.next), visible: visible).selection == [a, b])
    }

    // MARK: Selection clamping

    @Test func clampingMovesSelectionOntoTheVisibleList() {
        var state = expandedByHotkey()
        state = reduce(state, .moveSelection(.next), visible: visible)
        let clamped = clampSelection(state, visible: [a, c])
        #expect(clamped.cursorClipID == a)
    }

    @Test func clampingLeavesAValidSelectionAlone() {
        var state = expandedByHotkey()
        state = reduce(state, .moveSelection(.next), visible: visible)
        #expect(clampSelection(state, visible: visible).cursorClipID == b)
    }

    @Test func clampingSelectsNothingWhenNothingIsVisible() {
        #expect(clampSelection(expandedByHotkey(), visible: []).cursorClipID == nil)
    }

    @Test func clampingReseedsTheCaretForAnyOpenPanel() {
        var hovered = reduce(PanelState(), .pointerEnteredNotch, visible: visible)
        hovered.cursorClipID = nil
        #expect(clampSelection(hovered, visible: visible).cursorClipID == a)
    }

    @Test func clampingEndsAnEditWhoseClipLeftTheShelf() {
        var state = reduce(expandedByHotkey(), .beginEditing, visible: visible)
        state = reduce(state, .editDirtyChanged(true), visible: visible)
        state = reduce(state, .escape, visible: visible)

        let clamped = clampSelection(state, visible: [b, c])

        #expect(!clamped.isEditing)
        #expect(!clamped.isConfirmingDiscard)
    }
}
