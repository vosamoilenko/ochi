import AppKit
import Foundation
import Testing

@testable import Ochi

@Suite struct ClipClassifierTests {
    @Test func finderCopyIsAFileNotText() {
        let snapshot = PasteboardSnapshot(
            types: ["public.file-url", "public.utf8-plain-text"],
            fileURLs: [URL(fileURLWithPath: "/tmp/notes.md")],
            plainText: "/tmp/notes.md"
        )
        #expect(ClipClassifier.classify(snapshot)?.kind == .file)
    }

    @Test func fileByteSizeIsLogicalNotBlockRounded() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("notch-bytesize-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let snapshot = PasteboardSnapshot(
            types: ["public.file-url"],
            fileURLs: [url]
        )
        guard case let .file(_, _, byteSize) = ClipClassifier.classify(snapshot) else {
            Issue.record("expected a file payload")
            return
        }
        #expect(byteSize == 1)
    }

    @Test func figmaCopyIsAnImageNotAColor() {
        let snapshot = PasteboardSnapshot(
            types: ["public.png", "public.utf8-plain-text"],
            plainText: "#0D99FF",
            imageData: Data([0x89, 0x50]),
            imageType: "public.png"
        )
        #expect(ClipClassifier.classify(snapshot)?.kind == .image)
    }

    @Test func hexStringAloneIsAColor() {
        let snapshot = PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "#0d99ff")
        #expect(ClipClassifier.classify(snapshot) == .color(hex: "#0D99FF"))
    }

    @Test func richTextFallsBackToItsPlainRepresentation() {
        let snapshot = PasteboardSnapshot(
            types: ["public.rtf", "public.utf8-plain-text"],
            plainText: "Hello"
        )
        #expect(ClipClassifier.classify(snapshot) == .text("Hello"))
    }

    @Test func concealedPasteboardsAreNeverCaptured() {
        let snapshot = PasteboardSnapshot(
            types: ["org.nspasteboard.ConcealedType", "public.utf8-plain-text"],
            plainText: "hunter2"
        )
        #expect(ClipClassifier.classify(snapshot) == nil)
    }

    @Test func whitespaceOnlyTextIsNotAClip() {
        let snapshot = PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "   \n ")
        #expect(ClipClassifier.classify(snapshot) == nil)
    }

    @Test func emptyPasteboardYieldsNothing() {
        #expect(ClipClassifier.classify(PasteboardSnapshot()) == nil)
    }

    @Test func textIsTrimmed() {
        let snapshot = PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "  padded\n")
        #expect(ClipClassifier.classify(snapshot) == .text("padded"))
    }

    @Test func onlyOneProbeClaimsAnyGivenSnapshot() {
        let contested = PasteboardSnapshot(
            types: ["public.file-url", "public.png", "public.utf8-plain-text"],
            fileURLs: [URL(fileURLWithPath: "/tmp/notes.md")],
            plainText: "#0D99FF",
            imageData: Data([0x89, 0x50]),
            imageType: "public.png"
        )
        let claims = ClipTypes.probes.compactMap { $0.payload(from: contested) }
        #expect(claims.map(\.kind) == [.file, .image, .color, .text])
        #expect(ClipClassifier.classify(contested)?.kind == .file)
    }

    @Test func textProbeIsTheFallbackAndNothingElseTakesProse() {
        let prose = PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "hello there")
        let claims = ClipTypes.probes.compactMap { $0.payload(from: prose) }
        #expect(claims == [.text("hello there")])
        #expect(ClipTypes.probes.last is TextProbe)
    }
}

@Suite struct ColorParserTests {
    @Test(arguments: [
        ("#fff", "#FFFFFF"),
        ("#FFF", "#FFFFFF"),
        ("#0d99ff", "#0D99FF"),
        ("0D99FF", "#0D99FF"),
        ("#12345678", "#12345678"),
        ("#f00a", "#FF0000AA"),
        ("rgb(13, 153, 255)", "#0D99FF"),
        ("rgb(13 153 255)", "#0D99FF"),
        ("rgba(255, 0, 0, 0.5)", "#FF000080"),
        ("hsl(0, 100%, 50%)", "#FF0000"),
        ("hsl(120, 100%, 50%)", "#00FF00"),
        ("hsl(240deg, 100%, 50%)", "#0000FF"),
        ("hsl(0, 0%, 100%)", "#FFFFFF"),
        ("hsb(0, 100%, 100%)", "#FF0000"),
        ("hsb(120, 100%, 50%)", "#008000"),
        ("hsv(240, 100%, 100%)", "#0000FF"),
        ("hsba(0, 100%, 100%, 0.5)", "#FF000080"),
        ("oklab(51.1% 0.0279 -0.2284)", "#4F46E5"),
        ("oklab(51.1% 0.0279 -0.2284 / 0.5)", "#4F46E580"),
        ("oklch(100% 0 0)", "#FFFFFF"),
        ("oklch(1 0 0)", "#FFFFFF")
    ])
    func parses(_ input: String, _ expected: String) {
        #expect(ColorParser.hex(from: input) == expected)
    }

    @Test func outOfGamutClampsRatherThanFailing() {
        #expect(ColorParser.hex(from: "oklch(70% 0.4 150)") == "#00D600")
    }

    @Test func theOKNotationsLandWithinOneUnit() {
        #expect(ColorParser.hex(from: "oklch(62.8% 0.2577 29.2)") == "#FF0001")
    }

    @Test(arguments: ["facade", "decade", "beef", "hello", "#12345", "12345", "", "#"])
    func rejects(_ input: String) {
        #expect(ColorParser.hex(from: input) == nil)
    }

    @Test func casingAndShorthandCollapseToOneIdentity() {
        let short = ClipClassifier.classify(
            PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "#fff")
        )
        let long = ClipClassifier.classify(
            PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "#FFFFFF")
        )
        #expect(short?.contentHash == long?.contentHash)
    }
}
