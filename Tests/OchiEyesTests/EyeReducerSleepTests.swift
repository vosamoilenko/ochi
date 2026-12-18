import Foundation
import Testing

@testable import OchiEyes

/// Ten simulated minutes of quiet, at whatever step size the claim needs. Every test here is a
/// claim about a face nobody is watching, which is precisely the face that cannot be checked by
/// watching it.
private struct Sleeper {
    var state = EyesState()
    var random = SeededRandom(seed: 11)
    var curve = SleepCurve(drowsyAfter: 120, asleepAfter: 600, dimFloor: 0.18)
    /// Seconds of machine quiet. Advanced by `run` unless a test pins it.
    var idle: TimeInterval = 0
    var activity: EyesActivity = .running
    /// How many times the reducer was stepped. The cost claim, as an integer.
    private(set) var frames = 0

    /// Runs `seconds` of time in steps of `dt`, letting the idle clock run with it. Returns
    /// nothing: everything worth asserting is on `self` afterwards.
    mutating func run(
        _ seconds: TimeInterval,
        dt: TimeInterval = 1,
        events: [EyesEvent] = [],
        idleAdvances: Bool = true
    ) {
        var remaining = seconds
        var pending = events
        while remaining > 1e-9 {
            let step = min(dt, remaining)
            if idleAdvances { idle += step }
            let input = EyesInput(
                dt: step,
                events: pending,
                idle: idle,
                sleep: curve
            )
            pending = []
            (state, activity) = EyeReducer.step(state, input: input, random: &random)
            frames += 1
            remaining -= step
        }
    }

    var dim: Double { EyeReducer.render(state, sleep: curve).dim }
    var openness: Double { EyeReducer.render(state, sleep: curve).left.openness }
}

@Suite("The face going to sleep") struct EyeReducerSleepTests {
    /// The ladder, walked. Nothing about the numbers matters as much as the order: the face is
    /// unchanged until the drowsy mark, on its way down between the marks, and under after.
    @Test func theLadderIsWalkedInOrder() {
        var face = Sleeper()
        face.run(100)
        #expect(face.dim == 1)
        #expect(face.state.drowsiness.value < 0.001)

        face.run(260)  // 360s — squarely between the marks
        #expect(face.state.drowsiness.value > 0.4)
        #expect(face.state.drowsiness.value < 0.6)
        #expect(face.dim < 1)

        face.run(300)  // 660s — past `asleepAfter`
        #expect(face.state.drowsiness.value > EyeReducer.asleepAt)
        #expect(abs(face.dim - face.curve.dimFloor) < 0.02)
    }

    /// Monotone, not merely lower at the end. A dip anywhere in the ramp is a lid that hitched,
    /// and that is the one thing a person half-watching a notch would actually notice.
    @Test func theDimFallsMonotonically() {
        var face = Sleeper()
        var previous = face.dim
        for _ in 0..<600 {
            face.run(1)
            #expect(face.dim <= previous + 1e-9)
            previous = face.dim
        }
        #expect(previous < 0.25)
    }

    /// A sleeping face is *still*. Not "moves a little" — the wander clock has stopped, so no
    /// flight is ever launched, and the microsaccade that keeps an awake face alive has stopped
    /// with it.
    @Test func aSleepingFaceSchedulesNoSaccades() {
        var face = Sleeper()
        face.run(700)
        #expect(face.state.drowsiness.value > EyeReducer.asleepAt)

        let gaze = face.state.gaze
        let tremor = face.state.tremor
        let wander = face.state.wander
        face.run(600)
        #expect(face.state.saccade == nil)
        #expect(face.state.gaze == gaze)
        #expect(face.state.tremor == tremor)
        // The clock did not merely fail to fire — it did not run at all.
        #expect(face.state.wander == wander)
    }

