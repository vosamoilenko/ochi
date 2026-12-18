import AppKit
import Foundation
import Testing

@testable import Ochi

@Suite struct SelectionTests {
    private let a = UUID()
    private let b = UUID()
    private let c = UUID()
    private let d = UUID()
    private var visible: [UUID] { [a, b, c, d] }

    private func hovering(_ id: UUID) -> PanelState {
        var state = reduce(PanelState(), .pointerEnteredNotch, visible: visible)
        state = reduce(state, .hover(id), visible: visible)
        return state
    }

    // MARK: The anchor

    @Test func theAnchorFollowsThePointerWhileNothingIsGathered() {
        #expect(hovering(a).selectionAnchor == a)
        #expect(reduce(hovering(a), .hover(c), visible: visible).selectionAnchor == c)
    }

    @Test func theAnchorFreezesOnceSomethingIsGathered() {
        var state = hovering(a)
        state = reduce(state, .extendSelection(b), visible: visible)
        state = reduce(state, .hover(d), visible: visible)
        #expect(state.selectionAnchor == a)
    }

    @Test func leavingACardKeepsTheAnchor() {
        var state = hovering(a)
        state = reduce(state, .hover(nil), visible: visible)
        #expect(state.selectionAnchor == a)
    }

    // MARK: Shift-click

    @Test func shiftClickGathersTheRangeFromTheAnchor() {
        var state = hovering(a)
        state = reduce(state, .extendSelection(c), visible: visible)
        #expect(state.selection == [a, b, c])
    }

    @Test func theRangeWorksInEitherDirection() {
        var state = hovering(d)
        state = reduce(state, .extendSelection(b), visible: visible)
        #expect(state.selection == [b, c, d])
    }

    @Test func reExtendingReplacesTheRangeRatherThanGrowingIt() {
        var state = hovering(a)
        state = reduce(state, .extendSelection(d), visible: visible)
        #expect(state.selection == [a, b, c, d])
        state = reduce(state, .extendSelection(b), visible: visible)
        #expect(state.selection == [a, b])
    }

    @Test func shiftClickWithNoAnchorGathersJustThatCard() {
        var state = reduce(PanelState(), .pointerEnteredNotch, visible: visible)
        state = reduce(state, .extendSelection(c), visible: visible)
        #expect(state.selection == [c])
        #expect(state.selectionAnchor == c)
    }

    @Test func shiftClickMovesThePointerPosition() {
        let state = reduce(hovering(a), .extendSelection(c), visible: visible)
        #expect(state.cursorClipID == c)
        #expect(state.lastInput == .pointer)
    }

    // MARK: Select all

    @Test func selectAllTakesEverythingVisible() {
        let state = reduce(hovering(a), .selectAll, visible: visible)
        #expect(state.selection == Set(visible))
        #expect(state.selectionAnchor == a)
    }

    @Test func selectAllRespectsAFilteredShelf() {
        let narrowed = [b, c]
        let state = reduce(hovering(b), .selectAll, visible: narrowed)
        #expect(state.selection == Set(narrowed))
    }

    @Test func selectAllOnAnEmptyShelfGathersNothing() {
        let state = reduce(PanelState(), .selectAll, visible: [])
        #expect(state.selection.isEmpty)
    }

    // MARK: Letting go

    @Test func clearReleasesEverythingAndFreesTheAnchor() {
        var state = reduce(hovering(a), .selectAll, visible: visible)
        state = reduce(state, .clearSelection, visible: visible)
        #expect(state.selection.isEmpty)
        #expect(state.selectionAnchor == a)
    }

    @Test func escapeReleasesTheSelectionBeforeClosingThePanel() {
        var state = reduce(PanelState(), .hotkey, visible: visible)
        state = reduce(state, .selectAll, visible: visible)

        let released = reduce(state, .escape, visible: visible)
        #expect(released.selection.isEmpty)
        #expect(released.isExpanded)

        let closed = reduce(released, .escape, visible: visible)
        #expect(!closed.isExpanded)
    }

    @Test func escapeStillBacksOutOfSearchBeforeThePanel() {
        var state = reduce(PanelState(), .hotkey, visible: visible)
        state = reduce(state, .beginSearch("q"), visible: visible)
        state = reduce(state, .selectAll, visible: visible)

        let one = reduce(state, .escape, visible: visible)
        #expect(one.selection.isEmpty)
        #expect(one.isSearching)

        let two = reduce(one, .escape, visible: visible)
        #expect(!two.isSearching)
        #expect(two.isExpanded)
    }

    @Test func aClosedPanelHasGatheredNothing() {
        var state = reduce(PanelState(), .hotkey, visible: visible)
        state = reduce(state, .selectAll, visible: visible)
        state = reduce(state, .dismiss, visible: visible)
        #expect(state.selection.isEmpty)
        #expect(state.selectionAnchor == nil)
    }

    @Test func aPinnedPanelKeepsItsSelectionWhenItLosesKey() {
        var state = reduce(PanelState(), .hotkey, visible: visible)
        state = reduce(state, .togglePin, visible: visible)
        state = reduce(state, .selectAll, visible: visible)
        state = reduce(state, .resignedKey, visible: visible)
        #expect(state.isExpanded)
        #expect(state.selection == Set(visible))
    }

    // MARK: The clamp

