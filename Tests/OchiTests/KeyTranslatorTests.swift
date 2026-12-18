import AppKit
import CaptureCore
import Testing

import AnnotationTools
@testable import Ochi

@Suite struct KeyTranslatorTests {
    private func closed(_ stroke: KeyStroke) -> KeyCommand? {
        keyCommand(for: stroke, isSearching: false)
    }

    private func searching(_ stroke: KeyStroke) -> KeyCommand? {
        keyCommand(for: stroke, isSearching: true)
    }

    private func editing(_ stroke: KeyStroke, isConfirmingDelete: Bool = false) -> KeyCommand? {
        keyCommand(
            for: stroke,
            isSearching: false,
            isConfirmingDelete: isConfirmingDelete,
            isEditing: true
        )
    }

    private func annotating(_ stroke: KeyStroke) -> KeyCommand? {
        keyCommand(for: stroke, isSearching: false, isEditing: true, isAnnotating: true)
    }

    // MARK: Editor open

    @Test func editorReceivesNavigationReturnAndSelectAll() {
        #expect(editing(KeyStroke(keyCode: KeyCode.left)) == .forwardToEditor)
        #expect(editing(KeyStroke(keyCode: KeyCode.returnKey)) == .forwardToEditor)
        #expect(
            editing(KeyStroke(keyCode: 0, characters: "a", modifiers: [.command]))
                == .forwardToEditor
        )
    }

    @Test func commandSSavesAndEscapeUsesTheReducer() {
        #expect(
            editing(KeyStroke(keyCode: 1, characters: "s", modifiers: [.command]))
                == .saveAndExitEditing
        )
        #expect(editing(KeyStroke(keyCode: KeyCode.escape)) == .action(.escape))
    }

    @Test func editingOutranksDeleteConfirmation() {
        #expect(
            editing(KeyStroke(keyCode: KeyCode.returnKey), isConfirmingDelete: true)
                == .forwardToEditor
        )
        #expect(
            editing(KeyStroke(keyCode: KeyCode.escape), isConfirmingDelete: true)
                == .action(.escape)
        )
    }

    @Test func tabStepsIntoTheReadingAndThenBelongsToTheEditor() {
        #expect(closed(KeyStroke(keyCode: KeyCode.tab)) == .action(.beginEditing))
        #expect(editing(KeyStroke(keyCode: KeyCode.tab)) == .forwardToEditor)
    }

    @Test func tabWithTheFieldOpenStillTypes() {
        #expect(searching(KeyStroke(keyCode: KeyCode.tab)) == .forwardToSearchField)
    }

    // MARK: Search closed

    @Test func arrowsMoveSelectionHorizontally() {
        #expect(closed(KeyStroke(keyCode: KeyCode.right)) == .action(.moveSelection(.next)))
        #expect(closed(KeyStroke(keyCode: KeyCode.left)) == .action(.moveSelection(.previous)))
    }

    @Test func modifiedArrowsJumpAndExtend() {
        func right(_ modifiers: NSEvent.ModifierFlags) -> KeyCommand? {
            closed(KeyStroke(keyCode: KeyCode.right, modifiers: modifiers))
        }
        #expect(right([.command]) == .action(.jumpSelection(.next)))
        #expect(right([.shift]) == .action(.extendSelectionBy(.next)))
        #expect(right([.shift, .command]) == .action(.extendSelectionToEdge(.next)))
        #expect(
            closed(KeyStroke(keyCode: KeyCode.left, modifiers: [.shift]))
                == .action(.extendSelectionBy(.previous))
        )
    }

    @Test func modifiedArrowsMeanTheSameThingWhileSearching() {
        #expect(
            searching(KeyStroke(keyCode: KeyCode.right, modifiers: [.shift]))
                == .action(.extendSelectionBy(.next))
        )
    }

    @Test func controlAndOptionArrowsAreNotOurs() {
        #expect(closed(KeyStroke(keyCode: KeyCode.right, modifiers: [.option])) == nil)
        #expect(closed(KeyStroke(keyCode: KeyCode.right, modifiers: [.control])) == nil)
    }

    @Test func returnCopies() {
        #expect(closed(KeyStroke(keyCode: KeyCode.returnKey)) == .copySelected)
    }

    @Test func digitsJumpFilters() {
        #expect(closed(KeyStroke(keyCode: 18, characters: "1")) == .action(.select(.recent)))
        let last = ClipFilter.allCases.count
        #expect(closed(KeyStroke(keyCode: 26, characters: "\(last)")) == .action(.select(.favorites)))
    }

    @Test func aDigitPastTheLastFilterIsSearchInput() {
        let past = ClipFilter.allCases.count + 1
        #expect(closed(KeyStroke(keyCode: 28, characters: "\(past)")) == .action(.beginSearch("\(past)")))
    }

    @Test func fFavorites() {
        #expect(closed(KeyStroke(keyCode: 3, characters: "f")) == .favoriteSelected)
        #expect(closed(KeyStroke(keyCode: 3, characters: "F")) == .favoriteSelected)
    }

    @Test func backspaceDeletesTheSelectedClip() {
        #expect(closed(KeyStroke(keyCode: KeyCode.delete)) == .deleteSelected)
    }

    @Test func upStepsTheCardsLens() {
        #expect(closed(KeyStroke(keyCode: KeyCode.up)) == .cycleVariant(.next))
    }

    @Test func shiftUpStepsItBackwards() {
        #expect(
            closed(KeyStroke(keyCode: KeyCode.up, modifiers: [.shift]))
                == .cycleVariant(.previous)
        )
    }

    @Test func downOpensTheEditor() {
        #expect(closed(KeyStroke(keyCode: KeyCode.down)) == .action(.beginEditing))
    }

    @Test func anyOtherPrintableCharacterOpensSearchSeededWithIt() {
        #expect(closed(KeyStroke(keyCode: 1, characters: "s")) == .action(.beginSearch("s")))
        #expect(closed(KeyStroke(keyCode: 41, characters: ":")) == .action(.beginSearch(":")))
    }

    @Test func functionKeysAreNotSearchInput() {
        // AppKit reports F1 as a private-use scalar, which `Character` treats as printable.
        #expect(closed(KeyStroke(keyCode: 122, characters: "\u{F704}")) == nil)
    }

    @Test func commandChordsAreLeftAlone() {
        #expect(closed(KeyStroke(keyCode: 9, characters: "v", modifiers: [.command])) == nil)
        #expect(closed(KeyStroke(keyCode: 3, characters: "f", modifiers: [.command])) == nil)
    }

    // MARK: Search open — the same keys, different meanings

    @Test func backspaceEditsTheQueryInsteadOfDeleting() {
        #expect(searching(KeyStroke(keyCode: KeyCode.delete)) == .forwardToSearchField)
    }

    @Test func fIsJustALetterWhileSearching() {
        #expect(searching(KeyStroke(keyCode: 3, characters: "f")) == .forwardToSearchField)
    }

    @Test func digitsAreJustDigitsWhileSearching() {
        #expect(searching(KeyStroke(keyCode: 18, characters: "1")) == .forwardToSearchField)
    }

    @Test func bothAxesKeepTheirMeaningWhileSearching() {
        #expect(searching(KeyStroke(keyCode: KeyCode.left)) == .action(.moveSelection(.previous)))
        #expect(searching(KeyStroke(keyCode: KeyCode.right)) == .action(.moveSelection(.next)))
        #expect(searching(KeyStroke(keyCode: KeyCode.up)) == .cycleVariant(.next))
        #expect(searching(KeyStroke(keyCode: KeyCode.down)) == .action(.beginEditing))

        for key in [KeyCode.left, KeyCode.right, KeyCode.up, KeyCode.down] {
            #expect(searching(KeyStroke(keyCode: key)) == closed(KeyStroke(keyCode: key)))
        }
    }

    @Test func escapeAndReturnStayGlobal() {
        #expect(searching(KeyStroke(keyCode: KeyCode.escape)) == .action(.escape))
        #expect(searching(KeyStroke(keyCode: KeyCode.returnKey)) == .copySelected)
    }

    // MARK: A batch delete waiting on an answer

    private func confirming(_ stroke: KeyStroke, isSearching: Bool = false) -> KeyCommand? {
        keyCommand(for: stroke, isSearching: isSearching, isConfirmingDelete: true)
    }

    @Test func returnConfirmsRatherThanPastingWhileTheQuestionStands() {
        #expect(confirming(KeyStroke(keyCode: KeyCode.returnKey)) == .confirmDelete)
        #expect(closed(KeyStroke(keyCode: KeyCode.returnKey)) == .copySelected)
    }

    @Test func escapeCancelsRatherThanClearingTheSelection() {
        #expect(confirming(KeyStroke(keyCode: KeyCode.escape)) == .cancelDelete)
        #expect(closed(KeyStroke(keyCode: KeyCode.escape)) == .action(.escape))
    }

    @Test func theQuestionOutranksTheSearchField() {
        #expect(
            confirming(KeyStroke(keyCode: KeyCode.returnKey), isSearching: true) == .confirmDelete
        )
        #expect(
            confirming(KeyStroke(keyCode: KeyCode.escape), isSearching: true) == .cancelDelete
        )
    }

    @Test func nothingElseChangesMeaningWhileConfirming() {
        for key in [KeyCode.left, KeyCode.right, KeyCode.up, KeyCode.down, KeyCode.delete] {
            #expect(confirming(KeyStroke(keyCode: key)) == closed(KeyStroke(keyCode: key)))
        }
        #expect(confirming(KeyStroke(keyCode: 3, characters: "f")) == .favoriteSelected)
    }

    @Test func onlyTheBareKeysAnswerTheQuestion() {
        #expect(
            confirming(KeyStroke(keyCode: KeyCode.returnKey, modifiers: [.command]))
                != .confirmDelete
        )
        #expect(
            confirming(KeyStroke(keyCode: KeyCode.escape, modifiers: [.option]))
                != .cancelDelete
        )
    }

    // MARK: ⌥M

    @Test func optionMMergesInBothModes() {
        let stroke = KeyStroke(keyCode: 46, characters: "m", modifiers: [.option])
        #expect(closed(stroke) == .mergeSelected(keepingSources: false))
        #expect(searching(stroke) == .mergeSelected(keepingSources: false))
    }

    @Test func shiftOptionMMergesAndKeepsTheSources() {
        let stroke = KeyStroke(keyCode: 46, characters: "M", modifiers: [.option, .shift])
        #expect(closed(stroke) == .mergeSelected(keepingSources: true))
        #expect(searching(stroke) == .mergeSelected(keepingSources: true))
    }

    @Test func onlyOptionMMerges() {
        #expect(closed(KeyStroke(keyCode: 46, characters: "m", modifiers: [.command])) == nil)
        #expect(closed(KeyStroke(keyCode: 46, characters: "m")) == .action(.beginSearch("m")))
    }

    @Test func optionMIsClaimedOnTheTapPathAsWell() {
        let stroke = KeyStroke(keyCode: 46, characters: "m", modifiers: [.option])
        #expect(panelClaimsFromTap(stroke, mappedTo: closed(stroke)))
    }

    // MARK: ⌘Z — the third exception to the bare-⌘ rejection

    private func commandZ(_ modifiers: NSEvent.ModifierFlags = [.command]) -> KeyStroke {
        KeyStroke(keyCode: 6, characters: "z", modifiers: modifiers)
    }

    @Test func commandZUndoesWithSearchClosed() {
        #expect(closed(commandZ()) == .undo)
    }

    @Test func commandZUndoesWithSearchOpen() {
        #expect(searching(commandZ()) == .undo)
    }

    @Test func commandZWhileEditingStillGoesToTheEditor() {
        #expect(editing(commandZ()) == .forwardToEditor)
    }

    @Test func shiftCommandZIsNotUndo() {
        #expect(closed(commandZ([.command, .shift])) == nil)
    }

    @Test func optionOrControlCommandZIsNotUndo() {
        #expect(closed(commandZ([.command, .option])) == nil)
        #expect(closed(commandZ([.command, .control])) == nil)
    }

    @Test func commandAStillSelectsAll() {
        #expect(closed(KeyStroke(keyCode: 0, characters: "a", modifiers: [.command])) == .action(.selectAll))
    }

    @Test func otherBareCommandChordsStayUnclaimed() {
        #expect(closed(KeyStroke(keyCode: 11, characters: "b", modifiers: [.command])) == nil)
        #expect(closed(KeyStroke(keyCode: 1, characters: "s", modifiers: [.command])) == nil)
    }

    @Test func commandZIsClaimedWhileThePanelIsOpen() {
        #expect(panelClaimsFromTap(commandZ(), mappedTo: closed(commandZ())))
        let redo = commandZ([.command, .shift])
        #expect(!panelClaimsFromTap(redo, mappedTo: closed(redo)))
    }

    // MARK: Canvas open

    @Test func everyKeyOnTheCanvasIsOfferedToIt() {
        for stroke in [
            KeyStroke(keyCode: KeyCode.escape),
            KeyStroke(keyCode: KeyCode.delete),
            KeyStroke(keyCode: KeyCode.returnKey),
            KeyStroke(keyCode: 9, characters: "v"),
            KeyStroke(keyCode: 37, characters: "l", modifiers: [.shift]),
            KeyStroke(keyCode: 6, characters: "z", modifiers: [.command]),
            KeyStroke(keyCode: 42, characters: "\\", modifiers: [.command]),
            KeyStroke(keyCode: 9, characters: "v", modifiers: [.command]),
            KeyStroke(keyCode: 8, characters: "c", modifiers: [.command]),
            KeyStroke(keyCode: 2, characters: "d", modifiers: [.command]),
            KeyStroke(keyCode: 0, characters: "a", modifiers: [.command]),
            KeyStroke(keyCode: KeyCode.left),
            KeyStroke(keyCode: KeyCode.right),
            KeyStroke(keyCode: KeyCode.up),
            KeyStroke(keyCode: KeyCode.down, modifiers: [.shift]),
            KeyStroke(keyCode: 5, characters: "g"),
            KeyStroke(keyCode: 1, characters: "s"),
            KeyStroke(keyCode: 15, characters: "r"),
            KeyStroke(keyCode: 11, characters: "b"),
            KeyStroke(keyCode: 7, characters: "x"),
            KeyStroke(keyCode: 16, characters: "y")
        ] {
            #expect(annotating(stroke) == .annotationKey(stroke))
        }
    }

    @Test func typingOnTheCanvasSendsTheEditingChordsToTheText() {
        let expected: [(String, Selector)] = [
            ("c", #selector(NSText.copy(_:))),
            ("v", #selector(NSText.paste(_:))),
            ("a", #selector(NSText.selectAll(_:)))
        ]
        for (character, selector) in expected {
            let stroke = KeyStroke(keyCode: 0, characters: character, modifiers: [.command])
            #expect(editing(stroke) == .forwardToEditor)
            #expect(EditingChord.selector(for: character, flags: .command) == selector)
        }
    }

    @Test func commandSSavesAndClosesRatherThanReachingTheCanvas() {
        let chord = KeyStroke(keyCode: 1, characters: "s", modifiers: [.command])
        #expect(annotating(chord) == .saveAndExitEditing)
        #expect(editing(chord) == .saveAndExitEditing)
        let modified = KeyStroke(keyCode: 1, characters: "s", modifiers: [.command, .control])
        #expect(annotating(modified) == .annotationKey(modified))
    }

    @Test func aPlainEditorIsUnaffectedByTheCanvasBranch() {
        #expect(editing(KeyStroke(keyCode: KeyCode.escape)) == .action(.escape))
        #expect(editing(KeyStroke(keyCode: KeyCode.delete)) == .forwardToEditor)
        #expect(editing(KeyStroke(keyCode: 42, characters: "\\", modifiers: [.command])) == .forwardToEditor)
    }

    @Test func bareLettersStillReachAPlainEditor() {
        for character in ["v", "p", "e", "l", "c", "b", "g", "s", "r", "x", "y"] {
            #expect(
                editing(KeyStroke(keyCode: 0, characters: character)) == .forwardToEditor
            )
        }
    }

}

@Suite struct RecordingKeyTests {
    private func recording(
        _ stroke: KeyStroke, isAskingCancel: Bool = false
    ) -> RecordingKeyCommand? {
        recordingKeyCommand(
            for: stroke,
            isRecording: true,
            isAskingCancel: isAskingCancel
        )
    }

    @Test func escapeAsksBeforeItDiscards() {
        #expect(recording(KeyStroke(keyCode: KeyCode.escape)) == .askCancel)
    }

    @Test func theQuestionTakesReturnAndEscape() {
        #expect(
            recording(KeyStroke(keyCode: KeyCode.returnKey), isAskingCancel: true)
                == .cancelRecording
        )
        #expect(
            recording(KeyStroke(keyCode: KeyCode.escape), isAskingCancel: true)
                == .keepRecording
        )
    }

    @Test func returnIsOnlyClaimedWhileAsking() {
        #expect(recording(KeyStroke(keyCode: KeyCode.returnKey)) == nil)
    }

    @Test func everythingElsePassesThrough() {
        #expect(recording(KeyStroke(keyCode: 0, characters: "a")) == nil)
        #expect(recording(KeyStroke(keyCode: KeyCode.delete)) == nil)
        #expect(recording(KeyStroke(keyCode: KeyCode.left), isAskingCancel: true) == nil)
        #expect(
            recording(KeyStroke(keyCode: KeyCode.escape, modifiers: [.command])) == nil
        )
    }

    @Test func nothingIsClaimedWithNoMicrophoneOpen() {
        #expect(
            recordingKeyCommand(
                for: KeyStroke(keyCode: KeyCode.escape),
                isRecording: false,
                isAskingCancel: false
            ) == nil
        )
    }
}
