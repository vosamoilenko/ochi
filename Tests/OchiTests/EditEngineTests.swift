import Foundation
import Testing
@testable import Ochi

/// Fixtures use `|` for a caret and `«…»` for a selection, removed through `NSString` so offsets
/// stay UTF-16 like the editor's.
@Suite("Edit engine")
struct EditEngineTests {
    private func buffer(_ fixture: String) -> EditBuffer {
        let source = fixture as NSString
        let caret = source.range(of: "|")
        if caret.location != NSNotFound {
            let text = source.replacingCharacters(in: caret, with: "")
            return EditBuffer(text: text, selectedRange: NSRange(location: caret.location, length: 0))
        }
        let open = source.range(of: "«")
        let close = source.range(of: "»")
        #expect(open.location != NSNotFound && close.location != NSNotFound)
        let mutable = NSMutableString(string: source)
        mutable.deleteCharacters(in: close)
        mutable.deleteCharacters(in: open)
        return EditBuffer(
            text: mutable as String,
            selectedRange: NSRange(location: open.location, length: close.location - open.location - open.length)
        )
    }

    private func expect(_ actual: EditBuffer, _ fixture: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(actual == buffer(fixture), sourceLocation: sourceLocation)
    }

    @Test func tabAdvancesToTheNextStop() {
        expect(EditEngine.indent(buffer("abc|"), width: 4), "abc |")
        expect(EditEngine.indent(buffer("ab«cd»ef"), width: 4), "ab  |ef")
    }

    @Test func wholeLineAndMultilineSelectionsIndentAsBlocks() {
        expect(EditEngine.indent(buffer("«one»"), width: 2), "«  one»")
        let once = EditEngine.indent(buffer("«one\n  two\n»three"), width: 2)
        expect(once, "«  one\n    two\n»three")
        expect(EditEngine.indent(once, width: 2), "«    one\n      two\n»three")
    }

    @Test func outdentRemovesOnlyLeadingWhitespace() {
        expect(EditEngine.outdent(buffer("«    one\n\ttwo\nthree»"), width: 2), "«  one\ntwo\nthree»")
        expect(EditEngine.outdent(buffer("|word"), width: 4), "|word")
        expect(EditEngine.outdent(buffer("  wo|rd"), width: 4), "wo|rd")
    }

    @Test func newlineCopiesIndentAndAddsOneLevelAfterAnOpener() {
        expect(EditEngine.newline(buffer("  value|"), width: 4), "  value\n  |")
        expect(EditEngine.newline(buffer("  branch:|   "), width: 4), "  branch:\n      |")
    }

    @Test func newlineExpandsMatchingBraces() {
        for fixture in ["if ready {|}", "items[|]", "call(|)"] {
            let expected: String
            if fixture.hasPrefix("if") { expected = "if ready {\n    |\n}" }
            else if fixture.hasPrefix("items") { expected = "items[\n    |\n]" }
            else { expected = "call(\n    |\n)" }
            expect(EditEngine.newline(buffer(fixture), width: 4), expected)
        }
    }

    @Test func pairInsertionWrapsAndPlacesTheCaret() {
        expect(EditEngine.insertPair(buffer("say «hello»"), character: "\"")!, "say \"«hello»\"")
        expect(EditEngine.insertPair(buffer("call|"), character: "(")!, "call(|)")
        expect(EditEngine.insertPair(buffer("code |"), character: "`")!, "code `|`")
    }

    @Test func closerTypesOverAndOpeningBeforeAWordFallsThrough() {
        expect(EditEngine.insertPair(buffer("call(|)"), character: ")")!, "call()|")
        expect(EditEngine.insertPair(buffer("\"text|\""), character: "\"")!, "\"text\"|")
        #expect(EditEngine.insertPair(buffer("|word"), character: "(") == nil)
        #expect(EditEngine.insertPair(buffer("|界"), character: "[") == nil)
        #expect(EditEngine.insertPair(buffer("|word"), character: "x") == nil)
    }

    @Test func backwardDeleteHandlesEmptyPairsAndIndentStops() {
        for fixture in ["(|)", "[|]", "{|}", "\"|\"", "'|'"] {
            expect(EditEngine.deleteBackward(buffer(fixture), width: 4)!, "|")
        }
        expect(EditEngine.deleteBackward(buffer("      |value"), width: 4)!, "    |value")
        #expect(EditEngine.deleteBackward(buffer("word|"), width: 4) == nil)
    }

    @Test func commentsUseOneMinimumIndentColumnAcrossAMixedBlock() {
        let input = buffer("«  first\n    # second\n\n      third»")
        expect(
            EditEngine.toggleComment(input, token: "#"),
            "«  # first\n  #   # second\n\n  #     third»"
        )
    }

    @Test func commentToggleIsReversibleAndSkipsBlankLines() {
        let original = buffer("«  alpha\n\n    beta»")
        let commented = EditEngine.toggleComment(original, token: "//")
        expect(commented, "«  // alpha\n\n  //   beta»")
        #expect(EditEngine.toggleComment(commented, token: "//") == original)
    }

    @Test func languageCommentTokensMatchTheirActualSyntax() {
        let samples: [(String, String?)] = [
            ("swift", "//"), ("powershell", "#"), ("graphql", "#"), ("sql", "--"),
            ("ini", ";"), ("json", nil), ("css", nil), ("scss", nil), ("xml", nil),
            ("markdown", nil), ("diff", nil)
        ]
        for (language, token) in samples {
            #expect(EditEngine.commentToken(forLanguage: language) == token)
        }
        #expect(EditEngine.commentToken(forLanguage: nil) == nil)
        #expect(EditEngine.commentToken(forLanguage: "unknown") == nil)
    }

    @Test func linesMoveWithTheirSelection() {
        expect(EditEngine.moveLine(buffer("zero\n«one\ntwo\n»three"), up: true), "«one\ntwo\n»zero\nthree")
        expect(EditEngine.moveLine(buffer("zero\n«one\ntwo»\nthree"), up: false), "zero\nthree\n«one\ntwo»")
    }

    @Test func movingPastEitherBufferEndIsANoOp() {
        let first = buffer("|first\nsecond")
        let last = buffer("first\nlast|")
        #expect(EditEngine.moveLine(first, up: true) == first)
        #expect(EditEngine.moveLine(last, up: false) == last)
    }

    @Test func deletingLinesLeavesTheCaretAtTheFollowingLine() {
        expect(EditEngine.deleteLine(buffer("zero\n«one\ntwo\n»three")), "zero\n|three")
        expect(EditEngine.deleteLine(buffer("zero\nlast|")), "zero|")
        expect(EditEngine.deleteLine(buffer("only|")), "|")
    }

    @Test func everyCaretOffsetRemainsUTF16Correct() {
        // 🙂 is two UTF-16 units, while each CJK character is one.
        expect(EditEngine.indent(buffer("🙂x|"), width: 4), "🙂x |")
        expect(EditEngine.indent(buffer("界界|"), width: 4), "界界  |")
        expect(EditEngine.newline(buffer("🙂 {|}"), width: 2), "🙂 {\n  |\n}")
        expect(EditEngine.insertPair(buffer("🙂|"), character: "[")!, "🙂[|]")
    }
}
