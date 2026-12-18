import AppKit
import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite struct VaultPasteTests {
    /// `NSPasteboard` is not `Sendable` and `write` is async, so the box is a compile-time
    /// formality.
    private struct Board: @unchecked Sendable {
        let pasteboard: NSPasteboard

        init(_ name: String) {
            pasteboard = NSPasteboard(name: .init("NotchClipboardTests.vault.\(name)"))
            pasteboard.clearContents()
        }

        var string: String? { pasteboard.string(forType: .string) }
    }

    private let secret = ("sk-proj-" + "3kryFMT07elszGNU18fmtAHOV29gnuBIPW3")

    private func fixture() async throws -> (StubSecretVault, Clip, String) {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        try await store.captureAndVault(secret)
        let record = try #require(await store.records().first)
        return (vault, Clip(record), try #require(record.vaultRef))
    }

    @Test func aVaultedClipPastesItsPlaintext() async throws {
        let board = Board("plaintext")
        let (vault, clip, ref) = try await fixture()

        let wrote = await TextClipType().write(
            clip,
            to: board.pasteboard,
            PasteOptions(
                plainOnly: true,
                awaitVaulted: { _ in try? await vault.read(ref) }
            )
        )

        #expect(wrote)
        #expect(board.string == secret)
        #expect(await vault.readCallCount == 1)
    }

    @Test func aVaultMissDeclinesThePasteRatherThanPastingTheMask() async throws {
        let board = Board("miss")
        let (vault, clip, ref) = try await fixture()
        try await vault.remove(ref)

        let wrote = await TextClipType().write(
            clip,
            to: board.pasteboard,
            PasteOptions(
                plainOnly: true,
                awaitVaulted: { _ in try? await vault.read(ref) }
            )
        )

        #expect(wrote == false)
        #expect(board.string == nil)
        #expect(board.string != clip.text)
    }

    @Test func refinersSkipVaultedRows() async throws {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        try await store.captureAndVault(secret)
        let calls = Tally()
        let refiner = FakeRefiner(verdict: { record in
            await calls.increment()
            return .stamped(record.id)
        })
        let drain = RefinementDrain(refiner: refiner, store: store, isEnabled: true)

        await drain.kick()
        await drain.settle()

        let record = try #require(await store.records().first)
        #expect(record.vaultRef != nil)
        #expect(record.isRefined(by: FakeRefiner.stampKey))
        #expect(await calls.value == 0)
    }

    @Test func aVaultedClipOffersNoVariants() {
        let savedPairs = TranslationService.shared.pairsOverride
        TranslationService.shared.pairsOverride = [LanguagePair(source: "de", target: "en")]
        defer { TranslationService.shared.pairsOverride = savedPairs }
        let clip = Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10),
            isFavorite: false,
            sourceBundleID: "com.apple.TextEdit",
            text: "Der Wagen steht draußen",
            isVaulted: true
        )

        #expect(TextClipType().variants(for: clip).isEmpty)
    }
}
