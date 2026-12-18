import Foundation
import Testing

@testable import OchiEyes

private func stepped(
    _ state: EyesState,
    _ dt: TimeInterval,
    events: [EyesEvent] = [],
    liveliness: Double = 0.6,
    reduceMotion: Bool = false,
    gazeOverdrive: Double = 0,
    freezeOnInterrupt: Bool = true,
    random: inout SeededRandom
) -> (EyesState, EyesActivity) {
    EyeReducer.step(
        state,
        input: EyesInput(
            dt: dt,
            events: events,
            liveliness: liveliness,
            reduceMotion: reduceMotion,
            gazeOverdrive: gazeOverdrive,
            freezeOnInterrupt: freezeOnInterrupt
        ),
        random: &random
    )
}

/// The same state with its neck already arrived. The head is a spring — it lags the gaze by
/// design — so a state assembled by hand or stepped with `headTurn` at its default has a head
/// that has not moved at all, and every steady-state claim below would read as zero.
private func neckArrived(
    _ state: EyesState,
    turn: Double,
    tuning: HeadPose.Tuning = HeadPose.defaults
) -> EyesState {
    var settled = state
    let share = HeadPose.share(gaze: state.gaze.clamped, turn: turn, tuning: tuning)
    settled.headX = Spring(value: share.x)
    settled.headY = Spring(value: share.y)
    return settled
}

/// Everything a long step could quietly get wrong. The clock parks the face for up to a second at
/// a time, so every countdown in the reducer meets a `dt` sixty times the one it was written for,
/// and the only difference the user may notice is that fewer frames were drawn.
@Suite struct EyeReducerLongStepTests {
    /// One second in one step against one second in a hundred. Same schedule, same springs, same
    /// place — a face that woke up and teleported is the bug this rules out.
    @Test func oneLongStepMatchesManyShortOnes() {
        func run(_ steps: [TimeInterval]) -> EyesState {
            var random = SeededRandom(seed: 3)
            var state = EyesState()
            for dt in steps {
                state = stepped(state, dt, random: &random).0
            }
            return state
        }
        let long = run(Array(repeating: 1.0, count: 10))
        let short = run(Array(repeating: 0.01, count: 1000))

        // Tight on purpose. Everything scheduled lands on the same boundary either way, so the
        // only slack left is the integrator's own floor and the springs' arithmetic — anything
        // larger here means a countdown was decremented by a step's worth of the wrong thing.
        #expect(abs(long.elapsed - short.elapsed) < 1e-9)
        #expect(abs(long.gaze.x - short.gaze.x) < 1e-9)
        #expect(abs(long.gaze.y - short.gaze.y) < 1e-9)
        #expect(abs(long.tremor.x - short.tremor.x) < 1e-5)
        #expect(abs(long.tremor.y - short.tremor.y) < 1e-5)
        #expect(abs(long.blink.countdown - short.blink.countdown) < 1e-5)
        #expect(abs(long.blink.sinceLast - short.blink.sinceLast) < 1e-5)
        #expect(abs(long.wander - short.wander) < 1e-9)
        #expect(abs(long.tremorCountdown - short.tremorCountdown) < 1e-5)
        #expect(abs(long.lid.value - short.lid.value) < 1e-9)
        #expect(abs(long.squash.value - short.squash.value) < 1e-4)
    }

    /// A blink due 300ms into a one-second step has to be played, not swallowed: the state comes
    /// out the far side with the closure finished and the next one already scheduled.
    @Test func aLongStepPlaysTheBlinkInsideIt() {
        var random = SeededRandom(seed: 9)
        let state = EyesState(blink: BlinkState(countdown: 0.3))
        let (next, _) = stepped(state, 1.0, random: &random)
        #expect(next.blink.phase == nil, "the closure should have finished inside the step")
        #expect(next.blink.countdown > 0, "the next blink has to be scheduled")
        #expect(next.blink.sinceLast > 0.5, "and this one has to have actually happened")
        #expect(next.blink.sinceLast < 0.6)
    }

    /// A whole saccade inside one step lands exactly on its target rather than partway.
    @Test func aLongStepLandsTheSaccadeItStarted() {
        var random = SeededRandom(seed: 10)
        var state = EyesState()
        state = stepped(state, 1.0 / 60, events: [.look(GazePoint(x: 0.6, y: -0.2))], liveliness: 0, random: &random).0
        #expect(state.saccade != nil)
        state = stepped(state, 1.0, liveliness: 0, random: &random).0
        #expect(state.saccade == nil)
        #expect(abs(state.gaze.x - 0.6) < 1e-9)
        #expect(abs(state.gaze.y + 0.2) < 1e-9)
    }
}

