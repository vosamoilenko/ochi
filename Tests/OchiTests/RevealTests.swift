import Foundation
import Testing

@testable import Ochi

/// The service is built per test rather than `.shared`, so revealed plaintext never carries between
/// concurrent cases.
@MainActor
@Suite struct RevealTests {
    private func secret(_ id: UUID = UUID()) -> Clip {
        Clip(
            id: id,
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.apple.Terminal",
            text: "•••• 4f2a",
            isVaulted: true
        )
    }

    /// `lifetime` defaults to something no test reaches, so a timer cannot fire between two
    /// `await`s on a loaded machine.
    private func revealable(
        _ plaintext: String = ("sk-ant-" + "api03-0000000000000000000000004f2a"),
        lifetime: Duration = .seconds(600),
        requiresAuth: Bool = false,
        authenticates: Bool = true
    ) async throws -> (state: RevealState, clip: Clip, vault: StubSecretVault) {
        let vault = StubSecretVault()
        let clip = secret()
        let reference = try await vault.store(plaintext, for: clip.id)
        let state = RevealState(
            vault: vault,
            requiresAuth: { requiresAuth },
            authenticate: { _ in authenticates }
        )
        state.lifetime = lifetime
        state.adopt(references: [clip.id: reference])
        return (state, clip, vault)
    }

    // MARK: The gesture

    @Test func revealReadsThePlaintextBackOutOfTheVault() async throws {
        let (state, clip, _) = try await revealable()
        #expect(state.isRevealed(clip.id) == false)

        await state.reveal(clip: clip)
        #expect(state.text(for: clip.id) == ("sk-ant-" + "api03-0000000000000000000000004f2a"))
    }

    @Test func anUnvaultedClipRevealsNothing() async throws {
        let (state, _, vault) = try await revealable()
        var ordinary = secret()
        ordinary.isVaulted = false

        await state.reveal(clip: ordinary)
        #expect(state.isRevealed(ordinary.id) == false)
        #expect(await vault.readCallCount == 0)
    }

    @Test func cancellingAuthenticationLeavesTheCardBlurred() async throws {
        let (state, clip, vault) = try await revealable(requiresAuth: true, authenticates: false)

        await state.reveal(clip: clip)
        #expect(state.isRevealed(clip.id) == false)
        #expect(await vault.readCallCount == 0)
    }

    @Test func authenticatingRevealsIt() async throws {
        let (state, clip, _) = try await revealable(requiresAuth: true, authenticates: true)
        await state.reveal(clip: clip)
        #expect(state.isRevealed(clip.id))
    }

    @Test func aSecondRevealRearmsRatherThanReReading() async throws {
        let (state, clip, vault) = try await revealable(requiresAuth: true, authenticates: true)
        await state.reveal(clip: clip)
        await state.reveal(clip: clip)
        #expect(state.isRevealed(clip.id))
        #expect(await vault.readCallCount == 1)
    }

    // MARK: The two ways it goes away

    @Test func revealExpiresOnItsOwn() async throws {
        let (state, clip, _) = try await revealable(lifetime: .milliseconds(20))
        await state.reveal(clip: clip)
        #expect(state.isRevealed(clip.id))

        await state.settleExpiry(clip.id)
        #expect(state.isRevealed(clip.id) == false)
        #expect(state.text(for: clip.id) == nil)
    }

    @Test func revealIsPrunedWithTheClip() async throws {
        let (state, clip, vault) = try await revealable()
        await state.reveal(clip: clip)
        #expect(state.isRevealed(clip.id))

        state.prune(keeping: [])
        #expect(state.isRevealed(clip.id) == false)

        await state.reveal(clip: clip)
        #expect(state.isRevealed(clip.id) == false)
        #expect(await vault.readCallCount == 1)
    }

    @Test func pruningKeepsWhatSurvives() async throws {
        let (state, clip, _) = try await revealable()
        await state.reveal(clip: clip)

        state.prune(keeping: [clip.id, UUID()])
        #expect(state.isRevealed(clip.id))

        state.removeAll()
        #expect(state.plaintext.isEmpty)
    }

    @Test func hideBlursItImmediately() async throws {
        let (state, clip, _) = try await revealable(lifetime: .seconds(600))
        await state.reveal(clip: clip)
        state.hide(clip: clip)
        #expect(state.isRevealed(clip.id) == false)
    }

    // MARK: The chord

    @Test func optionRIsReveal() {
        #expect(
            keyCommand(
                for: KeyStroke(keyCode: 15, characters: "r", modifiers: [.option]),
                isSearching: false
            ) == .revealSelected
        )
        #expect(
            keyCommand(
                for: KeyStroke(keyCode: 15, characters: "r", modifiers: [.option]),
                isSearching: true
            ) == .revealSelected
        )
        #expect(
            keyCommand(
                for: KeyStroke(keyCode: 15, characters: "r", modifiers: [.option, .shift]),
                isSearching: false
            ) != .revealSelected
        )
        #expect(
            keyCommand(for: KeyStroke(keyCode: 15, characters: "r"), isSearching: false)
                == .action(.beginSearch("r"))
        )
    }
}
