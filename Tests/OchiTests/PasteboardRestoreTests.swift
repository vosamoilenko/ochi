import AppKit
import Foundation
import Testing

@testable import Ochi

@Suite struct PasteboardRestoreTests {
    /// Never `.general`: these run alongside a real clipboard.
    private func scratchPasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("NotchClipboardTests.restore.\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    // MARK: - Fidelity

    @Test func plainTextComesBackUnchanged() {
        let pasteboard = scratchPasteboard()
        pasteboard.setString("what the user copied", forType: .string)

        let snapshot = PasteService.Snapshot(of: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("the chord's reading", forType: .string)
        snapshot.restore(to: pasteboard)

        #expect(pasteboard.string(forType: .string) == "what the user copied")
    }

    @Test func imageDataSurvivesTheChordsTextWrite() throws {
        let pasteboard = scratchPasteboard()
        let png = try #require(TestImage.png())
        pasteboard.setData(png, forType: .png)

        let snapshot = PasteService.Snapshot(of: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("words read out of the screenshot", forType: .string)
        snapshot.restore(to: pasteboard)

        #expect(pasteboard.data(forType: .png) == png)
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func everyTypeOnAnItemIsKept() throws {
        let pasteboard = scratchPasteboard()
        let rtf = Data("{\\rtf1\\ansi styled}".utf8)
        let item = NSPasteboardItem()
        item.setData(rtf, forType: .rtf)
        item.setString("styled", forType: .string)
        pasteboard.writeObjects([item])

        let snapshot = PasteService.Snapshot(of: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("clobbered", forType: .string)
        snapshot.restore(to: pasteboard)

        #expect(pasteboard.data(forType: .rtf) == rtf)
        #expect(pasteboard.string(forType: .string) == "styled")
        #expect(pasteboard.pasteboardItems?.count == 1)
    }

    @Test func multipleItemsStayMultipleItems() {
        let pasteboard = scratchPasteboard()
        pasteboard.writeObjects(["one", "two", "three"].map { text in
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            return item
        })

        let snapshot = PasteService.Snapshot(of: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("clobbered", forType: .string)
        snapshot.restore(to: pasteboard)

        #expect(pasteboard.pasteboardItems?.count == 3)
        #expect(pasteboard.pasteboardItems?.compactMap { $0.string(forType: .string) }
            == ["one", "two", "three"])
    }

    @Test func anEmptyClipboardRestoresToEmpty() {
        let pasteboard = scratchPasteboard()

        let snapshot = PasteService.Snapshot(of: pasteboard)
        pasteboard.setString("the chord's reading", forType: .string)
        snapshot.restore(to: pasteboard)

        #expect(pasteboard.string(forType: .string) == nil)
        #expect(pasteboard.pasteboardItems?.isEmpty == true)
    }

    // MARK: - Disowning the write

    @Test func restoreReportsTheChangeCountItProduced() {
        let pasteboard = scratchPasteboard()
        pasteboard.setString("original", forType: .string)

        let snapshot = PasteService.Snapshot(of: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("reading", forType: .string)

        #expect(snapshot.restore(to: pasteboard) == pasteboard.changeCount)
    }

    // MARK: - Which modes restore

    @Test func onlyTheChordRestores() {
        #expect(PasteService.Mode.plainPaste.restoresPasteboard)
        #expect(!PasteService.Mode.plainCopyOnly.restoresPasteboard)
        #expect(!PasteService.Mode.auto.restoresPasteboard)
    }
}