/// The idle-cost rule. `docs/plans/2026-08-04_idle-and-capture-cost.md` is the reason these exist:
/// the face is at rest for almost its whole life, and a display link left running for it costs the
/// same as one drawing a saccade.
@Suite struct EyeReducerParkingTests {
    @Test func anUntouchedFaceParks() {
        var random = SeededRandom(seed: 12)
        let (_, activity) = stepped(EyesState(), 1.0 / 60, random: &random)
        guard case let .park(until) = activity else {
            #expect(Bool(false), "a resting face must park, got \(activity)")
            return
        }
        #expect(until > 0)
        #expect(until <= 1.5)
    }

    @Test func anEmoteMakesTheNextStepRun() {
        var random = SeededRandom(seed: 13)
        let (_, activity) = stepped(
            EyesState(),
            1.0 / 60,
            events: [.emote(.happy, intensity: 1, hold: nil)],
            random: &random
        )
        #expect(activity == .running)
    }

    /// And it goes back to sleep afterwards. A mood that leaves the clock awake is an idle cost
    /// with a smile on it.
    @Test func theFaceParksAgainOnceTheMoodHasDecayed() {
        var random = SeededRandom(seed: 14)
        var state = EyesState()
        state = stepped(state, 1.0 / 60, events: [.emote(.surprised, intensity: 1, hold: nil)], liveliness: 0, random: &random).0
        var parked: TimeInterval?
        for _ in 0..<600 {
            let (next, activity) = stepped(state, 1.0 / 60, liveliness: 0, random: &random)
            state = next
            // A face parked mid-hold is fine and expected — it is asleep waiting for the hold to
            // expire. What matters is that the mood having gone does not leave the clock awake.
            if case let .park(until) = activity, state.emotion == .neutral {
                parked = until
                break
            }
        }
        #expect(parked != nil, "the face never went back to sleep")
        #expect((parked ?? 0) > 0)
        #expect(state.emotion == .neutral)
    }

    /// A blink in progress is the one thing that must never be parked through.
    @Test func aBlinkKeepsTheClockRunning() {
        var random = SeededRandom(seed: 15)
        let (state, activity) = stepped(EyesState(), 1.0 / 60, events: [.blinkNow], random: &random)
        #expect(state.blink.phase != nil)
        #expect(activity == .running)
    }

    /// Park intervals are what the clock sleeps on, so one of them being zero is a spin.
    @Test func everyParkIntervalIsPositive() {
        var random = SeededRandom(seed: 16)
        var state = EyesState()
        for _ in 0..<20000 {
            let (next, activity) = stepped(state, 1.0 / 60, random: &random)
            state = next
            if case let .park(until) = activity {
                #expect(until >= 1.0 / 60)
            }
        }
    }
}

@Suite struct EyeReducerEventTests {
    /// The pointer is followed wherever it is, at whatever speed. There used to be two gates here
    /// — near enough, or fast enough — and what they produced was a face that tracked the pointer
    /// inside a small box around the cutout and stared past it everywhere else.
    @Test func anyPointerIsFollowedWhateverItsDistanceOrSpeed() {
        var random = SeededRandom(seed: 17)
        let rest = EyesState()
        for sample in [
            GazePoint(x: 0.95, y: 0.1),
            GazePoint(x: -1, y: -1),
            GazePoint(x: 0.2, y: 0.1)
        ] {
            for speed in [0.0, 0.2, 3, 12] {
                let next = stepped(
                    rest, 1.0 / 60, events: [.pointer(sample, speed: speed)],
                    liveliness: 0, random: &random
                ).0
                #expect(next.target == sample)
            }
        }
    }

    /// A pointer crawling across the display is followed by sliding, not by a saccade every 50ms.
    /// The staircase those little flights made is what read as jiggle.
    @Test func aCrawlingPointerIsPursuedRatherThanFlownTo() {
        var random = SeededRandom(seed: 19)
        var state = EyesState()
        state.target = GazePoint(x: 0.4, y: -0.2)
        state.gaze = GazePoint(x: 0.4, y: -0.2)
        var pointer = state.gaze
        for _ in 0..<40 {
            pointer = GazePoint(x: pointer.x + 0.004, y: pointer.y)
            state = stepped(
                state, 1.0 / 60, events: [.pointer(pointer, speed: 0.25)],
                liveliness: 0, random: &random
            ).0
            #expect(state.saccade == nil)
        }
        // Slid after it, and close behind: pursuit lags, it does not stall.
        #expect(state.gaze.x > 0.4)
        #expect(abs(state.gaze.x - pointer.x) < Saccade.retargetThreshold)
    }

    /// A pointer that jumps further than the slide can cover gets a catch-up saccade, which is
    /// what a real eye does when a tracked thing outruns pursuit.
    @Test func aPointerThatOutrunsPursuitGetsACatchUpSaccade() throws {
        var random = SeededRandom(seed: 23)
        var state = EyesState()
        state = stepped(
            state, 1.0 / 60, events: [.pointer(GazePoint(x: 0.9, y: 0.4), speed: 20)],
            liveliness: 0, random: &random
        ).0
        let flight = try #require(state.saccade)
        // Folded downward on the way in: the face is on the top edge of the screen and never
        // looks up. See `aGazeIsAlwaysDownward`.
        #expect(flight.to == GazePoint(x: 0.9, y: -0.4))
    }