    @Test func theClampDropsCardsThatAreGone() {
        var state = reduce(hovering(a), .selectAll, visible: visible)
        state = clampSelection(state, visible: [a, c])
        #expect(state.selection == [a, c])
    }

    @Test func theClampReleasesAnAnchorThatIsGone() {
        var state = hovering(d)
        state = clampSelection(state, visible: [a, b])
        #expect(state.selectionAnchor == nil)
    }

    @Test func theClampLeavesALiveSelectionAlone() {
        let state = reduce(hovering(a), .extendSelection(b), visible: visible)
        #expect(clampSelection(state, visible: visible) == state)
    }

    @Test func narrowingTheShelfNarrowsTheSelection() {
        var state = reduce(hovering(a), .selectAll, visible: visible)
        state = clampSelection(state, visible: [b])
        #expect(state.selection == [b])
    }
}

@Suite struct SelectionKeyTests {
    // MARK: Keyboard panel

    @Test func commandAselectsAll() {
        let stroke = KeyStroke(keyCode: 0, characters: "a", modifiers: [.command])
        #expect(keyCommand(for: stroke, isSearching: false) == .action(.selectAll))
    }

    /// Events from an event tap carry an unnamed `0x20000000` flag that
    /// `deviceIndependentFlagsMask` keeps, so a modifier equality test must not see it.
    @Test func commandAsurvivesTheUnnamedFlagAnEventTapAdds() throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: 0x2010_0000),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "a",
                charactersIgnoringModifiers: "a",
                isARepeat: false,
                keyCode: 0
            )
        )
        let stroke = KeyStroke(event)

        #expect(stroke.modifiers == [.command])
        #expect(keyCommand(for: stroke, isSearching: false) == .action(.selectAll))
        #expect(panelClaimsFromTap(stroke, mappedTo: keyCommand(for: stroke, isSearching: false)))
    }

    @Test func commandAselectsAllWhileSearching() {
        let stroke = KeyStroke(keyCode: 0, characters: "a", modifiers: [.command])
        #expect(keyCommand(for: stroke, isSearching: true) == .action(.selectAll))
    }

    @Test func everyOtherCommandChordIsStillTheSystems() {
        for character in ["c", "v", "w", "q", "b", "s"] {
            let stroke = KeyStroke(keyCode: 0, characters: character, modifiers: [.command])
            #expect(keyCommand(for: stroke, isSearching: false) == nil)
        }
    }

    @Test func commandZisTheOtherClaimedChord() {
        let stroke = KeyStroke(keyCode: 0, characters: "z", modifiers: [.command])
        #expect(keyCommand(for: stroke, isSearching: false) == .undo)
    }

    @Test func commandAwithAnotherModifierIsNotOurs() {
        #expect(
            keyCommand(
                for: KeyStroke(keyCode: 0, characters: "a", modifiers: [.command, .shift]),
                isSearching: false
            ) == nil
        )
        #expect(
            keyCommand(
                for: KeyStroke(keyCode: 0, characters: "a", modifiers: [.command, .option]),
                isSearching: false
            ) == nil
        )
    }

    @Test func forwardDeleteAlsoDeletes() {
        let stroke = KeyStroke(keyCode: KeyCode.forwardDelete)
        #expect(keyCommand(for: stroke, isSearching: false) == .deleteSelected)
    }

    // MARK: The tap's claim

    private func claims(_ stroke: KeyStroke, isSearching: Bool = false) -> Bool {
        panelClaimsFromTap(stroke, mappedTo: keyCommand(for: stroke, isSearching: isSearching))
    }

    @Test func theOpenPanelClaimsItsOwnKeys() {
        for stroke in [
            KeyStroke(keyCode: KeyCode.down),
            KeyStroke(keyCode: KeyCode.up),
            KeyStroke(keyCode: KeyCode.left),
            KeyStroke(keyCode: KeyCode.right),
            KeyStroke(keyCode: KeyCode.returnKey),
            KeyStroke(keyCode: KeyCode.escape),
            KeyStroke(keyCode: KeyCode.delete)
        ] {
            #expect(claims(stroke))
        }
    }

    @Test func bareKeysAreClaimedWhetherOrNotTheyAreBound() {
        #expect(claims(KeyStroke(keyCode: 3, characters: "f")))
        #expect(claims(KeyStroke(keyCode: 49, characters: " ")))
        #expect(claims(KeyStroke(keyCode: 0x7A, characters: "\u{F704}")))
    }

    @Test func theTwoCommandChordsTheMapClaimsAreSwallowed() {
        #expect(claims(KeyStroke(keyCode: 0, characters: "a", modifiers: [.command])))
        #expect(claims(KeyStroke(keyCode: 6, characters: "z", modifiers: [.command])))
    }

    @Test func theSystemsChordsAreNeverSwallowed() {
        for stroke in [
            KeyStroke(keyCode: 48, characters: "\t", modifiers: [.command]),
            KeyStroke(keyCode: 12, characters: "q", modifiers: [.command]),
            KeyStroke(keyCode: 49, characters: " ", modifiers: [.command]),
            KeyStroke(keyCode: 1, characters: "s", modifiers: [.command]),
            KeyStroke(keyCode: 8, characters: "c", modifiers: [.control])
        ] {
            #expect(!claims(stroke))
        }
    }
}
