import CoreGraphics
import Testing

@testable import Ochi

@Suite struct DoubleTapGestureTests {
    private func run(_ inputs: [DoubleTapGesture.Input]) -> [Bool] {
        var state = DoubleTapGesture()
        return inputs.map { input in
            let (next, fired) = state.next(input)
            state = next
            return fired
        }
    }

    private func shift(_ down: Bool, others: Bool = false, at: Double) -> DoubleTapGesture.Input {
        .modifiers(held: down, others: others, at: at)
    }

    @Test func twoQuickTapsFire() {
        let fired = run([shift(true, at: 0), shift(false, at: 0.08), shift(true, at: 0.2), shift(false, at: 0.28)])
        #expect(fired == [false, false, false, true])
    }

    @Test func aSlowSecondTapDoesNotFire() {
        let fired = run([shift(true, at: 0), shift(false, at: 0.08), shift(true, at: 0.6), shift(false, at: 0.68)])
        #expect(!fired.contains(true))
    }

    @Test func aHeldShiftIsNotATap() {
        let fired = run([shift(true, at: 0), shift(false, at: 0.5), shift(true, at: 0.6), shift(false, at: 0.68)])
        #expect(!fired.contains(true))
    }

    @Test func aKeyOrClickBetweenTapsStartsOver() {
        let fired = run([
            shift(true, at: 0), shift(false, at: 0.08), .interruption(), shift(true, at: 0.2), shift(false, at: 0.28),
        ])
        #expect(!fired.contains(true))
    }

    @Test func aKeyOrClickBeforeDoubleTapDoesNotSwallowFirstTap() {
        let fired = run([
            .interruption(),
            shift(true, at: 0.2), shift(false, at: 0.28),
            shift(true, at: 0.4), shift(false, at: 0.48),
        ])
        #expect(fired == [false, false, false, false, true])
    }

    @Test func aCapitalLetterDoesNotCountAsATap() {
        let fired = run([
            shift(true, at: 0), .interruption(), shift(false, at: 0.08), shift(true, at: 0.2), shift(false, at: 0.28),
        ])
        #expect(!fired.contains(true))
    }

    @Test func anotherModifierStartsOver() {
        let fired = run([
            shift(true, at: 0), shift(false, at: 0.08), shift(true, others: true, at: 0.2), shift(false, at: 0.28),
        ])
        #expect(!fired.contains(true))
    }
}

@Suite struct ChordDoubleTapGestureTests {
    private func run(_ inputs: [ChordDoubleTapGesture.Input]) -> [Bool] {
        var state = ChordDoubleTapGesture()
        return inputs.map { input in
            let (next, fired) = state.next(input)
            state = next
            return fired
        }
    }

    private func mods(_ count: Int, others: Bool = false, at: Double) -> ChordDoubleTapGesture.Input {
        .modifiers(heldCount: count, required: 2, others: others, at: at)
    }

    @Test func twoSimultaneousChordTapsFire() {
        let fired = run([
            mods(2, at: 0.0), mods(0, at: 0.08),
            mods(2, at: 0.22), mods(0, at: 0.30),
        ])
        #expect(fired == [false, false, false, true])
    }

    @Test func staggeredPressAndReleaseBothCountAsChordTaps() {
        let fired = run([
            // Tap 1: Ctrl down, Shift joins, Shift lifts, Ctrl lifts
            mods(1, at: 0.00), mods(2, at: 0.02), mods(1, at: 0.08), mods(0, at: 0.10),
            // Tap 2: Shift down, Ctrl joins, Ctrl lifts, Shift lifts
            mods(1, at: 0.24), mods(2, at: 0.26), mods(1, at: 0.32), mods(0, at: 0.34),
        ])
        #expect(fired == [false, false, false, false, false, false, false, true])
    }

    @Test func singleModifierDoubleTapNeverFiresChord() {
        let fired = run([
            mods(1, at: 0.0), mods(0, at: 0.06),
            mods(1, at: 0.18), mods(0, at: 0.24),
        ])
        #expect(!fired.contains(true))
    }

    @Test func keyOrExtraModifierInterruptsChord() {
        let byKey = run([
            mods(1, at: 0.0), mods(2, at: 0.02), .interruption(), mods(0, at: 0.08),
            mods(2, at: 0.20), mods(0, at: 0.26),
        ])
        #expect(!byKey.contains(true))

        let byCommand = run([
            mods(2, at: 0.0), mods(0, at: 0.08),
            mods(2, others: true, at: 0.20), mods(0, at: 0.28),
        ])
        #expect(!byCommand.contains(true))
    }

    @Test func plainClickBeforeChordDoubleTapStillFires() {
        let fired = run([
            .interruption(modifiersHeld: false),
            mods(2, at: 0.20), mods(0, at: 0.28),
            mods(2, at: 0.42), mods(0, at: 0.50),
        ])
        #expect(fired == [false, false, false, false, true])
    }