    /// The face lives in the notch, on the top edge of the display. Everything worth looking at
    /// is below it, so an upward target is folded down rather than followed.
    @Test func aGazeIsAlwaysDownward() {
        var random = SeededRandom(seed: 31)
        var state = EyesState()
        for _ in 0..<600 {
            state = stepped(
                state, 1.0 / 60,
                events: [.look(GazePoint(x: 0.5, y: 0.8))],
                liveliness: 1, random: &random
            ).0
            #expect(state.gaze.y <= Saccade.tremorLimit)
        }
        #expect(state.gaze.y < -0.5)
    }

    /// Pursuit is a lease, not a mode. It runs out on its own once the pointer stops, and the
    /// face goes back to flying between fixations.
    @Test func pursuitExpiresAfterThePointerStops() {
        var random = SeededRandom(seed: 29)
        var state = EyesState()
        state = stepped(
            state, 1.0 / 60, events: [.pointer(GazePoint(x: 0.1, y: 0), speed: 1)],
            liveliness: 0, random: &random
        ).0
        #expect(state.pursuit > 0)
        for _ in 0..<Int(Saccade.pursuitHold * 60) + 2 {
            state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0
        }
        #expect(state.pursuit == 0)
    }

    /// A `look` gets a flight, never a jump. A gaze that teleports is the single thing that makes
    /// a pair of eyes read as a GIF.
    @Test func aLookLaunchesAFlightRatherThanSnapping() throws {
        var random = SeededRandom(seed: 18)
        var state = EyesState()
        state = stepped(state, 1.0 / 240, events: [.look(GazePoint(x: 0.9, y: 0))], liveliness: 0, random: &random).0
        let flight = try #require(state.saccade)
        #expect(flight.to == GazePoint(x: 0.9, y: 0))
        #expect(state.gaze.x < 0.9)
        #expect(flight.duration > 0.02 && flight.duration < 0.1)
    }

    /// Attention pulls the gaze back toward centre: a face paying attention to something does not
    /// keep glancing away from it.
    @Test func attentionCentresTheGaze() {
        var random = SeededRandom(seed: 19)
        var state = EyesState()
        state = stepped(state, 1.0 / 60, events: [.look(GazePoint(x: 0.9, y: 0)), .attention(1)], liveliness: 0, random: &random).0
        for _ in 0..<120 {
            state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0
        }
        #expect(abs(state.gaze.x) < 0.05)
        #expect(EyeReducer.render(state).glow > 0.5, "attention has to be visible")
    }

    /// Reduced motion kills tremor and wander and leaves the squash flat. The blink survives,
    /// because a face that never blinks is not calmer, it is dead — asserted in `BlinkTests`.
    @Test func reducedMotionZeroesTremorAndWander() {
        var random = SeededRandom(seed: 20)
        var state = EyesState(tremor: GazePoint(x: 0.03, y: 0.02))
        for _ in 0..<600 {
            state = stepped(state, 1.0 / 60, reduceMotion: true, random: &random).0
        }
        #expect(state.tremor == .ahead)
        #expect(state.wander == EyesState().wander, "the wander timer must not even be running")
        #expect(state.gaze == .ahead)
        #expect(abs(state.squash.value - 1) < 1e-6)
    }

    /// An emote mid-decay swells again rather than starting from zero, which is what lets a stream
    /// of the same feeling read as one sustained mood.
    @Test func aRepeatedEmoteRevivesTheSameMood() {
        var random = SeededRandom(seed: 24)
        var state = EyesState()
        state = stepped(state, 1.0 / 60, events: [.emote(.happy, intensity: 1, hold: 0.2)], liveliness: 0, random: &random).0
        for _ in 0..<30 { state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0 }
        let decaying = state.emotionWeight.value
        state = stepped(state, 1.0 / 60, events: [.emote(.happy, intensity: 1, hold: 2)], liveliness: 0, random: &random).0
        for _ in 0..<30 { state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0 }
        #expect(state.emotionWeight.value > decaying)
        #expect(state.emotion == .happy)
    }
}

@Suite struct EyeMoodRenderTests {
    /// Ten emotions, ten shapes. A mood that resolves to another mood's geometry is a mood the
    /// user can send and never see.
    @Test func everyEmotionHasADistinctShape() {
        var seen: [MoodShape: Emotion] = [:]
        for emotion in Emotion.allCases {
            let shape = MoodShape.of(emotion)
            #expect(seen[shape] == nil, "\(emotion) has the same shape as \(seen[shape]?.rawValue ?? "")")
            seen[shape] = emotion
        }
        #expect(seen.count == Emotion.allCases.count)
    }

