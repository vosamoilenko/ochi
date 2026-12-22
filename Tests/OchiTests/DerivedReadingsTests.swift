import Foundation
import Testing

@testable import Ochi

/// Each case builds its own set rather than `DerivedReadings.shared`, because the suite runs
/// concurrently in one process.
@MainActor
@Suite("Derived readings, through the model")
struct DerivedReadingsTests {
    private func clip(_ text: String, vaulted: Bool = false) -> Clip {
        Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.apple.Terminal",
            text: text,
            isVaulted: vaulted
        )
    }

    private func readings(
        vault: StubSecretVault = StubSecretVault()
    ) -> DerivedReadings {
        DerivedReadings(
            reveals: RevealState(vault: vault, requiresAuth: { false }, authenticate: { _ in true })
        )
    }

    private func isEmpty(_ derived: DerivedReadings) -> Bool {
        derived.reveals.plaintext.isEmpty
    }

    // MARK: The lifecycle sites

    @Test func deletingACardTakesItsRevealAndKeepsOthers() async throws {
        let vault = StubSecretVault()
        let secret = clip("•••• 4f2a", vaulted: true)
        let kept = clip("•••• 9b1c", vaulted: true)
        let refSecret = try await vault.store("sk-ant-0000-4f2a", for: secret.id)
        let refKept = try await vault.store("sk-ant-0000-9b1c", for: kept.id)
        let derived = readings(vault: vault)
        derived.reveals.lifetime = .seconds(600)
        derived.reveals.adopt(references: [secret.id: refSecret, kept.id: refKept])

        let model = AppModel(clips: [secret, kept], derived: derived)
        await derived.reveals.reveal(clip: secret)
        await derived.reveals.reveal(clip: kept)
        #expect(derived.reveals.isRevealed(secret.id))
        #expect(derived.reveals.isRevealed(kept.id))

        model.delete(secret.id)

        #expect(derived.reveals.isRevealed(secret.id) == false)
        #expect(derived.reveals.isRevealed(kept.id))
    }

    @Test func wipingClearsDerivedStateAndKeepsVaultSecrets() async throws {
        let vault = StubSecretVault()
        let plain = clip("hello", vaulted: false)
        let secret = clip("•••• 4f2a", vaulted: true)
        let ref = try await vault.store("sk-ant-0000-4f2a", for: secret.id)
        let derived = readings(vault: vault)
        derived.reveals.lifetime = .seconds(600)
        derived.reveals.adopt(references: [secret.id: ref])
        let model = AppModel(clips: [plain, secret], derived: derived)
        await derived.reveals.reveal(clip: secret)
        #expect(derived.reveals.isRevealed(secret.id))

        await model.wipeAllData()

        #expect(model.clips.map(\.id) == [secret.id])
        #expect(isEmpty(derived))
    }
}
