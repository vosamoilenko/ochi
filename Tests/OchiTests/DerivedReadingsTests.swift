import Foundation
import Testing

@testable import Ochi

/// Each case builds its own set rather than `DerivedReadings.shared`, because the suite runs
/// concurrently in one process.
@MainActor
@Suite("Derived readings, through the model")
struct DerivedReadingsTests {
    private let de = LanguagePair(source: "de", target: "en")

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
            translations: TranslationService(),
            reveals: RevealState(vault: vault, requiresAuth: { false }, authenticate: { _ in true })
        )
    }

    private func fill(_ derived: DerivedReadings, _ clip: Clip) {
        derived.translations.record(
            language: Locale.Language(identifier: "de"), clip: clip.id, stamp: clip.textStamp
        )
        derived.translations.record(
            .done("the car is outside"), clip: clip.id, pair: de, stamp: clip.textStamp
        )
    }

    private func isEmpty(_ derived: DerivedReadings) -> Bool {
        derived.translations.translations.isEmpty
            && derived.translations.detected.isEmpty
            && derived.reveals.plaintext.isEmpty
    }

    private func wait(
        upTo limit: Duration = .milliseconds(4000),
        for condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    // MARK: The lifecycle sites

    @Test func aMergedEditPrunesTheFoldedRow() async throws {
        let store = try ClipStore.inMemory(vault: StubSecretVault())
        try await store.upsert(.text("alpha"), source: "test")
        try await store.upsert(.text("beta"), source: "test")

        let derived = readings()
        let model = AppModel(store: store, derived: derived)
        await model.refresh()
        let alpha = try #require(model.clips.first { $0.text == "alpha" })
        let beta = try #require(model.clips.first { $0.text == "beta" })
        fill(derived, alpha)
        fill(derived, beta)

        model.commitEdit(alpha.id, text: "beta")

        #expect(await wait { model.clips.count == 1 })
        #expect(derived.translations.translations.count == 1)
        #expect(derived.translations.detected.count == 1)
        #expect(model.clips.first?.id == alpha.id)
        #expect(derived.translations.state(clip: beta.id, pair: de, stamp: beta.textStamp) == nil)
    }

    @Test func deletingACardTakesItsRevealAndItsOtherReadings() async throws {
        let vault = StubSecretVault()
        let secret = clip("•••• 4f2a", vaulted: true)
        let reference = try await vault.store("sk-ant-0000-4f2a", for: secret.id)
        let derived = readings(vault: vault)
        derived.reveals.lifetime = .seconds(600)
        derived.reveals.adopt(references: [secret.id: reference])

        let kept = clip("Der Wagen steht draußen")
        let model = AppModel(clips: [secret, kept], derived: derived)
        fill(derived, secret)
        fill(derived, kept)
        await derived.reveals.reveal(clip: secret)
        #expect(derived.reveals.isRevealed(secret.id))

        model.delete(secret.id)

        #expect(derived.reveals.isRevealed(secret.id) == false)
        #expect(derived.translations.state(clip: secret.id, pair: de, stamp: secret.textStamp) == nil)
        #expect(derived.translations.state(clip: kept.id, pair: de, stamp: kept.textStamp) != nil)
    }

    @Test func wipingLeavesNothingBehind() async {
        let target = clip("Der Wagen steht draußen")
        let derived = readings()
        let model = AppModel(clips: [target], derived: derived)
        fill(derived, target)

        await model.wipeAllData()

        #expect(model.clips.isEmpty)
        #expect(isEmpty(derived))
    }

    // MARK: The stamp

    @Test func editingAClipDropsItsTranslationAndItsDetectedLanguage() async {
        let before = clip("Der Wagen steht draußen")
        let derived = readings()
        let model = AppModel(clips: [before], derived: derived)
        fill(derived, before)
        #expect(derived.translations.language(for: before)?.languageCode?.identifier == "de")

        model.commitEdit(before.id, text: "Die Katze schläft auf dem Sofa")
        let after = model.clips[0]

        #expect(derived.translations.state(clip: after.id, pair: de, stamp: after.textStamp) == nil)
        #expect(derived.translations.language(for: after) == nil)
        #expect(derived.translations.hasDetected(after) == false)
        #expect(model.translation(for: after)?.text == nil)
    }

    @Test func restoringTheOldTextRevalidatesBothReadings() async {
        let original = clip("Der Wagen steht draußen")
        let derived = readings()
        let model = AppModel(clips: [original], derived: derived)
        fill(derived, original)

        model.commitEdit(original.id, text: "Die Katze schläft auf dem Sofa")
        model.commitEdit(original.id, text: "Der Wagen steht draußen")
        let restored = model.clips[0]

        #expect(
            derived.translations.state(clip: restored.id, pair: de, stamp: restored.textStamp)
                == .done("the car is outside")
        )
        #expect(derived.translations.language(for: restored)?.languageCode?.identifier == "de")
    }

    @Test func anEditDoesNotGrowTheStore() async {
        let before = clip("Der Wagen steht draußen")
        let derived = readings()
        let model = AppModel(clips: [before], derived: derived)
        fill(derived, before)
        let baseline = derived.translations.translations.count

        model.commitEdit(before.id, text: "Die Katze schläft auf dem Sofa")
        let after = model.clips[0]
        fill(derived, after)

        #expect(derived.translations.translations.count == baseline)
        #expect(derived.translations.detected.count == 1)
    }
}
