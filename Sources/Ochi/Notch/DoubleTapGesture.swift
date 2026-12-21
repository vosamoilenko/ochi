import CoreGraphics
import Foundation

/// One modifier tapped on its own `taps` times in a row, which `RegisterEventHotKey` cannot register: Carbon
/// hotkeys need a non-modifier key. Any key, click or other modifier in between starts over, so capitals,
/// shift-clicks and control-clicks never fire it.
struct DoubleTapGesture: Equatable, Sendable {
    static let taps = 2
    static let window: TimeInterval = 0.4
    static let longestTap: TimeInterval = 0.25

    enum Input: Equatable, Sendable {
        case modifiers(held: Bool, others: Bool, at: TimeInterval)
        /// `modifiersHeld == nil` falls back to this gesture's tracked held state; live callers pass `event.flags`.
        case interruption(modifiersHeld: Bool? = nil)
    }

    private var pressedAt: TimeInterval?
    private var count = 0
    private var lastTap: TimeInterval?
    /// A press only starts from a clean all-up state so releasing a multi-modifier chord (e.g. `⌃⇧` → `⇧` up)
    /// can never register the remaining modifier as a fresh tap.
    private var awaitsClear = false

    func next(_ input: Input) -> (state: DoubleTapGesture, fired: Bool) {
        guard case let .modifiers(held, others, at) = input else {
            if case let .interruption(modifiersHeld) = input {
                let needsClear = modifiersHeld ?? (pressedAt != nil || awaitsClear)
                return (DoubleTapGesture(awaitsClear: needsClear), false)
            }
            return (DoubleTapGesture(), false)
        }
        if others {
            return (DoubleTapGesture(awaitsClear: true), false)
        }
        if awaitsClear {
            if !held {
                return (DoubleTapGesture(awaitsClear: false), false)
            }
            return (self, false)
        }
        if held {
            guard pressedAt == nil else { return (self, false) }
            let continues = lastTap.map { at - $0 <= Self.window } ?? false
            return (DoubleTapGesture(pressedAt: at, count: continues ? count : 0, lastTap: lastTap), false)
        }
        guard let pressedAt, at - pressedAt <= Self.longestTap else { return (DoubleTapGesture(), false) }
        if count + 1 == Self.taps { return (DoubleTapGesture(), true) }
        return (DoubleTapGesture(count: count + 1, lastTap: at), false)
    }
}

/// Two modifiers pressed together as a chord (e.g. `⌃⇧`) and tapped twice in a row.
/// Handles staggered press (`⌃` then `⇧`) and staggered release (`⇧` then `⌃`) cleanly: a tap
/// only counts once all `required` modifiers have been held simultaneously and then all released
/// back to zero within `longestTap`, with no other modifiers, keys, or mouse clicks in between.
struct ChordDoubleTapGesture: Equatable, Sendable {
    static let taps = 2
    static let window: TimeInterval = 0.45
    static let longestTap: TimeInterval = 0.30

    enum Input: Equatable, Sendable {
        case modifiers(heldCount: Int, required: Int, others: Bool, at: TimeInterval)
        /// `modifiersHeld == nil` falls back to this gesture's tracked held state; live callers pass `event.flags`.
        case interruption(modifiersHeld: Bool? = nil)
    }

    private var pressedAt: TimeInterval?
    private var reachedChord = false
    private var count = 0
    private var lastTap: TimeInterval?
    private var awaitsClear = false