    /// The startle. One touch of the trackpad and the lids are most of the way back inside four
    /// hundred milliseconds, which is the difference between a face that woke and a face that
    /// was replaced with a picture of an awake one.
    @Test func oneKeystrokeOpensTheLids() {
        var face = Sleeper()
        face.run(700)
        let asleep = face.openness

        face.idle = 0
        face.run(0.4, dt: 1.0 / 60, idleAdvances: false)
        #expect(face.openness > asleep + 0.5)
        #expect(face.state.drowsiness.value < 0.25)
        // And it is genuinely running while it does it — a wake that parked would arrive as a
        // cut rather than a lift.
        #expect(face.activity == .running)
    }

    /// The latch. An hour of quiet with something waiting, and the lids never so much as waver.
    @Test func aLatchedWakeHoldsThroughAnHourOfQuiet() {
        var face = Sleeper()
        face.run(1, events: [.wake(hold: nil)])
        face.run(3600)
        #expect(face.state.vigil)
        #expect(face.state.drowsiness.value < 0.001)
        #expect(face.dim == 1)
        #expect(face.openness > 0.9)
    }

    /// And it is a latch, not a long timer: `.rest` is the only thing that ends it, and once it
    /// has, the face goes under on the machine's own schedule.
    @Test func restLetsThemCloseAgain() {
        var face = Sleeper()
        face.run(1, events: [.wake(hold: nil)])
        face.run(1800)
        #expect(face.dim == 1)

        face.run(1, events: [.rest])
        #expect(!face.state.vigil)
        face.run(600)
        #expect(face.state.drowsiness.value > EyeReducer.asleepAt)
    }

    /// A poke at a sleeping face opens it, is seen, and lets it close again — no `.rest` needed,
    /// because a moment is not a condition and should not have to be cancelled.
    @Test func anEmoteWakesTheFaceAndThenLetsItGoBackUnder() {
        var face = Sleeper()
        face.run(700)
        #expect(face.state.drowsiness.value > EyeReducer.asleepAt)

        face.run(2, dt: 1.0 / 60, events: [.emote(.happy, intensity: 1, hold: 1.2)])
        #expect(face.openness > 0.6)
        #expect(face.state.vigilCountdown != nil)
        // No latch. The grant expires on its own.
        #expect(!face.state.vigil)

        face.run(600)
        #expect(face.state.vigilCountdown == nil)
        #expect(face.state.drowsiness.value > EyeReducer.asleepAt)
    }

    /// The breath is the only motion a sleeping face has, and it must not lift a lid. A breath
    /// that opened the eyes a fraction every ten seconds would be a face that keeps waking up.
    @Test func theBreathNeverOpensTheLids() {
        var face = Sleeper()
        face.run(700)
        var highest = 0.0
        var lowest = 2.0
        for _ in 0..<200 {
            face.run(1)
            highest = max(highest, face.openness)
            lowest = min(lowest, face.state.squash.value)
        }
        // The lids stay at the floor throughout.
        #expect(abs(highest - EyeReducer.opennessFloor) < 1e-6)
        // And the squash actually moved, so the stillness above is not the breath being dead.
        #expect(lowest < 0.999)
    }

    /// The cost claim, as an integer rather than as an observation. A sleeping face wakes once a
    /// second, so ten minutes of it is under seven hundred frames — the ceiling the idle budget
    /// (`docs/plans/2026-08-04_idle-and-capture-cost.md`) is written against.
    @Test func aSleepingFaceCostsOneFrameASecond() {
        // Driven by the parks the reducer asks for, which is what the clock actually does.
        var state = EyesState()
        var random = SeededRandom(seed: 5)
        let curve = SleepCurve()
        var clock: TimeInterval = 0
        var frames = 0
        var pending: TimeInterval = 0

        // Ten minutes to get under, then ten minutes of being under. Only the second half is
        // counted: the first is the ramp, and the ramp is not the claim.
        while clock < 1800 {
            let dt = max(pending, 1.0 / 60)
            let input = EyesInput(dt: dt, idle: clock + dt, sleep: curve)
            let activity: EyesActivity
            (state, activity) = EyeReducer.step(state, input: input, random: &random)
            clock += dt
            if clock > 1200 { frames += 1 }
            pending = switch activity {
            case .running: 0
            case .park(let until): until
            }
        }
        #expect(state.drowsiness.value > EyeReducer.asleepAt)
        // Ten minutes at one wake a second, plus the handful of frames the slow blinks still
        // cost. Nowhere near the 36,000 a running display link would be.
        #expect(frames < 700)
    }

