import Foundation
import Testing

@testable import OchiEyes

/// The colour the face wears, and the only two things that matter about it: it arrives and
/// leaves as a wash rather than as two hard frames, and it goes away on its own.
@Suite("The face's colour") struct EyeTintTests {
    private let palette = EyePalette(eyes: 0xFFFFFF, band: 0x000000)
    private let orange: UInt32 = 0xC5_7C_5D

    private func stepped(
        _ state: EyesState,
        _ dt: TimeInterval,
        events: [EyesEvent] = [],
        random: inout SeededRandom
    ) -> (EyesState, EyesActivity) {
        EyeReducer.step(state, input: EyesInput(dt: dt, events: events), random: &random)
    }

    /// Runs `seconds` at frame rate and hands back the state and every eye colour drawn.
    private func run(
        _ state: EyesState,
        _ seconds: TimeInterval,
        events: [EyesEvent] = []
    ) -> (EyesState, [UInt32]) {
        var random = SeededRandom(seed: 7)
        var next = state
        var pending = events
        var drawn: [UInt32] = []
        var remaining = seconds
        while remaining > 1e-9 {
            let dt = min(1.0 / 60, remaining)
            next = stepped(next, dt, events: pending, random: &random).0
            pending = []
            drawn.append(EyeReducer.render(next, palette: palette).eyeHex)
            remaining -= dt
        }
        return (next, drawn)
    }

    /// The whole ask: three seconds of Claude's orange, then back. Neither end is a cut.
    @Test func aHeldTintArrivesAndLeavesOnItsOwn() {
        let (mid, arriving) = run(EyesState(), 1, events: [.tint(EyeTint(eyes: orange), hold: 3)])
        // The first frame drawn is already a sixtieth of a second into the wash, so it is
        // near white rather than white — which is itself the claim: it did not cut.
        #expect(arriving.first != orange)
        #expect(EyeTint.blend(0xFFFFFF, orange, 0.05) != 0xFFFFFF)
        #expect(mid.tintWeight.value > 0.99)
        #expect(EyeReducer.render(mid, palette: palette).eyeHex == orange)
        // A wash, not a cut: the colour passed through values that are neither end.
        #expect(arriving.contains { $0 != 0xFFFFFF && $0 != orange })

        // Still worn at two and a half seconds in.
        let (held, _) = run(mid, 1.5)
        #expect(EyeReducer.render(held, palette: palette).eyeHex == orange)

        // And gone by five, with the state normalised back rather than left holding a spent
        // colour at zero weight.
        let (after, leaving) = run(held, 3)
        #expect(EyeReducer.render(after, palette: palette).eyeHex == 0xFFFFFF)
        #expect(after.tint == nil)
        #expect(after.tintHold == nil)
        #expect(leaving.contains { $0 != 0xFFFFFF && $0 != orange })
    }

    /// `hold: nil` is a latch, not a default duration — the same split `.wake` has. A face
    /// somebody themed stays themed.
    @Test func aTintWithNoHoldStaysUntilItIsCleared() {
        let (worn, _) = run(EyesState(), 60, events: [.tint(EyeTint(eyes: orange), hold: nil)])
        #expect(EyeReducer.render(worn, palette: palette).eyeHex == orange)

        let (cleared, _) = run(worn, 2, events: [.tint(nil, hold: nil)])
        #expect(EyeReducer.render(cleared, palette: palette).eyeHex == 0xFFFFFF)
        #expect(cleared.tint == nil)
    }

    /// A tint replacing a half-faded one crosses from what is on screen. Restarting from the
    /// preference would make a second agent event flash white on its way to orange.
    @Test func aTintArrivingMidWashDoesNotSnapBackToThePreference() {
        let (half, _) = run(EyesState(), 0.08, events: [.tint(EyeTint(eyes: orange), hold: 3)])
        #expect(half.tintWeight.value > 0)
        #expect(half.tintWeight.value < 0.9)

        let (_, drawn) = run(half, 0.5, events: [.tint(EyeTint(eyes: 0x0D99FF), hold: 3)])
        // Nowhere in the cross does it pass back through the untinted colour.
        #expect(!drawn.dropFirst().contains(0xFFFFFF))
    }

    /// The two surfaces are independent: a caller flashing the eyes must not repaint the wing,
    /// because a bezel that changes colour reads as the hardware glitching.
    @Test func naminTheEyesLeavesTheWingAlone() {
        let (worn, _) = run(EyesState(), 1, events: [.tint(EyeTint(eyes: orange), hold: nil)])
        let render = EyeReducer.render(worn, palette: palette)
        #expect(render.eyeHex == orange)
        #expect(render.bandHex == palette.band)

        let (banded, _) = run(EyesState(), 1, events: [.tint(EyeTint(band: 0x2A1B4D), hold: nil)])
        let other = EyeReducer.render(banded, palette: palette)
        #expect(other.eyeHex == palette.eyes)
        #expect(other.bandHex == 0x2A1B4D)
    }

    /// A colour crossing is motion, even though nothing moves. Played at a parked face's one
    /// frame a second it would be four steps, which is a cut with extra stages.
    @Test func aWashKeepsTheClockRunningAndThenLetsItPark() {
        var random = SeededRandom(seed: 7)
        var state = EyesState()
        var activity: EyesActivity
        (state, activity) = stepped(state, 1.0 / 60,
                                    events: [.tint(EyeTint(eyes: orange), hold: 3)],
                                    random: &random)
        #expect(activity == .running)

        // Once it has arrived and nothing else is moving, the clock is allowed to sleep again —
        // and never past the moment the colour is due to leave.
        var elapsed: TimeInterval = 0
        while elapsed < 1 {
            (state, activity) = stepped(state, 1.0 / 60, random: &random)
            elapsed += 1.0 / 60
        }
        if case .park(let until) = activity {
            #expect(until <= state.tintHold ?? .infinity)
        }
    }

    /// A tint is a colour, and the sleep is an alpha. A tinted sleeping face is orange *and*
    /// dark, because the two are answers to different questions.
    @Test func aTintAndTheSleepAreIndependent() {
        // Composed rather than simulated: what is being held is that `render` reads the two
        // fields independently, and driving a ten-minute idle to get there would be asserting
        // the sleep ladder a second time.
        var state = EyesState()
        state.drowsiness = Spring(value: 1)
        state.tint = EyeTint(eyes: orange)
        state.tintWeight = Spring(value: 1)
        let render = EyeReducer.render(state, sleep: SleepCurve(), palette: palette)
        #expect(render.eyeHex == orange)
        #expect(abs(render.dim - SleepCurve().dimFloor) < 1e-9)
    }

    /// The mix itself. Both ends exact — a blend that landed on 0xFEFEFE at full strength would
    /// be a colour nobody asked for showing on every tinted frame.
    @Test func theBlendHitsBothEndsExactly() {
        #expect(EyeTint.blend(0xFFFFFF, orange, 0) == 0xFFFFFF)
        #expect(EyeTint.blend(0xFFFFFF, orange, 1) == orange)
        #expect(EyeTint.blend(0x000000, 0xFFFFFF, 0.5) == 0x808080)
        // Out of range is clamped, not wrapped: a spring may overshoot and a colour may not.
        #expect(EyeTint.blend(0xFFFFFF, orange, -1) == 0xFFFFFF)
        #expect(EyeTint.blend(0xFFFFFF, orange, 2) == orange)
    }
}