    func next(_ input: Input) -> (state: ChordDoubleTapGesture, fired: Bool) {
        guard case let .modifiers(heldCount, required, others, at) = input else {
            if case let .interruption(modifiersHeld) = input {
                let needsClear = modifiersHeld ?? (pressedAt != nil || awaitsClear)
                return (ChordDoubleTapGesture(awaitsClear: needsClear), false)
            }
            return (ChordDoubleTapGesture(), false)
        }
        if others {
            return (ChordDoubleTapGesture(awaitsClear: true), false)
        }
        if awaitsClear {
            if heldCount == 0 {
                return (ChordDoubleTapGesture(awaitsClear: false), false)
            }
            return (self, false)
        }
        if heldCount >= required {
            let start = pressedAt ?? at
            let continues = lastTap.map { start - $0 <= Self.window } ?? false
            let activeCount = pressedAt != nil ? count : (continues ? count : 0)
            return (
                ChordDoubleTapGesture(
                    pressedAt: start,
                    reachedChord: true,
                    count: activeCount,
                    lastTap: lastTap
                ),
                false
            )
        }
        if heldCount > 0 {
            if reachedChord {
                // Staggered release: waiting for the second modifier to lift.
                return (self, false)
            }
            // Staggered press: first modifier is down, waiting for the rest of the chord.
            let start = pressedAt ?? at
            let continues = lastTap.map { start - $0 <= Self.window } ?? false
            let activeCount = pressedAt != nil ? count : (continues ? count : 0)
            return (
                ChordDoubleTapGesture(
                    pressedAt: start,
                    reachedChord: false,
                    count: activeCount,
                    lastTap: lastTap
                ),
                false
            )
        }
        // All target modifiers are now up.
        guard reachedChord, let pressedAt, at - pressedAt <= Self.longestTap else {
            return (ChordDoubleTapGesture(), false)
        }
        if count + 1 == Self.taps { return (ChordDoubleTapGesture(), true) }
        return (ChordDoubleTapGesture(count: count + 1, lastTap: at), false)
    }
}

/// Pure coordinator for Ochi's three modifier-only gestures (`⌃⌃`, `⇧⇧`, and `(⌃⇧) × 2`),
/// isolated from CGEventTap so staggered presses, interruptions, and chord releases are unit-tested.
struct ModifierGestureRouter: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case dictate
        case draw
        case videoRecord
    }

    private var dictate = DoubleTapGesture()
    private var draw = DoubleTapGesture()
    private var videoRecord = ChordDoubleTapGesture()

    mutating func reset() {
        dictate = DoubleTapGesture()
        draw = DoubleTapGesture()
        videoRecord = ChordDoubleTapGesture()
    }

    mutating func handleInterruption(flags: CGEventFlags? = nil) {
        let dictateHeld = flags.map { $0.contains(.maskControl) }
        let drawHeld = flags.map { $0.contains(.maskShift) }
        let videoHeld = flags.map { $0.contains(.maskControl) || $0.contains(.maskShift) }
        dictate = dictate.next(.interruption(modifiersHeld: dictateHeld)).state
        draw = draw.next(.interruption(modifiersHeld: drawHeld)).state
        videoRecord = videoRecord.next(.interruption(modifiersHeld: videoHeld)).state
    }

    mutating func handleFlags(_ flags: CGEventFlags, at now: TimeInterval) -> [Action] {
        let hasCtrl = flags.contains(.maskControl)
        let hasShift = flags.contains(.maskShift)
        let hasOtherMods = !flags.isDisjoint(with: [.maskCommand, .maskAlternate, .maskSecondaryFn])
        let heldCount = (hasCtrl ? 1 : 0) + (hasShift ? 1 : 0)

        var actions: [Action] = []

        let (nextVideo, videoFired) = videoRecord.next(
            .modifiers(heldCount: heldCount, required: 2, others: hasOtherMods, at: now)
        )
        videoRecord = nextVideo
        if videoFired { actions.append(.videoRecord) }

        let (nextDictate, dictateFired) = dictate.next(
            .modifiers(held: hasCtrl, others: hasShift || hasOtherMods, at: now)
        )
        dictate = nextDictate
        if dictateFired { actions.append(.dictate) }

        let (nextDraw, drawFired) = draw.next(
            .modifiers(held: hasShift, others: hasCtrl || hasOtherMods, at: now)
        )
        draw = nextDraw
        if drawFired { actions.append(.draw) }

        return actions
    }
}