    @Test func slowSecondChordDoesNotFire() {
        let fired = run([
            mods(2, at: 0.0), mods(0, at: 0.08),
            mods(2, at: 0.70), mods(0, at: 0.78),
        ])
        #expect(!fired.contains(true))
    }
}

@Suite struct ModifierGestureRouterTests {
    @Test func chordDoubleTapDoesNotMisfireSingleModifierGestures() {
        var router = ModifierGestureRouter()
        var fired: [ModifierGestureRouter.Action] = []
        let events: [(CGEventFlags, Double)] = [
            (.maskControl, 0.00),
            ([.maskControl, .maskShift], 0.02),
            (.maskControl, 0.08),
            ([], 0.10),
            (.maskShift, 0.22),
            ([.maskControl, .maskShift], 0.24),
            (.maskShift, 0.30),
            ([], 0.32),
        ]
        for (flags, t) in events {
            fired.append(contentsOf: router.handleFlags(flags, at: t))
        }
        #expect(fired == [.videoRecord])
    }

    @Test func keyDuringCtrlShiftDoesNotCountStaggeredReleaseAsCtrlTap() {
        // Reproduces M1: Ctrl+Shift+Tab -> release Shift -> release Ctrl -> bare Ctrl tap.
        // Neither dictation (Ctrl-Ctrl) nor draw (Shift-Shift) nor videoRecord may fire.
        var router = ModifierGestureRouter()
        var fired: [ModifierGestureRouter.Action] = []
        fired.append(contentsOf: router.handleFlags(.maskControl, at: 0.00))
        fired.append(contentsOf: router.handleFlags([.maskControl, .maskShift], at: 0.02))
        router.handleInterruption() // Tab keyDown
        fired.append(contentsOf: router.handleFlags(.maskControl, at: 0.08))
        fired.append(contentsOf: router.handleFlags([], at: 0.12))
        // Follow with one bare Ctrl tap within 0.4s: must NOT complete a Ctrl-Ctrl double tap.
        fired.append(contentsOf: router.handleFlags(.maskControl, at: 0.22))
        fired.append(contentsOf: router.handleFlags([], at: 0.28))
        #expect(fired.isEmpty)
    }

    @Test func cmdCtrlReleaseDoesNotCountAsCtrlTap() {
        var router = ModifierGestureRouter()
        var fired: [ModifierGestureRouter.Action] = []
        fired.append(contentsOf: router.handleFlags([.maskCommand, .maskControl], at: 0.00))
        fired.append(contentsOf: router.handleFlags(.maskControl, at: 0.05))
        fired.append(contentsOf: router.handleFlags([], at: 0.10))
        fired.append(contentsOf: router.handleFlags(.maskControl, at: 0.20))
        fired.append(contentsOf: router.handleFlags([], at: 0.26))
        #expect(fired.isEmpty)
    }

    @Test func plainTypingOrClickBeforeDoubleTapsStillFiresAllGestures() {
        var router = ModifierGestureRouter()

        router.handleInterruption(flags: [])
        var fired: [ModifierGestureRouter.Action] = []
        fired.append(contentsOf: router.handleFlags(.maskControl, at: 1.00))
        fired.append(contentsOf: router.handleFlags([], at: 1.06))
        fired.append(contentsOf: router.handleFlags(.maskControl, at: 1.18))
        fired.append(contentsOf: router.handleFlags([], at: 1.24))
        #expect(fired == [.dictate])

        router.handleInterruption(flags: [])
        fired = []
        fired.append(contentsOf: router.handleFlags(.maskShift, at: 2.00))
        fired.append(contentsOf: router.handleFlags([], at: 2.06))
        fired.append(contentsOf: router.handleFlags(.maskShift, at: 2.18))
        fired.append(contentsOf: router.handleFlags([], at: 2.24))
        #expect(fired == [.draw])

        router.handleInterruption(flags: [])
        fired = []
        fired.append(contentsOf: router.handleFlags([.maskControl, .maskShift], at: 3.00))
        fired.append(contentsOf: router.handleFlags([], at: 3.06))
        fired.append(contentsOf: router.handleFlags([.maskControl, .maskShift], at: 3.18))
        fired.append(contentsOf: router.handleFlags([], at: 3.24))
        #expect(fired == [.videoRecord])
    }

    @Test func clearFlagsInterruptionHealsMissedModifierRelease() {
        // Simulates a dropped flagsChanged key-up (e.g. during Secure Input) followed by a normal click.
        var router = ModifierGestureRouter()
        _ = router.handleFlags([.maskCommand, .maskControl], at: 0.00)
        // Release event dropped; next user click arrives with empty flags.
        router.handleInterruption(flags: [])
        var fired: [ModifierGestureRouter.Action] = []
        fired.append(contentsOf: router.handleFlags(.maskControl, at: 1.00))
        fired.append(contentsOf: router.handleFlags([], at: 1.06))
        fired.append(contentsOf: router.handleFlags(.maskControl, at: 1.18))
        fired.append(contentsOf: router.handleFlags([], at: 1.24))
        #expect(fired == [.dictate])
    }
}
