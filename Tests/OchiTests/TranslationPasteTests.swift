import AppKit
import Foundation
import Testing

@testable import Ochi

/// Nothing here touches `Preferences`: a pair installed in real settings across an `await` made
/// unrelated suites fail.
@Suite struct TranslationPasteTests {
    /// `NSPasteboard` is not `Sendable` and `write` is async, so the box is a compile-time
    /// formality.
    private struct Board: @unchecked Sendable {
        let pasteboard: NSPasteboard

        /// Prefixed with the suite name: `ImageTextPasteTests` uses the same case names, and two
        /// suites sharing one named pasteboard collide.
        init(_ name: String) {
            pasteboard = NSPasteboard(name: .init("NotchClipboardTests.translation.\(name)"))
            pasteboard.clearContents()
        }

        var string: String? { pasteboard.string(forType: .string) }
    }

    private final class Resolver: @unchecked Sendable {
        private(set) var calls = 0
        private(set) var lastText: String?
        private let answer: String?

        init(_ answer: String?) { self.answer = answer }

        var fn: @Sendable (UUID, String, LanguagePair) async -> String? {
            { _, text, _ in
                self.calls += 1
                self.lastText = text
                return self.answer
            }
        }
    }

    private let pair = LanguagePair(source: "de", target: "en")

    private func textClip(_ text: String) -> Clip {
        Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10),
            isFavorite: false,
            sourceBundleID: "com.apple.TextEdit",
            text: text
        )
    }

    private var translatedVariant: ClipVariant {
        ClipVariant(id: pair.id.uuidString, label: pair.label)
    }

    // MARK: - Following the variant

    @Test func aTranslatedVariantPastesTheTranslation() async {
        let board = Board("translated")
        let resolver = Resolver("the car has been outside since last night")
        let clip = textClip("Der Wagen steht seit gestern Abend draußen")

        let wrote = await TextClipType().write(
            clip,
            to: board.pasteboard,
            PasteOptions(
                plainOnly: true,
                variant: translatedVariant,
                pair: pair,
                awaitTranslation: resolver.fn
            )
        )

        #expect(wrote)
        #expect(board.string == "the car has been outside since last night")
        #expect(resolver.calls == 1)
        #expect(resolver.lastText == "Der Wagen steht seit gestern Abend draußen")
    }

    @Test func theOriginalVariantNeverConsultsTheResolver() async {
        let board = Board("original")
        let resolver = Resolver("must not be reached")
        let clip = textClip("Der Wagen steht draußen")

        let wrote = await TextClipType().write(
            clip,
            to: board.pasteboard,
            PasteOptions(
                plainOnly: true,
                variant: ClipVariant(id: TextClipType.originalVariantID, label: "Original"),
                awaitTranslation: resolver.fn
            )
        )

        #expect(wrote)
        #expect(board.string == "Der Wagen steht draußen")
        #expect(resolver.calls == 0)
    }

    @Test func noVariantPastesTheSourceWithoutWaiting() async {
        let board = Board("novariant")
        let resolver = Resolver("must not be reached")
        let clip = textClip("plain text")

        let wrote = await TextClipType().write(
            clip,
            to: board.pasteboard,
            PasteOptions(plainOnly: true, awaitTranslation: resolver.fn)
        )

        #expect(wrote)
        #expect(board.string == "plain text")
        #expect(resolver.calls == 0)
    }

    @Test func aVariantWhosePairWasRemovedFallsBackToTheSource() async {
        let board = Board("stale")
        let resolver = Resolver("must not be reached")
        let clip = textClip("Der Wagen steht draußen")

        let wrote = await TextClipType().write(
            clip,
            to: board.pasteboard,
            PasteOptions(
                plainOnly: true,
                variant: translatedVariant,
                pair: nil,
                awaitTranslation: resolver.fn
            )
        )

        #expect(wrote)
        #expect(board.string == "Der Wagen steht draußen")
        #expect(resolver.calls == 0)
    }

    // MARK: - Declining

    @Test func aDeadlineExpiryDeclinesRatherThanPastingTheSource() async {
        let board = Board("deadline")
        let resolver = Resolver(nil)
        let clip = textClip("Der Wagen steht draußen")

        let wrote = await TextClipType().write(
            clip,
            to: board.pasteboard,
            PasteOptions(
                plainOnly: true,
                variant: translatedVariant,
                pair: pair,
                awaitTranslation: resolver.fn
            )
        )

        #expect(wrote == false)
        #expect(board.string == nil)
        #expect(resolver.calls == 1)
    }

    @Test func anEmptyTranslationDeclines() async {
        let board = Board("empty")
        let resolver = Resolver("")
        let clip = textClip("Der Wagen steht draußen")

        let wrote = await TextClipType().write(
            clip,
            to: board.pasteboard,
            PasteOptions(
                plainOnly: true,
                variant: translatedVariant,
                pair: pair,
                awaitTranslation: resolver.fn
            )
        )

        #expect(wrote == false)
        #expect(board.string == nil)
    }

    @Test func noResolverPastesTheSource() async {
        let board = Board("noresolver")
        let clip = textClip("Der Wagen steht draußen")

        let wrote = await TextClipType().write(
            clip,
            to: board.pasteboard,
            PasteOptions(plainOnly: true, variant: translatedVariant, pair: pair)
        )

        #expect(wrote)
        #expect(board.string == "Der Wagen steht draußen")
    }
}
