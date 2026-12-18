import AppKit
import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite struct PasteboardDumpTests {
    /// A private pasteboard, so a test never reads or clobbers the real clipboard.
    private func pasteboard(_ name: String) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("NotchClipboardTests.\(name)"))
        pasteboard.clearContents()
        return pasteboard
    }

    @Test func recordsEveryDeclaredTypeWithItsBytes() {
        let board = pasteboard("types")
        board.setString("hello", forType: .string)
        board.setString("<b>hello</b>", forType: .html)

        let dump = PasteboardDump.read(from: board, sourceBundleID: "com.test")
        let byType = Dictionary(uniqueKeysWithValues: dump.entries.map { ($0.type, $0) })
        #expect(byType[NSPasteboard.PasteboardType.string.rawValue]?.byteCount == 5)
        #expect(byType[NSPasteboard.PasteboardType.html.rawValue]?.byteCount == 12)
        // AppKit declares legacy aliases alongside the types set, so there are more entries than
        // types.
        #expect(dump.entries.count > 2)
        #expect(dump.sourceBundleID == "com.test")
    }

    @Test func nonTextBytesHaveNoPreview() {
        let board = pasteboard("binary")
        board.setData(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02, 0xFF]), forType: .png)

        let entry = PasteboardDump.read(from: board, sourceBundleID: "com.test").entries.first
        #expect(entry?.byteCount == 8)
        #expect(entry?.preview == nil)
    }

    @Test func previewIsOneLine() {
        let board = pasteboard("multiline")
        board.setString("# Title\n\n- one\n- two", forType: .string)

        let preview = PasteboardDump.read(from: board, sourceBundleID: "com.test")
            .entries.first?.preview
        #expect(preview == "# Title  - one - two")
    }

    @Test func utf16TextStillPreviews() {
        let board = pasteboard("utf16")
        let type = NSPasteboard.PasteboardType("public.utf16-plain-text")
        board.setData(Data("hello".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }), forType: type)

        let entry = PasteboardDump.read(from: board, sourceBundleID: "com.test")
            .entries.first { $0.type == type.rawValue }
        #expect(entry?.preview == "hello")
    }

    @Test func longPreviewsAreTruncatedVisibly() {
        let board = pasteboard("long")
        board.setString(String(repeating: "a", count: 500), forType: .string)

        let preview = PasteboardDump.read(from: board, sourceBundleID: "com.test")
            .entries.first?.preview
        #expect(preview?.hasSuffix("…") == true)
        #expect((preview?.count ?? 0) < 500)
    }

    @Test func outcomeLabelsSayWhatHappened() {
        #expect(PasteboardDump.Outcome.stored(.code, isNew: true).label == "code")
        #expect(
            PasteboardDump.Outcome.stored(.text, isNew: true, pendingCode: true).label
                == "text → code pending"
        )
        #expect(PasteboardDump.Outcome.stored(.text, isNew: false).label == "text · deduped")
        #expect(PasteboardDump.Outcome.skipped("ignored app").label == "ignored app")
        #expect(PasteboardDump.Outcome.skipped("ignored app").isSkip)
        #expect(!PasteboardDump.Outcome.stored(.link, isNew: true).isSkip)
    }
}

@MainActor
@Suite struct CaptureDebugLogTests {
    private func dump(_ changeCount: Int) -> PasteboardDump {
        PasteboardDump(
            changeCount: changeCount,
            sourceBundleID: "com.test",
            capturedAt: Date(),
            entries: []
        )
    }

    @Test func newestFirst() {
        let log = CaptureDebugLog()
        log.record(dump(1))
        log.record(dump(2))
        #expect(log.latest?.changeCount == 2)
        #expect(log.readings.map(\.changeCount) == [2, 1])
    }

    @Test func oldReadingsAreDropped() {
        let log = CaptureDebugLog()
        for count in 1...40 { log.record(dump(count)) }
        #expect(log.readings.count == 12)
        #expect(log.latest?.changeCount == 40)
    }
}

@Suite struct DebugPanelGeometryTests {
    @Test func theBenchCostsTheShellItsHeightPlusOneGap() {
        let off = Token.Metric.panelHeight(shelfHeight: 200, debugHeight: 0)
        let on = Token.Metric.panelHeight(
            shelfHeight: 200,
            debugHeight: Token.Metric.debugBlockHeight(enabled: true)
        )
        #expect(on - off == Token.Metric.debugPanelHeight + Token.Metric.shelfToDebug)
    }

    @Test func disabledCostsNothing() {
        #expect(Token.Metric.debugBlockHeight(enabled: false) == 0)
    }
}
