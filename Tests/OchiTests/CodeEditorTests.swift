import AppKit
import Testing

@testable import Ochi

@MainActor
@Suite("Code editor")
struct CodeEditorTests {
    // MARK: The engine owns the structural keys

    @Test func tabIndentsThroughTheEngine() {
        let view = editor("let x = 1")
        view.setSelectedRange(NSRange(location: 0, length: 0))

        view.doCommand(by: #selector(NSResponder.insertTab(_:)))

        #expect(view.string == "    let x = 1")
        #expect(view.selectedRange().location == 4)
    }

    @Test func returnCarriesTheIndentOfTheLineItLeft() {
        let view = editor("    call()")
        view.setSelectedRange(NSRange(location: 10, length: 0))

        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))

        #expect(view.string == "    call()\n    ")
    }

    @Test func anOpenerBringsItsPartnerAndLeavesTheCaretBetween() {
        let view = editor("")
        view.insertText("(", replacementRange: NSRange(location: 0, length: 0))

        #expect(view.string == "()")
        #expect(view.selectedRange().location == 1)
    }

    // MARK: Undo

    @Test func undoRestoresWhatAnEngineEditReplaced() {
        let view = editor("let x = 1")
        view.setSelectedRange(NSRange(location: 0, length: 0))

        view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(view.string == "    let x = 1")

        view.editorUndoManager.undo()

        #expect(view.string == "let x = 1")
    }

    /// `UndoManager.groupsByEvent` closes a group when its event finishes, so the run loop has to
    /// turn between the two presses.
    @Test func undoUnwindsTwoEngineEditsOneAtATime() {
        let view = editor("a\nb")
        view.setSelectedRange(NSRange(location: 0, length: 0))

        view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        RunLoop.current.run(until: Date())
        view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        RunLoop.current.run(until: Date())
        #expect(view.string == "        a\nb")

        view.editorUndoManager.undo()
        #expect(view.string == "    a\nb")

        view.editorUndoManager.undo()
        #expect(view.string == "a\nb")
    }

    // MARK: Recolouring

    @Test func recolouringLeavesTheSelectionWhereItWas() {
        let view = editor("let value = 1")
        let selection = NSRange(location: 4, length: 5)
        view.setSelectedRange(selection)

        view.applyHighlight(
            [
                CodeSpan(text: "let", scope: .keyword),
                CodeSpan(text: " value = ", scope: .plain),
                CodeSpan(text: "1", scope: .number)
            ],
            theme: .muted
        )

        #expect(view.selectedRange() == selection)
    }

    @Test func recolouringDoesNotEnterTheUndoStack() {
        let view = editor("let x = 1")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.doCommand(by: #selector(NSResponder.insertTab(_:)))

        view.applyHighlight([CodeSpan(text: "    let x = 1", scope: .plain)], theme: .muted)
        view.editorUndoManager.undo()

        #expect(view.string == "let x = 1")
    }

    @Test func spansLongerThanTheBufferDoNotPaintPastItsEnd() {
        let view = editor("ab")

        view.applyHighlight(
            [CodeSpan(text: "ab", scope: .keyword), CodeSpan(text: "cdef", scope: .string)],
            theme: .muted
        )

        #expect(view.string == "ab")
    }

    // MARK: Staleness

    @Test func aSupersededHighlightPassIsDiscarded() {
        let coordinator = CodeEditorView.Coordinator(onChange: { _ in })

        let first = coordinator.beginPass()
        let second = coordinator.beginPass()

        #expect(!coordinator.isCurrent(first))
        #expect(coordinator.isCurrent(second))
    }

    // MARK: The narrowed edit

    @Test func onlyTheChangedMiddleIsReplaced() {
        let (range, replacement) = CodeTextView.narrowestEdit(from: "let x = 1", to: "let y = 1")

        #expect(range == NSRange(location: 4, length: 1))
        #expect(replacement == "y")
    }

    @Test func anUnchangedDocumentNarrowsToNothing() {
        let (range, replacement) = CodeTextView.narrowestEdit(from: "same", to: "same")

        #expect(range.length == 0)
        #expect(replacement.isEmpty)
    }

    @Test func aBoundaryNeverLandsInsideASurrogatePair() {
        let (range, replacement) = CodeTextView.narrowestEdit(from: "a🙂b", to: "a🙂c")

        let spliced = ("a🙂b" as NSString).replacingCharacters(in: range, with: replacement)
        #expect(spliced == "a🙂c")
    }

    // MARK: The gutter

    @Test func aLineNumberIsCountedFromTheTop() {
        let text = "one\ntwo\nthree" as NSString

        #expect(CodeGutterRuler.lineNumber(at: 0, in: text) == 1)
        #expect(CodeGutterRuler.lineNumber(at: 4, in: text) == 2)
        #expect(CodeGutterRuler.lineNumber(at: 8, in: text) == 3)
    }

    @Test func theGutterTerminatesOnTextWithNoTrailingNewline() {
        for source in ["let x = 1", "one\ntwo\nthree", "", "\n", "one\ntwo\n"] {
            let view = editor(source)
            let ruler = ruler(for: view)
            view.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
            ruler.frame = NSRect(x: 0, y: 0, width: Reading.gutterWidth, height: 200)

            // Forces layout, so the ruler walks real fragments rather than an empty range.
            _ = view.layoutManager?.glyphRange(for: view.textContainer!)

            let image = NSImage(size: NSSize(width: Reading.gutterWidth, height: 200))
            image.lockFocus()
            ruler.drawHashMarksAndLabels(in: ruler.bounds)
            image.unlockFocus()
        }
    }

    @Test func theGutterDoesNotNumberALineTheTextDoesNotHave() {
        #expect(!CodeGutterRuler.hasLine(at: 9, in: "let x = 1" as NSString))
        #expect(CodeGutterRuler.hasLine(at: 0, in: "let x = 1" as NSString))
    }

    @Test func aTrailingNewlineIsALineOfItsOwn() {
        #expect(CodeGutterRuler.hasLine(at: 2, in: "a\n" as NSString))
        #expect(CodeGutterRuler.hasLine(at: 0, in: "" as NSString))
    }

    @Test func theGutterCountsWhatTheReadingCounts() {
        for source in ["let x = 1", "one\ntwo\nthree", "", "\n", "one\ntwo\n"] {
            let text = source as NSString
            var counted = 0
            var index = 0
            while index <= text.length, CodeGutterRuler.hasLine(at: index, in: text) {
                counted += 1
                let next = NSMaxRange(text.lineRange(for: NSRange(location: index, length: 0)))
                guard next > index else { break }
                index = next
            }

            let reading = source.split(separator: "\n", omittingEmptySubsequences: false).count
            #expect(counted == reading, "\(source.debugDescription)")
        }
    }

    // MARK: Read-only

    @Test func aReadOnlyEditorRefusesTypingAndKeepsNoUndoStack() {
        let view = editor("let x = 1")
        view.isEditable = false
        view.allowsUndo = false

        // `NSTextView` drops `insertText` on a read-only view rather than throwing, so the
        // assertion is on the buffer.
        view.insertText("zzz", replacementRange: NSRange(location: 0, length: 0))

        #expect(view.string == "let x = 1")
        #expect(!view.allowsUndo)
        #expect(view.isSelectable)
    }

    // MARK: Prose gets no highlight pass

    @Test func aProseReadingStartsNoHighlightPass() {
        let view = editor("Dear Ada,\n\nthe engine is finished.")
        let coordinator = coordinator(for: view)

        coordinator.reset(to: view.string, language: nil, isHighlighted: false, theme: .muted)

        #expect(!coordinator.hasPendingPass)
    }

    @Test func aSourceReadingStillStartsOne() {
        let view = editor("let x = 1")
        let coordinator = coordinator(for: view)

        coordinator.reset(to: view.string, language: "swift", isHighlighted: true, theme: .muted)

        #expect(coordinator.hasPendingPass)
    }

    // MARK: The buffer is not rewritten under the caret

    @Test func typingDoesNotMakeTheSourceLookNew() {
        let coordinator = coordinator(for: editor("let x = 1"))
        coordinator.reset(to: "let x = 1", language: "swift", isHighlighted: true, theme: .muted)

        #expect(!coordinator.isNewDocument("let x = 1"))
    }

    @Test func aDifferentSourceIsANewDocument() {
        let coordinator = coordinator(for: editor("let x = 1"))
        coordinator.reset(to: "let x = 1", language: "swift", isHighlighted: true, theme: .muted)

        #expect(coordinator.isNewDocument("let y = 2"))
    }

    @Test func typedTextSurvivesTheRenderItProvokes() {
        let view = editor("let x = 1")
        let coordinator = coordinator(for: view)
        coordinator.reset(to: "let x = 1", language: "swift", isHighlighted: true, theme: .muted)

        view.insertText("!", replacementRange: NSRange(location: 9, length: 0))
        #expect(view.string == "let x = 1!")

        if coordinator.isNewDocument("let x = 1") { view.string = "let x = 1" }

        #expect(view.string == "let x = 1!")
    }

    // MARK: Focus

    @Test func onlyAnEditorHoldsAClaim() {
        let view = editor("let x = 1")
        let coordinator = coordinator(for: view)
        let owner = KeyboardOwner()
        owner.panelKeyChanged(true)

        coordinator.claimKeyboard(owner)
        #expect(owner.heldBy == nil, "no window yet, so the claim is not served")

        coordinator.releaseKeyboard(owner)
        #expect(owner.heldBy == nil)
    }

    // MARK: Fixtures

    private func coordinator(for view: CodeTextView) -> CodeEditorView.Coordinator {
        let coordinator = CodeEditorView.Coordinator(onChange: { _ in })
        coordinator.adopt(textView: view, ruler: ruler(for: view))
        return coordinator
    }

    private func editor(_ source: String) -> CodeTextView {
        let view = CodeTextView(usingTextLayoutManager: false)
        view.isEditable = true
        view.isRichText = false
        view.allowsUndo = true
        view.indentWidth = CodeEditorView.indentWidth
        view.string = source
        view.applyBaseAttributes()
        return view
    }

    private func ruler(for view: CodeTextView) -> CodeGutterRuler {
        let scrollView = NSScrollView()
        scrollView.documentView = view
        let ruler = CodeGutterRuler(scrollView: scrollView, orientation: .verticalRuler)
        ruler.clientView = view
        return ruler
    }
}