    private func settled(_ emotion: Emotion, gaze: GazePoint = .ahead, seed: UInt64 = 77) -> EyesState {
        var random = SeededRandom(seed: seed)
        var state = EyesState()
        state = stepped(
            state,
            1.0 / 60,
            events: [.emote(emotion, intensity: 1, hold: 30), .look(gaze)],
            liveliness: 0,
            random: &random
        ).0
        for _ in 0..<90 {
            state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0
        }
        return state
    }

    @Test func happySmilesAndAngryWedges() {
        let happy = EyeReducer.render(settled(.happy))
        #expect(happy.left.smile > 0)
        #expect(happy.left.wedge == 0)

        let angry = EyeReducer.render(settled(.angry))
        #expect(angry.left.wedge > 0)
        #expect(angry.left.smile == 0)

        let tired = EyeReducer.render(settled(.tired))
        #expect(tired.left.droop > 0)
        #expect(tired.left.openness < 0.7)
    }

    /// The head cocks toward whatever the gaze went to — the third axis, taken from the bloub
    /// write-up. It replaced the grown-eye fake, so the eyes themselves stay mirror images.
    @Test func curiousCocksTheHeadTowardItsGaze() {
        let right = EyeReducer.render(settled(.curious, gaze: GazePoint(x: 0.7, y: 0)))
        #expect(right.roll > 0.02)
        #expect(abs(right.left.scaleX - right.right.scaleX) < 1e-9)

        let left = EyeReducer.render(settled(.curious, gaze: GazePoint(x: -0.7, y: 0)))
        #expect(left.roll < -0.02)

        // Straight ahead there is nothing to be curious toward, so the head sits level.
        let ahead = EyeReducer.render(settled(.curious))
        #expect(abs(ahead.roll) < 0.02)
    }

    /// `confused` cants the whole pair — a fixed roll where it used to fake a tilt with
    /// asymmetric lids, so the two eyes are mirror images again and the blink closes along
    /// the tilted axis for free.
    @Test func confusedCantsTheWholePair() {
        let render = EyeReducer.render(settled(.confused))
        #expect(render.roll > 0.05)
        #expect(render.left.droop == render.right.droop)
        #expect(render.left.openness == render.right.openness)

        // The moods that never tilt stay level, or the tilt would stop carrying meaning.
        #expect(abs(EyeReducer.render(settled(.happy)).roll) < 0.02)
    }

    /// bloub's lid clamp: a shut eye is a 6% sliver, never a zero-height path that pops out of
    /// the picture mid-blink.
    @Test func aShutEyeIsASliverNotAVanishedPath() {
        var state = EyesState()
        state.lid = Spring(value: 0)
        #expect(EyeReducer.render(state).left.openness == EyeReducer.opennessFloor)

        // And the deepest point of a real blink never goes under the floor either.
        var random = SeededRandom(seed: 5)
        var blinking = stepped(EyesState(), 1.0 / 60, events: [.blinkNow], liveliness: 0, random: &random).0
        var deepest = 1.0
        while blinking.blink.phase != nil {
            blinking = stepped(blinking, 1.0 / 120, liveliness: 0, random: &random).0
            deepest = min(deepest, EyeReducer.render(blinking).left.openness)
        }
        #expect(deepest >= EyeReducer.opennessFloor - 1e-9)
        #expect(deepest < 0.2)
    }

    /// Wide-eyed moods spend their extra on the eye box, because `openness` is a 0-1 aperture and
    /// a lid cannot open further than open.
    @Test func wideMoodsStayInsideTheOpennessContract() {
        for emotion in Emotion.allCases {
            let render = EyeReducer.render(settled(emotion))
            #expect(render.left.openness <= 1)
            #expect(render.left.openness >= 0)
            #expect(render.right.openness <= 1)
            #expect(render.right.openness >= 0)
        }
        #expect(EyeReducer.render(settled(.alert)).left.scaleY > 1)
        #expect(EyeReducer.render(settled(.surprised)).left.scaleY > 1)
    }

    /// Weight, on a spring. A mood arrives behind an anticipation squash and `surprised` stretches
    /// before it squashes — without the overshoot this is a scale animation, not a face.
    @Test func moodsArriveWithSquashAndStretch() {
        func extremes(_ emotion: Emotion) -> (low: Double, high: Double) {
            var random = SeededRandom(seed: 3)
            var state = EyesState()
            state = stepped(state, 1.0 / 60, events: [.emote(emotion, intensity: 1, hold: nil)], liveliness: 0, random: &random).0
            var low = 9.0
            var high = 0.0
            for _ in 0..<180 {
                state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0
                low = min(low, state.squash.value)
                high = max(high, state.squash.value)
            }
            return (low, high)
        }
        let happy = extremes(.happy)
        #expect(happy.low < 0.98, "the anticipation squash has to be visible")

        let surprised = extremes(.surprised)
        #expect(surprised.high > 1.1, "surprised stretches first")
        #expect(surprised.low < 1, "and squashes after")
    }

