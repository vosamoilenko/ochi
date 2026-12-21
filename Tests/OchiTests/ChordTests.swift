import AppKit
import Carbon.HIToolbox
import Testing

@testable import Ochi

@Suite struct ChordRosterTests {
    private var pairs: [(Chord, Chord)] {
        Chord.allCases.flatMap { a in Chord.allCases.compactMap { b in a == b ? nil : (a, b) } }
    }

    @Test func everyChordHasADistinctDefault() {
        for (a, b) in pairs {
            #expect(a.fallback != b.fallback, "\(a) and \(b) share the default \(a.fallback.displayString)")
        }
    }

    @Test func everyChordHasADistinctCarbonID() {
        for (a, b) in pairs {
            #expect(a.hotkeyID != b.hotkeyID, "\(a) and \(b) share Carbon id \(a.hotkeyID)")
        }
    }

    @Test func carbonIDsAreThePreservedHotkeySlotValues() {
        #expect(Chord.panel.hotkeyID == 1)
        #expect(Chord.pastePlain.hotkeyID == 2)
        #expect(Chord.pasteFile.hotkeyID == 3)
        #expect(Chord.transcribePane.hotkeyID == 6)
    }

    @Test @MainActor func everyChordHasADistinctKeyPath() {
        let keyPaths = Chord.allCases.map(\.keyPath)
        #expect(Set(keyPaths).count == Chord.allCases.count)
    }

    @Test func chordsAreInstalledWorstFallbackFirst() {
        #expect(Set(Chord.installOrder) == Set(Chord.allCases))
        #expect(Chord.installOrder.count == Chord.allCases.count)
        #expect(Chord.installOrder.last == .panel)
    }

    @Test func theRefusalNamesTheChordThatHoldsIt() {
        let expected: [(Chord, HotkeyBinding, String)] = [
            (.panel, .default, "⌥⌘K already opens the panel."),
            (.pastePlain, .pastePlainDefault, "⌥⌘V already pastes the last thing you copied."),
            (
                .pasteFile, .pasteFileDefault,
                "⌃⌥⌘V already pastes the last thing you copied as a file."
            ),
            (.transcribePane, .transcribePaneDefault, "⌥⌘J already opens the transcribe pill.")
        ]
        for (chord, binding, copy) in expected {
            #expect(ChordConflict.ours(chord).message(for: binding) == copy)
        }
    }

    /// `CGEvent` sets an unnamed 0x20000000 bit on synthesised and tapped keystrokes, which a
    /// mask-and-compare would not ignore.
    @Test func recordedModifiersIgnoreUnnamedEventFlags() {
        let flags: NSEvent.ModifierFlags = [
            .command, .option, NSEvent.ModifierFlags(rawValue: 0x2000_0000)
        ]
        #expect(HotkeyBinding.carbonModifiers(from: flags) == UInt32(cmdKey | optionKey))
    }
}

@Suite struct ChordArbitrationTests {
    private final class Stub {
        var asked: [HotkeyBinding] = []
        let answer: Bool
        init(answer: Bool) { self.answer = answer }
        func claim(_ binding: HotkeyBinding) -> Bool {
            asked.append(binding)
            return answer
        }
    }

    private static func noSystemMatch(_: HotkeyBinding) -> String? { nil }

    @Test func everyChordRefusesEveryOtherChordsBinding() {
        let map = ChordMap.defaults
        for a in Chord.allCases {
            for b in Chord.allCases where a != b {
                let conflict = ChordConflict.resolve(
                    b.fallback,
                    for: a,
                    in: map,
                    systemName: Self.noSystemMatch,
                    claim: { _ in true }
                )
                #expect(conflict == .ours(b), "\(a) accepted \(b)'s chord")
            }
        }
    }

    @Test func aChordMayBeReboundToItsOwnBinding() {
        let map = ChordMap.defaults
        for chord in Chord.allCases {
            #expect(map.holder(of: chord.fallback, ignoring: chord) == nil)
            #expect(
                ChordConflict.resolve(
                    chord.fallback,
                    for: chord,
                    in: map,
                    systemName: Self.noSystemMatch,
                    claim: { _ in true }
                ) == nil
            )
        }
    }

    @Test func anInAppConflictNeverReachesTheOS() {
        let stub = Stub(answer: true)
        let conflict = ChordConflict.resolve(
            .pastePlainDefault,
            for: .panel,
            in: .defaults,
            systemName: Self.noSystemMatch,
            claim: stub.claim
        )
        #expect(conflict == .ours(.pastePlain))
        #expect(stub.asked.isEmpty)
    }

    @Test func aRefusalFromTheOSIsReportedAsAnotherApp() {
        let free = HotkeyBinding(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | controlKey))
        let stub = Stub(answer: false)
        let conflict = ChordConflict.resolve(
            free,
            for: .panel,
            in: .defaults,
            systemName: Self.noSystemMatch,
            claim: stub.claim
        )
        #expect(conflict == .unclaimable(nil))
        #expect(conflict?.message(for: free) == "⌃⌘J is already used by another app.")
        #expect(stub.asked == [free])
    }

    @Test func aFreeChordIsAccepted() {
        let free = HotkeyBinding(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | controlKey))
        let stub = Stub(answer: true)
        #expect(
            ChordConflict.resolve(
                free,
                for: .panel,
                in: .defaults,
                systemName: Self.noSystemMatch,
                claim: stub.claim
            ) == nil
        )
        #expect(stub.asked == [free])
    }

    @Test func anAbsentChordReadsAsItsFallback() {
        let map = ChordMap([:])
        for chord in Chord.allCases {
            #expect(map[chord] == chord.fallback)
        }
    }
}

