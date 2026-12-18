import Carbon.HIToolbox
import Testing

@testable import Ochi

@Suite struct ChordConflictTests {
    static let pastePlain = HotkeyBinding.pastePlainDefault

    /// Functions rather than stored closures: a closure is not `Sendable`, so a `static let` one is
    /// a strict-concurrency error.
    static func refuses(_: HotkeyBinding) -> Bool { false }
    static func grants(_: HotkeyBinding) -> Bool { true }
    static func noSystemMatch(_: HotkeyBinding) -> String? { nil }

    // MARK: - Order

    @Test func anInternalClashWinsOverASystemClash() {
        let conflict = ChordConflict.resolve(
            Self.pastePlain,
            for: .translate,
            in: .defaults,
            systemName: { _ in "Spotlight search" },
            claim: Self.refuses
        )
        #expect(conflict == .ours(.pastePlain))
    }

    @Test func aCaptureChordWinsOverASystemClash() {
        let conflict = ChordConflict.resolve(
            unclaimedChord,
            for: .translate,
            in: .defaults,
            captureClaim: { _ in "takes a screenshot" },
            systemName: { _ in "Spotlight search" },
            claim: Self.grants
        )
        #expect(conflict == .capture("takes a screenshot"))
    }

    @Test func aSystemClashWinsOverRegistrationFailure() {
        let conflict = ChordConflict.resolve(
            unclaimedChord,
            for: .translate,
            in: .defaults,
            systemName: { _ in "Spotlight search" },
            claim: Self.refuses
        )
        #expect(conflict == .system("Spotlight search"))
    }

    @Test func registrationFailureIsTheLastWordWhenNoOneAboveItAnswers() {
        let conflict = ChordConflict.resolve(
            unclaimedChord,
            for: .translate,
            in: .defaults,
            systemName: Self.noSystemMatch,
            claim: Self.refuses
        )
        #expect(conflict == .unclaimable(nil))
    }

    @Test func aFreeChordIsNoConflictAtAll() {
        let conflict = ChordConflict.resolve(
            unclaimedChord,
            for: .translate,
            in: .defaults,
            systemName: Self.noSystemMatch,
            claim: Self.grants
        )
        #expect(conflict == nil)
    }

    @Test func aRowMayRerecordTheChordItAlreadyHolds() {
        let conflict = ChordConflict.resolve(
            Self.pastePlain,
            for: .pastePlain,
            in: .defaults,
            systemName: Self.noSystemMatch,
            claim: Self.grants
        )
        #expect(conflict == nil)
    }

    @Test func aDisabledSystemEntryIsAllowedAndSilent() {
        let spotlight = HotkeyBinding(
            keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey), label: "space"
        )
        let disabled: [String: Any] = [
            "64": [
                "enabled": false,
                "value": ["parameters": [65535, 49, 1_048_576]] as [String: Any]
            ] as [String: Any]
        ]
        let conflict = ChordConflict.resolve(
            spotlight,
            for: .translate,
            in: .defaults,
            systemName: { SystemHotkeys.decode(disabled, matching: $0) },
            claim: Self.grants
        )
        #expect(conflict == nil)
    }

    // MARK: - Copy

    @Test func unclaimableWithoutANameReadsExactlyAsItShipped() {
        #expect(
            ChordConflict.unclaimable(nil).message(for: Self.pastePlain)
                == "⌥⌘V is already used by another app."
        )
    }

    @Test func unclaimableWithANameNamesTheApp() {
        #expect(
            ChordConflict.unclaimable("Notes").message(for: Self.pastePlain)
                == "⌥⌘V is already used by Notes."
        )
    }

    @Test func ourOwnClashSaysWhatItWouldHaveBroken() {
        #expect(
            ChordConflict.ours(.pastePlain).message(for: Self.pastePlain)
                == "⌥⌘V already pastes the last thing you copied."
        )
    }

    @Test func aSystemClashNamesTheSystemShortcut() {
        let spotlight = HotkeyBinding(
            keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey), label: "space"
        )
        #expect(
            ChordConflict.system("Spotlight search").message(for: spotlight)
                == "⌘Space is already used by Spotlight search."
        )
    }

    // MARK: - Tier 4 refines, never decides

    @Test func aSuccessfulScanChangesTheTextAndNotTheVerdict() {
        let refusal = ChordRefusal(binding: Self.pastePlain, conflict: .unclaimable(nil))
        let named = refusal.naming("Notes")

        #expect(named.conflict == .unclaimable("Notes"))
        #expect(named.message == "⌥⌘V is already used by Notes.")
        #expect(named.binding == refusal.binding)
        if case .unclaimable = named.conflict {} else {
            Issue.record("tier 4 changed the verdict")
        }
    }

    @Test func anEmptyOrMissingScanLeavesTheRefusalExactlyAsItWas() {
        let refusal = ChordRefusal(binding: Self.pastePlain, conflict: .unclaimable(nil))
        #expect(refusal.naming(nil) == refusal)
        #expect(refusal.naming("") == refusal)
    }

    @Test func aScanCannotOverwriteATierThatAlreadyKnowsTheHolder() {
        let ours = ChordRefusal(binding: Self.pastePlain, conflict: .ours(.pastePlain))
        #expect(ours.naming("Notes") == ours)

        let system = ChordRefusal(binding: Self.pastePlain, conflict: .system("Spotlight search"))
        #expect(system.naming("Notes") == system)
    }

    // MARK: - Fixtures

    private var unclaimedChord: HotkeyBinding {
        HotkeyBinding(
            keyCode: UInt32(kVK_F9), modifiers: UInt32(cmdKey | shiftKey), label: nil
        )
    }
}