    /// A laugh is a ring-out, not a nudge: the shake has to cross zero several times before it
    /// dies, which is what a spring under critical damping gives and a lerp cannot.
    @Test func laughRingsTheShakeSpring() {
        var random = SeededRandom(seed: 3)
        var state = EyesState()
        state = stepped(state, 1.0 / 60, events: [.emote(.laugh, intensity: 1, hold: nil)], liveliness: 0, random: &random).0
        var crossings = 0
        var peak = 0.0
        var previous = 0.0
        for _ in 0..<90 {
            state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0
            let shake = EyeReducer.render(state).shake
            if previous * shake < 0 { crossings += 1 }
            peak = max(peak, abs(shake))
            previous = shake
        }
        #expect(crossings >= 3)
        #expect(peak > 0.02)
        #expect(peak < 0.1, "a shake wider than this is a malfunction, not a laugh")
    }

    /// A saccade lands with weight: the eye overshoots and settles rather than stopping dead.
    @Test func aLandingOvershootsAndSettles() {
        var random = SeededRandom(seed: 3)
        var state = EyesState()
        state = stepped(state, 1.0 / 60, events: [.look(GazePoint(x: 0.9, y: 0))], liveliness: 0, random: &random).0
        var low = 9.0
        var high = 0.0
        for _ in 0..<60 {
            state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0
            low = min(low, state.squash.value)
            high = max(high, state.squash.value)
        }
        #expect(low < 0.97, "the landing has to squash")
        #expect(high > 1.0, "and rebound past its rest height")
        #expect(abs(state.squash.value - 1) < 0.01, "and then settle")
    }

    /// Tremor is tiny and always there. It is the single thing that makes a still face look alive
    /// rather than paused, and it has to stay under a degree or it is a lazy eye.
    @Test func aStillFaceKeepsMovingByLessThanADegree() {
        var random = SeededRandom(seed: 25)
        var state = EyesState()
        var worst = 0.0
        var moved = false
        for _ in 0..<3600 {
            state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0
            worst = max(worst, state.tremor.length)
            if state.tremor.length > 1e-4 { moved = true }
        }
        #expect(moved)
        #expect(worst * GazePoint.halfFieldDegrees < 1)
    }
}

/// bloub's `departFige`, held as state: an emote landing mid-morph departs from the blended
/// pose on screen rather than snapping back to a table row. The visible symptom it removes is
/// a stutter when two emotes land inside ~0.3s.
@Suite struct EyeMorphFreezeTests {
    /// The pose the instant after the interrupt is the pose the instant before it. `happy`'s
    /// smile is the probe because the smile is unsprung — under the old targets it snapped to
    /// the new mood's row (zero) on the interrupting frame.
    @Test func anInterruptingEmoteDepartsFromTheVisiblePose() {
        var random = SeededRandom(seed: 21)
        var state = stepped(
            EyesState(), 1.0 / 60,
            events: [.emote(.happy, intensity: 1, hold: 5)],
            liveliness: 0, random: &random
        ).0
        for _ in 0..<12 { state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0 }
        let before = EyeReducer.render(state).left.smile
        #expect(before > 0.1)

        let interrupted = stepped(
            state, 1e-6,
            events: [.emote(.angry, intensity: 1, hold: 5)],
            liveliness: 0, random: &random
        ).0
        let after = EyeReducer.render(interrupted).left.smile
        #expect(abs(after - before) < 0.02)

        // And the smile then morphs out rather than staying frozen.
        var fading = interrupted
        for _ in 0..<90 { fading = stepped(fading, 1.0 / 60, liveliness: 0, random: &random).0 }
        #expect(EyeReducer.render(fading).left.smile < 0.05)
        #expect(EyeReducer.render(fading).left.wedge > 0.4)
    }

    /// The comparison switch: off restarts the morph from neutral, which is the snap the
    /// freeze exists to remove.
    @Test func theSwitchOffRestoresTheSnap() {
        var random = SeededRandom(seed: 21)
        var state = stepped(
            EyesState(), 1.0 / 60,
            events: [.emote(.happy, intensity: 1, hold: 5)],
            liveliness: 0, random: &random
        ).0
        for _ in 0..<12 { state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0 }
        let before = EyeReducer.render(state).left.smile

        let snapped = stepped(
            state, 1e-6,
            events: [.emote(.angry, intensity: 1, hold: 5)],
            liveliness: 0, freezeOnInterrupt: false,
            random: &random
        ).0
        #expect(EyeReducer.render(snapped).left.smile < before - 0.05)
    }

    /// The decay is a morph too: a face that was interrupted into a blend still comes all the
    /// way home to neutral, not to the blend the interrupt froze.
    @Test func theDecayLandsOnNeutralNotOnTheFrozenOrigin() {
        var random = SeededRandom(seed: 8)
        var state = stepped(
            EyesState(), 1.0 / 60,
            events: [.emote(.happy, intensity: 1, hold: 0.3)],
            liveliness: 0, random: &random
        ).0
        state = stepped(
            state, 0.1,
            events: [.emote(.angry, intensity: 1, hold: 0.3)],
            liveliness: 0, random: &random
        ).0
        for _ in 0..<240 { state = stepped(state, 1.0 / 60, liveliness: 0, random: &random).0 }
        #expect(state.emotion == .neutral)
        #expect(state.origin == MoodShape())
        let render = EyeReducer.render(state)
        #expect(render.left.smile == 0)
        #expect(render.left.wedge == 0)
        #expect(abs(render.left.openness - 1) < 0.05)
    }
}