    /// The existing long-step invariant, extended across the boundary the sleep adds.
    ///
    /// **The gaze is deliberately not pinned here.** Awake, the fidget pace is exactly 1 and
    /// the old invariant holds to the last bit — `EyeReducerLongStepTests` is where that is
    /// asserted. Mid-ramp the pace is read off a spring, so a wander interval drawn at a
    /// chunk boundary can land a hair either side of the next one and take a different random
    /// draw with it. That is a different-but-equally-valid place to be looking, not a face
    /// that teleported, and pinning it would be pinning the chunking rather than the face. The
    /// ramp is also the one stretch where nothing short-steps: the clock is parked to a second.
    @Test func oneLongStepMatchesManyShortOnesAcrossTheSleepBoundary() {
        func run(_ dt: TimeInterval) -> Sleeper {
            var face = Sleeper()
            face.random = SeededRandom(seed: 3)
            face.run(700, dt: dt)
            return face
        }
        let long = run(1)
        let short = run(0.01)
        #expect(abs(long.state.elapsed - short.state.elapsed) < 1e-6)
        #expect(abs(long.state.drowsiness.value - short.state.drowsiness.value) < 1e-3)
        #expect(abs(long.state.lid.value - short.state.lid.value) < 1e-3)
        #expect(abs(long.dim - short.dim) < 1e-3)
        // Both are genuinely under, which is the claim the tolerances above are about.
        #expect(long.state.drowsiness.value > EyeReducer.asleepAt)
        #expect(short.state.drowsiness.value > EyeReducer.asleepAt)
    }

    /// The switch is the model's, not the reducer's: a face told the machine was touched a
    /// moment ago never gets drowsy, whatever the curve says.
    @Test func aPinnedIdleNeverGetsDrowsy() {
        var face = Sleeper()
        face.run(3600, idleAdvances: false)
        #expect(face.state.drowsiness.value == 0)
        #expect(face.dim == 1)
    }

    /// The curve refuses to invert. Two sliders share one ramp, and a gap of zero is a division
    /// by zero dressed as a preference.
    @Test func theCurveKeepsAsleepAfterDrowsy() {
        let inverted = SleepCurve(drowsyAfter: 600, asleepAfter: 60)
        #expect(inverted.asleepAfter > inverted.drowsyAfter)
        #expect(inverted.drowsiness(atIdle: 0) == 0)
        #expect(inverted.drowsiness(atIdle: 10_000) == 1)
    }

    /// A blink countdown frozen at a sliver while the face is under. The blink clock does not
    /// tick past `asleepAt`, so a reducer that still stopped on it took a million 1µs slices
    /// per step and told the clock to wake every frame — a sleeping face pinning a core on the
    /// main actor.
    @Test func aFrozenBlinkCountdownDoesNotSpinASleepingFace() {
        var face = Sleeper()
        face.run(900)
        #expect(face.state.drowsiness.value > EyeReducer.asleepAt)

        face.state.blink.phase = nil
        face.state.blink.isPostponed = false
        face.state.blink.countdown = 1e-7
        let started = ContinuousClock.now
        face.run(1)
        #expect(ContinuousClock.now - started < .milliseconds(250))
        guard case .park(let until) = face.activity else {
            Issue.record("a sleeping face asked to run")
            return
        }
        #expect(until >= 0.5)
    }

    /// A wake from system sleep hands the reducer the whole absence as one `dt`. The idle clock
    /// already carries it, so the step must stay a couple of parks long, not an hour of frames.
    @Test func anHourLongStepIsCapped() {
        var face = Sleeper()
        let started = ContinuousClock.now
        face.run(3600, dt: 3600)
        #expect(ContinuousClock.now - started < .milliseconds(250))
        #expect(face.state.elapsed <= 3.0 + 1e-6)
    }
}