@Suite struct ChordInstallTests {
    private final class Stub {
        var asked: [HotkeyBinding] = []
        private let accepts: (HotkeyBinding) -> Bool
        init(accepting accepts: @escaping (HotkeyBinding) -> Bool = { _ in true }) {
            self.accepts = accepts
        }
        func claim(_ binding: HotkeyBinding) -> Bool {
            asked.append(binding)
            return accepts(binding)
        }
    }

    private static let free = HotkeyBinding(
        keyCode: UInt32(kVK_ANSI_J),
        modifiers: UInt32(cmdKey | controlKey)
    )

    @Test func aFreeSavedChordIsClaimed() {
        let stub = Stub()
        let outcome = Chord.install(
            saved: Self.free,
            fallback: .default,
            taken: [],
            claim: stub.claim
        )
        #expect(outcome == .claimed(Self.free))
        #expect(stub.asked == [Self.free])
    }

    @Test func aSavedChordAnotherAppTookFallsBackToTheDefault() {
        let stub = Stub(accepting: { $0 == .default })
        let outcome = Chord.install(
            saved: Self.free,
            fallback: .default,
            taken: [],
            claim: stub.claim
        )
        #expect(outcome == .fellBack(.default))
        #expect(stub.asked == [Self.free, .default])
    }

    @Test func aSavedChordAnEarlierSlotHoldsIsRefusedWithoutAskingTheOS() {
        let stub = Stub()
        let outcome = Chord.install(
            saved: .pastePlainDefault,
            fallback: .default,
            taken: [.pastePlainDefault],
            claim: stub.claim
        )
        #expect(outcome == .fellBack(.default))
        #expect(!stub.asked.contains(.pastePlainDefault))
        #expect(stub.asked == [.default])
    }

    @Test func whenTheSavedChordIsTheFallbackAndItIsRefusedTheSlotIsUnavailable() {
        let stub = Stub(accepting: { _ in false })
        let outcome = Chord.install(
            saved: .default,
            fallback: .default,
            taken: [],
            claim: stub.claim
        )
        #expect(outcome == .unavailable)
        #expect(stub.asked == [.default])
    }

    @Test func whenTheFallbackIsAlreadyTakenTheSlotIsUnavailable() {
        let stub = Stub()
        let outcome = Chord.install(
            saved: Self.free,
            fallback: .default,
            taken: [Self.free, .default],
            claim: stub.claim
        )
        #expect(outcome == .unavailable)
        #expect(stub.asked.isEmpty)
    }

    private func runInstallOrder(
        saved: ChordMap,
        accepting: @escaping (HotkeyBinding) -> Bool = { _ in true }
    ) -> [Chord: Chord.Outcome] {
        let stub = Stub(accepting: accepting)
        var taken: [HotkeyBinding] = []
        var outcomes: [Chord: Chord.Outcome] = [:]
        for chord in Chord.installOrder {
            let outcome = Chord.install(
                saved: saved[chord],
                fallback: chord.fallback,
                taken: taken,
                claim: stub.claim
            )
            outcomes[chord] = outcome
            switch outcome {
            case let .claimed(binding): taken.append(binding)
            case let .fellBack(binding): taken.append(binding)
            case .unavailable: break
            }
        }
        return outcomes
    }

    @Test func theMigrationCase_thePanelLosesOptionCommandV() {
        var saved = ChordMap.defaults
        saved[.panel] = .pastePlainDefault
        let outcomes = runInstallOrder(saved: saved)
        #expect(outcomes[.pastePlain] == .claimed(.pastePlainDefault))
        #expect(outcomes[.panel] == .fellBack(.default))
    }

    @Test func everyChordEndsUpWithSomethingWhenNothingIsSaved() {
        let outcomes = runInstallOrder(saved: .defaults)
        var claimed: [HotkeyBinding] = []
        for chord in Chord.allCases {
            #expect(outcomes[chord] == .claimed(chord.fallback))
            claimed.append(chord.fallback)
        }
        #expect(Set(claimed.map(\.displayString)).count == Chord.allCases.count)
    }
}

@Suite @MainActor struct HotkeySlotRecoveryTests {
    @Test func failedInitialClaimRecoversWhenConflictClears() {
        var available = false
        var claims: [HotkeyBinding] = []
        let slot = HotkeySlot(claim: { binding in
            claims.append(binding)
            return available
        })

        #expect(!slot.rebind(.default))
        #expect(!slot.isRegistered)

        available = true
        #expect(slot.recover(forceReregister: false))
        #expect(slot.isRegistered)
        #expect(claims == [.default, .default])
    }

    @Test func forceReregisterReclaimsActiveBindingAfterWake() {
        var claims: [HotkeyBinding] = []
        let slot = HotkeySlot(claim: { binding in
            claims.append(binding)
            return true
        })

        #expect(slot.rebind(.default))
        #expect(slot.recover(forceReregister: false))
        #expect(claims.count == 1)

        #expect(slot.recover(forceReregister: true))
        #expect(claims.count == 2)
    }
}