/// A deliberate look may press past the socket, and the excess becomes strain rather than
/// travel — the eyes cannot leave the wing, but they can visibly try.
@Suite struct EyeOverdriveTests {
    /// Forty frames: enough for the ~70ms flight to land and the roll spring to get most of
    /// the way there, and safely inside the wander timer's first pick — which would replace
    /// the target this suite is about.
    private func strained(overdrive: Double) -> EyesState {
        var random = SeededRandom(seed: 4)
        var state = stepped(
            EyesState(), 1e-6,
            events: [.look(GazePoint(x: 4, y: 0))],
            liveliness: 0, gazeOverdrive: overdrive,
            random: &random
        ).0
        for _ in 0..<40 {
            state = stepped(state, 1.0 / 60, liveliness: 0, gazeOverdrive: overdrive, random: &random).0
        }
        return state
    }

    @Test func aFarLookPressesPastTheSocketOnlyByTheOverdrive() {
        var random = SeededRandom(seed: 4)
        let far = stepped(
            EyesState(), 1e-6,
            events: [.look(GazePoint(x: 4, y: 0))],
            liveliness: 0, gazeOverdrive: 0.5,
            random: &random
        ).0
        #expect(abs(far.target.x - 1.5) < 1e-9)

        // Zero overdrive is the old contract exactly.
        let clamped = stepped(
            EyesState(), 1e-6,
            events: [.look(GazePoint(x: 4, y: 0))],
            liveliness: 0,
            random: &random
        ).0
        #expect(abs(clamped.target.x - 1) < 1e-9)
    }

    @Test func theExcessBecomesStrainNotTravel() {
        let render = EyeReducer.render(strained(overdrive: 0.5))
        // The eye stays inside its socket…
        #expect(render.left.offset.x <= 1 + Saccade.tremorLimit)
        // …leans toward the point it cannot reach…
        #expect(render.left.scaleX > EyeReducer.render(strained(overdrive: 0)).left.scaleX)
        // …and the head rolls into the strain.
        #expect(render.roll > 0.05)
    }

    /// The strain lands on the residual travel, not on the head angle. A look pressed past the
    /// socket leans the boxes; it does not spin the head further, because the head's share was
    /// taken from the *clamped* gaze and the excess never was travel to begin with.
    @Test func theStrainDoesNotSpinTheHeadFurther() {
        let far = EyeReducer.render(neckArrived(strained(overdrive: 0.5), turn: 1), headTurn: 1)
        let edge = EyeReducer.render(neckArrived(strained(overdrive: 0), turn: 1), headTurn: 1)
        #expect(abs(far.yaw - edge.yaw) < 1e-9)
        #expect(abs(far.yaw - HeadPose.defaults.headShare * HeadPose.defaults.maxYaw) < 1e-9)
        // The lean is still there, on top of the foreshortening the turn already applied.
        #expect(far.left.scaleX > edge.left.scaleX)
        #expect(far.right.scaleX > edge.right.scaleX)
    }
}

/// The head takes its share of the gaze. Everything about how that *looks* is `HeadPoseTests`;
/// this is about the reducer handing the projection the right two angles and keeping what is
/// left for the eyes.
@Suite struct EyeHeadTurnTests {

    /// A settled gaze with no mood, no tremor and no liveliness — the wander clock would
    /// replace the target this suite is about.
    private func looking(_ gaze: GazePoint, turn: Double = 0) -> EyesState {
        var state = EyesState()
        state.gaze = gaze
        state.target = gaze
        // The head where this gaze will eventually put it. Every claim in this suite is about
        // the steady state; the lag itself is `theHeadLagsTheEyesAndCatchesUp`.
        return neckArrived(state, turn: turn)
    }

    /// The fallback, and the one that has to be exact: `headTurn` at 0 is the flat face that
    /// shipped before there was a sphere, field for field.
    @Test func headTurnZeroIsTodaysRender() {
        for gaze in [GazePoint.ahead, GazePoint(x: 1, y: -1), GazePoint(x: -0.6, y: -0.2)] {
            let flat = EyeReducer.render(looking(gaze), headTurn: 0)
            #expect(flat.yaw == 0)
            #expect(flat.pitch == 0)
            for eye in [flat.left, flat.right] {
                // `cos sigma` rather than 1: a resting eye sits a half-separation off forward,
                // so it is already slightly turned away. 1 is what a *face-on* eye reads, which
                // is where the near one heads as the head turns toward it.
                #expect(abs(eye.depth - cos(HeadPose.defaults.sigma)) < 1e-12)
                #expect(eye.opacity == 1)
                #expect(abs(eye.offset.x - gaze.x) < 1e-12)
                #expect(abs(eye.offset.y - gaze.y) < 1e-12)
            }
            // Two mirror images: nothing about the eyes themselves differs left to right until
            // the head turns.
            #expect(flat.left == flat.right)
        }
    }

