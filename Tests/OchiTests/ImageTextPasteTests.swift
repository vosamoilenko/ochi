import AppKit
import Foundation
import Testing

@testable import Ochi

/// A named pasteboard, never `.general`: these run alongside a real clipboard.
@Suite struct ImageTextPasteTests {
    /// `NSPasteboard` is not `Sendable` and `write` is nonisolated async, so passing one trips
    /// region isolation; the class is documented thread-safe.
    private struct Board: @unchecked Sendable {
        let pasteboard: NSPasteboard

        init(_ name: String) {
            pasteboard = NSPasteboard(name: .init("NotchClipboardTests.\(name)"))
            pasteboard.clearContents()
        }

        var string: String? { pasteboard.string(forType: .string) }
    }

    private func imageClip(text: String?) -> Clip {
        Clip(
            id: UUID(),
            kind: .image,
            createdAt: Date(timeIntervalSince1970: 10),
            isFavorite: false,
            sourceBundleID: "com.apple.Preview",
            blobFilename: "shot.png",
            imageText: text
        )
    }

    private final class Resolver: @unchecked Sendable {
        private(set) var calls = 0
        private let answer: String?

        init(_ answer: String?) { self.answer = answer }

        var fn: @Sendable (UUID) async -> String? {
            { _ in
                self.calls += 1
                return self.answer
            }
        }
    }

    // MARK: - The three states

    @Test func stampedTextIsWhatGetsWritten() async {
        let board = Board("stamped")
        let resolver = Resolver("hello from the screenshot")

        let wrote = await ImageClipType().write(
            imageClip(text: "hello from the screenshot"),
            to: board.pasteboard,
            PasteOptions(plainOnly: true, awaitImageText: resolver.fn)
        )

        #expect(wrote)
        #expect(board.string == "hello from the screenshot")
        #expect(resolver.calls == 0)
    }

    @Test func anEmptyStampDeclinesAndNeverWaits() async {
        let board = Board("empty")
        let resolver = Resolver("text that must not be reached")

        let wrote = await ImageClipType().write(
            imageClip(text: ""),
            to: board.pasteboard,
            PasteOptions(plainOnly: true, awaitImageText: resolver.fn)
        )

        #expect(wrote == false)
        #expect(board.string == nil)
        #expect(resolver.calls == 0)
    }

    @Test func anUnreadImageWaitsForTheRefinerRatherThanDeclining() async {
        let board = Board("pending")
        let resolver = Resolver("read on the second look")

        let wrote = await ImageClipType().write(
            imageClip(text: nil),
            to: board.pasteboard,
            PasteOptions(plainOnly: true, awaitImageText: resolver.fn)
        )

        #expect(wrote)
        #expect(board.string == "read on the second look")
        #expect(resolver.calls == 1)
    }

    @Test func givingUpOnTheWaitDeclinesRatherThanWritingEmpty() async {
        let board = Board("timeout")
        let resolver = Resolver(nil)

        let wrote = await ImageClipType().write(
            imageClip(text: nil),
            to: board.pasteboard,
            PasteOptions(plainOnly: true, awaitImageText: resolver.fn)
        )

        #expect(wrote == false)
        #expect(board.string == nil)
        #expect(resolver.calls == 1)
    }

    @Test func noResolverDeclinesWithoutWaiting() async {
        let board = Board("noresolver")

        let wrote = await ImageClipType().write(
            imageClip(text: nil),
            to: board.pasteboard,
            PasteOptions(plainOnly: true)
        )

        #expect(wrote == false)
        #expect(board.string == nil)
    }

    // MARK: - The other axis

    @Test func theRichPathNeverConsultsTheResolver() async {
        let board = Board("rich")
        let resolver = Resolver("ocr text")

        let wrote = await ImageClipType().write(
            imageClip(text: nil),
            to: board.pasteboard,
            PasteOptions(plainOnly: false, awaitImageText: resolver.fn)
        )

        #expect(wrote == false)
        #expect(board.string == nil)
        #expect(resolver.calls == 0)
    }
}