    /// The split. A gaze at the socket edge hands the head `headShare` of the ceiling and the
    /// eyes the remainder — one number cut two ways, never two independent knobs.
    @Test func aFullGazeSplitsBetweenHeadAndEyes() {
        let render = EyeReducer.render(looking(GazePoint(x: 1, y: 0), turn: 1), headTurn: 1)
        #expect(abs(render.yaw - HeadPose.defaults.headShare * HeadPose.defaults.maxYaw) < 1e-9)
        #expect(abs(render.left.offset.x - (1 - HeadPose.defaults.headShare)) < 1e-9)
        #expect(abs(render.right.offset.x - (1 - HeadPose.defaults.headShare)) < 1e-9)

        // Down is the pitch, and it is never up: `Saccade.grounded` folds every gaze below the
        // horizon, so the head is tipped down by however far below the notch the point is.
        let down = EyeReducer.render(looking(GazePoint(x: 0, y: -1), turn: 1), headTurn: 1)
        #expect(abs(down.pitch + HeadPose.defaults.headShare * HeadPose.defaults.maxPitch) < 1e-9)
    }

    /// What a turn actually does to the two eyes, read off the render rather than the sphere:
    /// the far eye foreshortens and dims relative to the near one, and both stay drawn.
    @Test func aTurnedHeadHasANearEyeAndAFarOne() {
        let render = EyeReducer.render(looking(GazePoint(x: 1, y: 0), turn: 1), headTurn: 1)
        // Turned toward screen-right, so the right eye is the one wrapping round the head.
        #expect(render.right.depth < render.left.depth)
        #expect(render.right.scaleX < render.left.scaleX)
        #expect(render.right.opacity == 1)
        #expect(render.left.opacity == 1)

        // And the preference is a dial, not a switch: more turn is more turn, all the way.
        var previous = 0.0
        for step in 1...10 {
            let turn = Double(step) / 10
            let yaw = EyeReducer.render(
                looking(GazePoint(x: 1, y: 0), turn: turn),
                headTurn: turn
            ).yaw
            #expect(yaw > previous)
            previous = yaw
        }
    }

    /// The lag, which is the whole reason the head is a spring and not a multiply.
    ///
    /// An eye reaches a new gaze in a saccade — 50ms, ballistic, and that is what a saccade
    /// *is*. A neck cannot, and a head that arrived with them read as a cut between two poses
    /// rather than as a turn. So one frame in the head has barely moved, and the gaze it has
    /// not taken is held by the eyes: the two always sum to the whole glance, which is what
    /// stops the pair sliding off the point mid-turn.
    @Test func theHeadLagsTheEyesAndCatchesUp() {
        var random = SeededRandom(seed: 9)
        var state = EyesState()
        state.gaze = GazePoint(x: 1, y: 0)
        state.target = state.gaze

        // Reduce-motion, which here is a way of holding the world still: no tremor to blur the
        // sum below, and no wander to pull the gaze off the point halfway through the turn. The
        // neck is stepped under it too — a lagging head is *less* motion than a snapping one.
        func step(_ dt: TimeInterval) -> EyesRender {
            state = EyeReducer.step(
                state,
                input: EyesInput(
                    dt: dt,
                    events: [],
                    liveliness: 0,
                    reduceMotion: true,
                    headTurn: 1
                ),
                random: &random
            ).0
            return EyeReducer.render(state, headTurn: 1)
        }

        let settled = HeadPose.defaults.headShare * HeadPose.defaults.maxYaw

        // One frame in: the head has started, and is nowhere near arrived.
        let first = step(1.0 / 60)
        #expect(first.yaw > 0)
        #expect(first.yaw < settled * 0.2)
        // Whatever it has not taken, the eyes are holding.
        #expect(abs(first.left.offset.x + first.yaw / HeadPose.defaults.maxYaw - 1) < 1e-9)

        // Monotone, all the way, and no overshoot — a neck that sprang past its target and
        // settled back would be a face shaking its head at every glance.
        var previous = first.yaw
        var last = first
        for _ in 0..<120 {
            last = step(1.0 / 60)
            #expect(last.yaw >= previous - 1e-12)
            #expect(last.yaw <= settled + 1e-9)
            previous = last.yaw
        }
        // Two seconds is long past a neck response of 0.42, so it is there.
        #expect(abs(last.yaw - settled) < 1e-3)
        #expect(abs(last.left.offset.x - (1 - HeadPose.defaults.headShare)) < 1e-3)
    }

    /// A face mid-turn is a face that has to be drawn. The neck outlasts the saccade that
    /// started it by half a second, and a park in the middle of it would play the rest of the
    /// turn as the jump the spring exists to remove, just late.
    @Test func aMovingHeadKeepsTheClockRunning() {
        var random = SeededRandom(seed: 11)
        var state = EyesState()
        state.gaze = GazePoint(x: 1, y: 0)
        state.target = state.gaze
        var activity = EyesActivity.running
        // Long enough that every other spring has settled and the gaze is not in flight.
        for _ in 0..<12 {
            (state, activity) = EyeReducer.step(
                state,
                input: EyesInput(
                    dt: 1.0 / 60,
                    events: [],
                    liveliness: 0,
                    reduceMotion: true,
                    headTurn: 1
                ),
                random: &random
            )
        }
        #expect(activity == .running)
    }

}

/// Who owns the gaze, and for how long. The pointer is the one thing on screen that is
/// unambiguously the user, and the idle clock is what stops the face being a cursor with
/// eyelids — so the interesting cases are both at the boundary between them.
@Suite struct EyeFixationTests {

    /// A pointer that has come to rest still owns the gaze. This used to be gated on the
    /// pursuit lease, which runs out a quarter of a second after the last sample: the wander
    /// clock then took the gaze back off a perfectly still mouse. As two sliding boxes that
    /// was a fidget; with the head turning it is the face looking away from you and snapping
    /// back the moment the mouse twitches.
    @Test func aStillPointerKeepsTheGazeThroughAWanderTick() {
        var random = SeededRandom(seed: 3)
        let corner = GazePoint(x: 0.9, y: -0.7)
        var state = stepped(
            EyesState(), 1e-6, events: [.pointer(corner, speed: 0)], random: &random
        ).0
        // The wander due immediately, and the pursuit already expired — the exact frame the
        // old rule handed the gaze to the idle clock.
        state.wander = 0
        state.pursuit = 0
        state = stepped(state, 1.0 / 60, random: &random).0
        #expect(state.target == corner)
        // And it rescheduled rather than firing, so it is not sitting at zero waiting to fire
        // the instant the fixation lapses.
        #expect(state.wander > 0)
    }

    /// The other half: a mouse left alone stops owning the gaze. A face that never wanders is
    /// not restrained, it is off.
    @Test func aForgottenPointerLosesTheGaze() {
        var random = SeededRandom(seed: 3)
        let corner = GazePoint(x: 0.9, y: -0.7)
        var state = stepped(
            EyesState(), 1e-6, events: [.pointer(corner, speed: 0)], random: &random
        ).0
        // Past the fixation hold and past the longest interval the wander clock can draw, in
        // steps a parked clock would actually produce.
        for _ in 0..<40 {
            state = stepped(state, 0.5, liveliness: 1, random: &random).0
        }
        #expect(state.fixation == 0)
        #expect(state.target != corner)
    }
}

/// The parker and the gaze, together. Every claim here is about frames that were *not* drawn:
/// the reducer may sleep for up to a second and a half, and anything it schedules on the far
/// side of that gap gets handed the whole gap as one `dt`.
@Suite struct EyeParkedFlightTests {

    /// A saccade must never be played in one lump. The wander clock chooses a target at the end
    /// of one step and the flight to it is launched at the top of the next — and the parker used
    /// to be allowed to sleep in between, so that next step arrived with a second of `dt` and
    /// `Saccade.stepped` consumed the whole 50ms flight before anything was drawn. The eye did
    /// not saccade, it appeared; and with the head turning too, that is the entire face cutting
    /// between two poses. Two of them in a row is a corner-to-centre glance in two jumps.
    ///
    /// Driven off the parks the reducer actually asks for, because that is the thing under test.
    @Test func anIdleFaceNeverTeleportsAcrossAPark() {
        var random = SeededRandom(seed: 21)
        var state = EyesState()
        var clock: TimeInterval = 0
        var pending: TimeInterval = 0
        var worstLongStep = 0.0
        var longestStep = 0.0

        while clock < 120 {
            let dt = max(pending, 1.0 / 60)
            let before = state.gaze
            let activity: EyesActivity
            (state, activity) = EyeReducer.step(
                state,
                input: EyesInput(dt: dt, events: [], liveliness: 0.6, headTurn: 1),
                random: &random
            )
            // Only the long steps matter. A drawn frame is allowed to move the gaze as far as a
            // saccade moves it in a frame; a *park* is not allowed to contain any of that
            // motion, because nothing was on screen while it lasted.
            if dt > 1.0 / 30 {
                worstLongStep = max(worstLongStep, (state.gaze - before).length)
                longestStep = max(longestStep, dt)
            }
            clock += dt
            pending = switch activity {
            case .running: 0
            case .park(let until): until
            }
        }

        // The parks are real — otherwise this proves nothing.
        #expect(longestStep > 0.3)
        // And the gaze went nowhere across any of them, bar the fixational drift that is
        // deliberately parkable and moves the eye by well under a pixel.
        #expect(worstLongStep < Saccade.retargetThreshold)
    }
}
