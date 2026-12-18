import Foundation

/// The face, as a pure function. Every timing rule the face has lives behind `step`, and
/// nothing behind `step` can draw, sleep, or read a preference.
enum EyeReducer {
    /// Longest slice the integrator will take at once. Everything inside `advance` is written
    /// to be correct for any `dt`, but the springs are numerical and the schedulers draw
    /// randoms at their boundaries, so the loop below also stops at every boundary. That is
    /// what makes one 1s step after a parked idle land where sixty frames would have: a long
    /// step cannot swallow a blink, it plays it.
    private static let maxChunk: TimeInterval = 1.0 / 60

    /// Longest the clock is ever told to sleep. Nothing needs a longer nap, and capping it
    /// means a bug in a countdown costs a late wake rather than a face that never moves again.
    private static let maxPark: TimeInterval = 1.5

    /// Most boundary-stopped slices one step may take. A full `maxPark * 2` step at `maxChunk`
    /// is 180 slices plus a few dozen boundaries, so this is only reached by a schedule that
    /// has stalled.
    private static let maxChunksPerStep = 2_000

    /// The floor under the lid. bloub's clamp, taken on purpose
    /// (`docs/learnings/what-bloub-does-better-than-our-face.md`): a shut eye is a 6%-tall
    /// sliver, not a degenerate path — the sliver keeps its corner radius and its width, so a
    /// blink bottoms out instead of popping.
    static let opennessFloor: Double = 0.06

    /// How long the clock naps while the face is under. Shorter than `maxPark` on purpose:
    /// that wake is also the idle poll, so a sleeping face costs one frame a second — which is
    /// *less* than the one to two an awake one costs, because the wander and tremor clocks
    /// that set the awake floor have stopped.
    private static let sleepPark: TimeInterval = 1.0

    /// The drowsiness at which the fidget is switched off entirely rather than merely scaled.
    /// The spring approaches 1 asymptotically and never arrives, so scaling by `1 - d` alone
    /// would leave a sleeping face with a saccade every few minutes — which is worse than
    /// either stillness or motion, because it is the one thing a person notices at 3am.
    static let asleepAt: Double = 0.95

    /// How much of the face's fidget survives at this much drowsiness: 1 awake, and exactly 0
    /// from `asleepAt` up. Multiplies the wander and tremor *clocks* rather than their
    /// amplitudes, so a drowsy face does not fidget smaller — it fidgets less often.
    /// How long a face that has stopped scheduling waits before asking again whether it is
    /// still asleep. A fixed number rather than a countdown scaled by the drowsiness, because a
    /// clock whose rate moves is a clock whose next tick depends on how the frames happened to
    /// be chunked — and that is exactly the long-step equivalence the parked clock rests on.
    static let sleepRecheck: TimeInterval = 1.0

    static func fidget(_ drowsiness: Double) -> Double {
        max(0, 1 - min(1, max(0, drowsiness)) / asleepAt)
    }

    /// The breath. The only motion a sleeping face has, and the reason it does not read as a
    /// crashed process: a ten-second swell of ±2% on the squash spring, faded in over the last
    /// tenth of the way under.
    ///
    /// Ten seconds rather than the two a person actually breathes at, because the clock is
    /// parked to one frame a second while the face is under — a faster swell would be sampled
    /// below its own rate and arrive as a stutter. What is being drawn here is the *idea* of
    /// breathing at the frame rate a sleeping face can afford.
    static func breath(_ state: EyesState) -> Double {
        let depth = min(1, max(0, (state.drowsiness.value - 0.9) / 0.1))
        guard depth > 0 else { return 0 }
        return depth * 0.02 * Foundation.sin(2 * .pi * state.elapsed / 10)
    }

    /// One frame. Returns the next state and what the clock should do with it.
    static func step(
        _ state: EyesState,
        input: EyesInput,
        random: inout SeededRandom
    ) -> (EyesState, EyesActivity) {
        var next = state
        for event in input.events {
            next = apply(event, to: next, input: input, random: &random)
        }

        // A wake from system sleep arrives as one enormous `dt`. The idle clock carries how long
        // the machine was away, so nothing here needs more than a couple of parks' worth.
        var remaining = min(max(0, input.dt), maxPark * 2)
        var chunks = 0
        while remaining > 1e-9 {
            // Past the budget a boundary that keeps landing a hair ahead is a stuck schedule,
            // not a real one; finish the step in plain frames rather than spin on it.
            let bounded = chunks < maxChunksPerStep ? boundary(next, input: input) : maxChunk
            let chunk = max(min(remaining, maxChunk, bounded), 1e-9)
            next = advance(next, dt: chunk, input: input, random: &random)
            remaining -= chunk
            chunks += 1
        }

        return (next, activity(next, input: input))
    }

    // MARK: - The morph

    /// Where the current morph is going: the emotion's own shape, scaled by how hard it was
    /// asked for. Intensity lives here rather than in the progress, so half a `curious` is a
    /// gentle curious the morph still finishes, not a curious stopped halfway.
    static func destination(_ state: EyesState) -> MoodShape {
        MoodShape.mix(MoodShape(), MoodShape.of(state.emotion), state.emotionIntensity)
    }

    /// The pose actually being expressed right now: origin to destination, by the sprung
    /// progress. Every consumer of a mood — the lid target, the blink rate, the renderer —
    /// reads this, which is what makes an interrupted morph set off from the visible pose.
    static func blend(_ state: EyesState) -> MoodShape {
        MoodShape.mix(state.origin, destination(state), min(1, max(0, state.emotionWeight.value)))
    }

    // MARK: - Events

    private static func apply(
        _ event: EyesEvent,
        to state: EyesState,
        input: EyesInput,
        random: inout SeededRandom
    ) -> EyesState {
        var next = state
        switch event {
        case let .emote(emotion, intensity, hold):
            // bloub's `departFige`: the blended pose on screen becomes the origin of the new
            // morph, so an emote landing mid-morph departs from what is visible rather than
            // snapping back to a table row. The switch exists to compare, not to prefer off.
            if input.freezeOnInterrupt {
                next.origin = blend(next)
                next.emotionWeight = Spring()
            }
            let shape = MoodShape.of(emotion)
            next.emotion = emotion
            next.emotionIntensity = min(1, max(0, intensity))
            next.emotionHold = hold ?? shape.hold
            // A poke opens the eyes. Every emote implicitly grants a wake for its own hold and
            // three seconds after it, so a `POST /emote happy` at a sleeping face is a face
            // that wakes, smiles, and goes back under on its own — rather than one that
            // smiles behind shut lids where nobody can see it.
            next.vigilCountdown = max(next.vigilCountdown ?? 0, next.emotionHold + 3)
            if !input.reduceMotion, next.emotionIntensity > 0 {
                // Anticipation. The eyes have weight, so a new shape arrives on the back of a
                // small squash rather than cutting in — except `surprised`, which stretches
                // first and squashes after, because that is what a pop is.
                let impulse = emotion == .surprised ? 1.7 : -1.1
                next.squash.velocity += impulse * next.emotionIntensity
                if shape.shake > 0 {
                    // A velocity kick rather than a target, because a laugh is a ring-out: the
                    // shake spring's low damping turns one impulse into the three or four
                    // swings that read as laughing. 18 is what turns the mood's amplitude in
                    // face units into that peak given the response below.
                    let sign: Double = random.unit() < 0.5 ? -1 : 1
                    next.shake.velocity += sign * shape.shake * 18 * next.emotionIntensity
                }
            }

        case let .look(point):
            // The one event allowed past the socket: a deliberate look may press up to the
            // overdrive past ±1, and the renderer turns the excess into strain rather than
            // travel — the eyes cannot leave the wing, but they can visibly try.
            next.target = point.clamped(limit: 1 + input.gazeOverdrive)
            // A deliberate look owns the gaze for a moment, same as a pointer does. Something
            // asked the face to look at a thing; the idle clock does not get to overrule that
            // on the next tick.
            next.fixation = Saccade.fixationHold

        case let .pointer(point, _):
            // Followed wherever it is. There were two gates here — near enough, or fast enough —
            // and between them they made the face track the pointer inside a small box around the
            // cutout and ignore it everywhere else, which reads as a face that has stopped
            // working rather than one exercising judgement. The pointer is the one thing on the
            // screen that is unambiguously the user, so it is always worth looking at; the
            // channel's rate limit and `retargetThreshold` below are what keep that from being a
            // saccade per sample. `speed` is still reported and still ignored here: what it used
            // to buy was the far-and-fast exception to a gate that no longer exists.
            //
            // Every sample is taken, however small. The threshold that used to sit here dropped
            // the little ones, and what survived was a saccade every few samples — the eye
            // stepping after the pointer in discrete hops, which is the jiggle. A moving target
            // is pursued instead of flown to, and pursuit needs the small updates: they are the
            // motion.
            next.target = point.clamped
            next.pursuit = Saccade.pursuitHold
            next.fixation = Saccade.fixationHold

        case .blinkNow:
            if next.blink.phase == nil {
                next.blink = started(next.blink, random: &random)
            }

        case let .attention(level):
            let previous = next.attention
            next.attention = min(1, max(0, level))
            // The rebound. Attention held the blink back; the moment it drops the held blink
            // fires, and that pair — suppression then rebound — is what reads as "it was
            // concentrating" without a single word of UI.
            if next.blink.isPostponed,
               next.attention < Blink.releaseBelow,
               previous >= Blink.releaseBelow,
               next.blink.phase == nil {
                next.blink = started(next.blink, random: &random)
            }

        case let .wake(hold):
            // `nil` latches. Anything else is a timer, and it only ever *extends* — two
            // sessions asking for six seconds each must not leave the second one holding the
            // eyes open for less than it asked, and a shorter grant arriving late must not
            // cut a longer one short.
            if let hold {
                next.vigilCountdown = max(next.vigilCountdown ?? 0, max(0, hold))
            } else {
                next.vigil = true
            }

        case .rest:
            next.vigil = false
            next.vigilCountdown = nil

        case let .tint(tint, hold):
            if let tint, !tint.isEmpty {
                // Replacing a tint keeps the weight where it is, so orange arriving over a
                // half-faded blue crosses from what is on screen rather than restarting from
                // the preference — the same reading `departFige` gives an interrupted morph.
                next.tint = tint
                next.tintHold = hold.map { max(0, $0) }
            } else {
                // A clear, and an empty tint is one: the colour stays put and only the hold
                // goes, so the weight has something to fade *from*.
                next.tintHold = 0
            }
        }
        return next
    }

    private static func started(_ blink: BlinkState, random: inout SeededRandom) -> BlinkState {
        let closure = Blink.closure(random: &random)
        var next = blink
        next.phase = 0
        next.down = closure.down
        next.up = closure.up
        next.isPostponed = false
        return next
    }

    // MARK: - Integration

    /// Seconds until the next scheduled thing, so the integrator can stop exactly on it. Every
    /// random draw then happens at the same simulated time whatever the frame rate was, which
    /// is what long-step equivalence actually requires.
    private static func boundary(_ state: EyesState, input: EyesInput) -> TimeInterval {
        var soonest = maxChunk
        if let phase = state.blink.phase {
            soonest = min(soonest, Blink.closureDuration(state.blink) - phase)
        } else if !state.blink.isPostponed, fidget(state.drowsiness.value) > 0 {
            // A sleeping face's countdown is frozen (`advanceBlink` skips it), so stopping on
            // it would stop on the same instant forever.
            soonest = min(soonest, state.blink.countdown)
        }
        if let flight = state.saccade {
            soonest = min(soonest, flight.duration - flight.elapsed)
        }
        if state.emotionHold > 0 {
            soonest = min(soonest, state.emotionHold)
        }
        if let countdown = state.vigilCountdown, countdown > 0 {
            soonest = min(soonest, countdown)
        }
        if let hold = state.tintHold, hold > 0 {
            soonest = min(soonest, hold)
        }
        if !input.reduceMotion {
            soonest = min(soonest, state.wander, state.tremorCountdown)
        }
        return max(soonest, 1e-6)
    }

    private static func advance(
        _ state: EyesState,
        dt: TimeInterval,
        input: EyesInput,
        random: inout SeededRandom
    ) -> EyesState {
        var next = state
        next.elapsed += dt

        next = advanceTint(next, dt: dt)
        next = advanceDrowsiness(next, dt: dt, input: input)
        next = advanceEmotion(next, dt: dt, input: input)
        // The mood, then what being half asleep does to it. Drowsiness is applied here rather
        // than inside each `advance*` so there is exactly one pose in play per chunk and no
        // way for the lid to be drowsy while the blink rate is not.
        let pose = drowsed(blend(next), by: next.drowsiness.value)

        next = advanceGaze(next, dt: dt, input: input, pose: pose, random: &random)
        next = advanceBlink(next, dt: dt, input: input, pose: pose, random: &random)
        next = advanceSprings(next, dt: dt, input: input, pose: pose)
        return neutralised(next)
    }

    // MARK: - Colour

    /// Whether the tint is being worn or shed. Derived rather than stored, because two fields
    /// that can disagree about one fact is one field too many — and this one is read by the
    /// spring, by the parker and by the renderer.
    static func isTinted(_ state: EyesState) -> Bool {
        guard state.tint != nil else { return false }
        guard let hold = state.tintHold else { return true }
        return hold > 0
    }

    private static func advanceTint(_ state: EyesState, dt: TimeInterval) -> EyesState {
        var next = state
        if let hold = next.tintHold, hold > 0 {
            next.tintHold = max(0, hold - dt)
        }
        // 0.28s: fast enough that a three-second flash is mostly *at* the colour rather than on
        // its way to it, slow enough that the arrival is a wash and not a cut.
        next.tintWeight = next.tintWeight.stepped(
            toward: isTinted(next) ? 1 : 0,
            response: 0.28,
            dt: dt
        )
        // Shed, and settled. The colour is spent, and holding it would mean the next tint
        // crossed from a colour nobody can see.
        if !isTinted(next), next.tintWeight.isSettled(at: 0) {
            next.tint = nil
            next.tintHold = nil
            next.tintWeight = Spring()
        }
        return next
    }

    // MARK: - Sleep

    /// Where the drowsiness spring is headed. The ladder, and the latch that overrides it:
    /// anything holding the face awake pins the target at 0 whatever the machine has been
    /// doing, so the eyes stay open through an hour of quiet and the lids do not so much as
    /// waver while a session is waiting.
    static func drowsinessTarget(_ state: EyesState, input: EyesInput) -> Double {
        guard !state.vigil, (state.vigilCountdown ?? 0) <= 0 else { return 0 }
        return input.sleep.drowsiness(atIdle: input.idle)
    }

    private static func advanceDrowsiness(
        _ state: EyesState,
        dt: TimeInterval,
        input: EyesInput
    ) -> EyesState {
        var next = state
        if let countdown = next.vigilCountdown {
            let remaining = countdown - dt
            next.vigilCountdown = remaining > 0 ? remaining : nil
        }
        // Response 0.9 in both directions. Going under it is slower than the ramp it tracks so
        // the sink is imperceptible; coming back it is a quarter-second lift, which with the
        // squash spring's anticipation reads as a startle without costing a mood.
        next.drowsiness = next.drowsiness.stepped(
            toward: drowsinessTarget(next, input: input),
            response: 0.9,
            dt: dt
        )
        return next
    }

    /// The mood, seen through however far under the face is. Every one of these is the same
    /// gesture said four ways — the lids fall, the blinks lengthen, the gaze stops wandering,
    /// the glow drains — which is what makes it read as one thing going to sleep rather than
    /// four sliders moving.
    static func drowsed(_ pose: MoodShape, by drowsiness: Double) -> MoodShape {
        let d = min(1, max(0, drowsiness))
        guard d > 0 else { return pose }
        var next = pose
        // No floor here: `render` puts the 6% sliver under every lid, so a target of zero is
        // exactly a shut eye rather than a shut eye plus a sliver.
        next.openness = pose.openness * (1 - d)
        next.blinkRate = pose.blinkRate / (1 + 2.5 * d)
        next.glow = pose.glow * (1 - d)
        return next
    }

    private static func advanceEmotion(_ state: EyesState, dt: TimeInterval, input: EyesInput) -> EyesState {
        var next = state
        guard next.emotionHold > 0 else { return next }
        next.emotionHold = max(0, next.emotionHold - dt)
        guard next.emotionHold == 0 else { return next }
        // The back half of the pop. `surprised` is a stretch on the way in and a squash on the
        // way out, and the way out is here: the hold expiring is the only moment that knows the
        // shape is about to leave, and without a kick the spring just tracks the decaying
        // target and the face deflates instead of snapping back.
        if next.emotion == .surprised, !input.reduceMotion {
            next.squash.velocity -= 5 * next.emotionIntensity
        }
        // The decay is not the progress falling — it is a new morph whose destination is
        // neutral, departing from the blended pose exactly the way an interrupting emote does.
        // Falling progress would land on `origin`, which after an interrupt is not neutral.
        if next.emotion != .neutral {
            next.origin = blend(next)
            next.emotion = .neutral
            next.emotionIntensity = 0
            next.emotionWeight = Spring()
        }
        return next
    }

    /// Housekeeping once the return-to-neutral morph lands: the origin snapshot is spent, so
    /// the state is normalised back to the resting form. Checked after the springs rather than
    /// before, because the step where the progress settles is also the step that answers
    /// `.park` — and a face that parked mid-normalisation would wake to a pose jump.
    private static func neutralised(_ state: EyesState) -> EyesState {
        guard state.emotion == .neutral,
              state.origin != MoodShape(),
              state.emotionWeight.isSettled(at: 1) else { return state }
        var next = state
        next.origin = MoodShape()
        next.emotionWeight = Spring(value: 1)
        return next
    }

    private static func advanceGaze(
        _ state: EyesState,
        dt: TimeInterval,
        input: EyesInput,
        pose: MoodShape,
        random: inout SeededRandom
    ) -> EyesState {
        var next = state

        // Attention only ever arrives as an event, and the only sender is a transcribe run
        // ending. A missed closing `attention(0)` would leave the face suppressed, centred and
        // glowing forever, so it bleeds away on its own over half a minute. Linear, which makes
        // it exact across a long step, and slow enough to be invisible while a real run holds it
        // up — this is a backstop, not a behaviour.
        if next.attention > 0 {
            next.attention = max(0, next.attention - dt / 30)
        }

        // Pursuit is a lease on the gaze, renewed by every pointer sample and never by anything
        // else. Running it down before the gaze step means the frame after the pointer stops is
        // already back to saccades — a face that kept sliding for a quarter-second after the
        // pointer parked would be drifting, not following.
        next.pursuit = max(0, next.pursuit - dt)
        next.fixation = max(0, next.fixation - dt)

        if let flight = next.saccade {
            let (remaining, gaze) = Saccade.stepped(flight, dt: dt)
            next.saccade = remaining
            next.gaze = gaze
            if remaining == nil, !input.reduceMotion {
                // Landing. The eye carries momentum into the stop, so the bigger the flight the
                // more it overshoots and settles — Vector's weight, on a spring rather than a
                // keyframe so a flight interrupted halfway never lands on a stale pose.
                let travel = min(1, (flight.to - flight.from).length)
                next.squash.velocity -= 2.5 * travel
            }
        } else {
            let aimed = aimedGaze(next, input: input, pose: pose)
            let offset = (aimed - next.gaze).length
            if next.pursuit > 0 {
                // The target is moving — it is the pointer. Eyes have a second system for this
                // and it is not the saccade: smooth pursuit, a continuous slide that keeps a
                // moving thing on the fovea. Firing saccades at it instead is what a face does
                // when it is stepping between fixations, and at 20 samples a second that reads
                // as a twitch rather than as following.
                if offset > Saccade.pursuitCapture {
                    // Outrun. A catch-up saccade, exactly as a real eye does when the target
                    // has moved further than the slide can cover.
                    next.saccade = Saccade.launch(from: next.gaze, to: aimed)
                } else {
                    next.gaze = Saccade.pursued(from: next.gaze, to: aimed, dt: dt)
                }
            } else if offset > Saccade.retargetThreshold {
                next.saccade = Saccade.launch(from: next.gaze, to: aimed)
            }
        }

        // The neck, chasing whatever the gaze ended up at this frame. After the gaze step, so
        // a saccade that landed this frame is already what the head is aiming for; before the
        // reduce-motion guard, because a lagging head is *less* motion than a snapping one and
        // switching the lag off would put the jump back.
        //
        // Critically damped: a neck that overshot its target and settled back would be a face
        // shaking its head at every glance.
        let neckTarget = HeadPose.share(
            gaze: GazePoint(x: min(1, max(-1, next.gaze.x)), y: min(1, max(-1, next.gaze.y))),
            turn: input.headTurn,
            tuning: input.headPose
        )
        next.headX = next.headX.stepped(
            toward: neckTarget.x,
            response: input.headPose.neckResponse,
            dt: dt
        )
        next.headY = next.headY.stepped(
            toward: neckTarget.y,
            response: input.headPose.neckResponse,
            dt: dt
        )

        guard !input.reduceMotion else {
            next.tremor = .ahead
            return next
        }

        // The wander and tremor clocks run through a flight rather than pausing for it. Pausing
        // would make how much they advanced depend on where the frame boundaries happened to
        // fall relative to the landing, which is exactly the long-step equivalence the parked
        // clock needs — and a 50ms flight is too short for the pause to be worth anything.

        // How much fidget is left at this drowsiness. Zero from `asleepAt` up — a sleeping
        // face is *still*, not still-but-slower.
        //
        // The countdowns below tick in real seconds and the pace is applied to each interval
        // as it is **drawn**. Scaling the tick instead would have been the obvious way round
        // and is wrong: the pace moves while the face goes under, so how far a countdown got
        // would depend on where the frame boundaries happened to fall — and the whole reason
        // this reducer chunks at all is that it must not.
        let pace = fidget(next.drowsiness.value)

        next.wander = max(0, next.wander - dt)
        if next.wander == 0 {
            if next.fixation > 0 {
                // The eyes are on the pointer, or on whatever a `look` pointed them at. The
                // wander clock still runs — it is what decides when the face gets bored once
                // the thing stops being interesting — but it does not get to yank the gaze off
                // it. Gated on the fixation and not on the pursuit: a pointer that has come to
                // rest is still what the user is at, and the slide's quarter-second lease was
                // short enough that a still mouse got the gaze taken back off it mid-turn.
                next.wander = Saccade.wanderInterval(
                    random: &random,
                    liveliness: input.liveliness,
                    rate: pose.wanderRate
                ) / max(pace, 0.001)
            } else if pace > 0 {
                next.target = Saccade.wanderTarget(
                    random: &random,
                    from: next.gaze,
                    liveliness: input.liveliness,
                    centring: pose.centring
                )
                next.wander = Saccade.wanderInterval(
                    random: &random,
                    liveliness: input.liveliness,
                    rate: pose.wanderRate
                ) / pace
            } else {
                // Asleep. No target, no random draw — just a look at the clock in a second, so
                // the gaze picks up again within a second of the face waking.
                next.wander = sleepRecheck
            }
        }

        // Drift is gated rather than scaled, for the same reason the countdowns are: it is
        // accumulated as an exact difference of two positions, and a varying multiplier on
        // that difference stops the sum being one.
        if pace > 0 {
            next.tremor = next.tremor
                + Saccade.driftOffset(elapsed: next.elapsed)
                - Saccade.driftOffset(elapsed: next.elapsed - dt)
        }
        next.tremorCountdown = max(0, next.tremorCountdown - dt)
        if next.tremorCountdown == 0 {
            if pace > 0 {
                next.tremor = Saccade.microsaccade(random: &random, accumulated: next.tremor)
                next.tremorCountdown = Saccade.tremorInterval(random: &random) / pace
            } else {
                next.tremorCountdown = sleepRecheck
            }
        }
        return next
    }

    private static func advanceBlink(
        _ state: EyesState,
        dt: TimeInterval,
        input: EyesInput,
        pose: MoodShape,
        random: inout SeededRandom
    ) -> EyesState {
        var next = state
        var blink = next.blink

        if let phase = blink.phase {
            let advanced = phase + dt
            if advanced >= Blink.closureDuration(blink) {
                blink.phase = nil
                blink.sinceLast = advanced - Blink.closureDuration(blink)
                if random.unit() < Blink.doubleChance {
                    blink.countdown = Blink.doubleGap(random: &random)
                } else {
                    blink.countdown = Blink.interval(
                        random: &random,
                        rate: pose.blinkRate,
                        liveliness: input.liveliness
                    )
                }
            } else {
                blink.phase = advanced
            }
            next.blink = blink
            return next
        }

        blink.sinceLast += dt
        // A shut eye does not blink. Past `asleepAt` the lids are already at the floor, so a
        // closure would be a hundred and thirty milliseconds of frames drawing nothing — the
        // single largest thing a sleeping face could be made to pay for.
        guard fidget(next.drowsiness.value) > 0 else {
            next.blink = blink
            return next
        }
        blink.countdown = max(0, blink.countdown - dt)
        if blink.countdown == 0 {
            if next.attention >= Blink.suppressAbove {
                blink.isPostponed = true
            } else {
                next.blink = started(blink, random: &random)
                return next
            }
        }
        next.blink = blink
        return next
    }

    private static func advanceSprings(
        _ state: EyesState,
        dt: TimeInterval,
        input: EyesInput,
        pose: MoodShape
    ) -> EyesState {
        var next = state
        let fast = next.emotion == .surprised || next.emotion == .laugh
        // Progress is always toward 1: the morph finishes, whatever it was toward. What
        // changed is where it is going, and that lives in `origin`/`destination`.
        next.emotionWeight = next.emotionWeight.stepped(
            toward: 1,
            response: fast ? 0.18 : 0.34,
            dt: dt
        )
        next.lid = next.lid.stepped(toward: pose.openness, response: 0.22, dt: dt)
        next.roll = next.roll.stepped(
            toward: rollTarget(pose: pose, state: next, input: input),
            response: 0.3,
            dt: dt
        )
        if input.reduceMotion {
            next.squash = next.squash.stepped(toward: 1, response: 0.3, dt: dt)
            next.shake = next.shake.stepped(toward: 0, response: 0.2, dt: dt)
        } else {
            // Damping below 1 is the point: this is the only spring in the app allowed to
            // overshoot, because squash without overshoot is a scale animation.
            next.squash = next.squash.stepped(
                toward: pose.squash + breath(next),
                response: 0.36,
                damping: 0.42,
                dt: dt
            )
            // Damped far under critical and slower than the squash: the laugh has to survive
            // three or four swings over about half a second, and anything tighter is a twitch.
            next.shake = next.shake.stepped(toward: 0, response: 0.32, damping: 0.12, dt: dt)
        }
        return next
    }

    /// Where the head roll spring is headed: the mood's fixed tilt, the gaze-following cock,
    /// and the strain of a look pressed past the socket — all scaled by the preference.
    private static func rollTarget(pose: MoodShape, state: EyesState, input: EyesInput) -> Double {
        let inSocket = min(1, max(-1, state.gaze.x))
        let excess = max(0, abs(state.gaze.x) - 1) * (state.gaze.x < 0 ? -1.0 : 1.0)
        // The head goes with the eyes. `rollGaze` used to be `curious`'s alone, and a face that
        // only tilts when it is being curious spends the rest of its life as a pair of eyes
        // sliding in a slot — the eye travel is a couple of points, the tilt is the movement you
        // actually read. Every mood gets this baseline; a mood's own `rollGaze` adds to it.
        let cock = headCock + pose.rollGaze
        return input.rollScale * (pose.roll + cock * inSocket + 0.6 * excess)
    }

    /// Baseline head-cock toward the gaze, in radians at full horizontal deflection — about 7°.
    /// Enough to read as a head turning; short of the 17° `curious` reaches when its own tilt is
    /// added on top, which is meant to look like a question.
    static let headCock: Double = 0.125

    // MARK: - The clock's question

    /// Whether anything is genuinely moving, and if not, how long the clock may sleep. The
    /// idle-cost budget (`docs/plans/2026-08-04_idle-and-capture-cost.md`) is the reason this
    /// is not simply `.running`: the face is at rest for almost all of its life, and a display
    /// link that keeps running for a 0.1° drift costs the same as one drawing a saccade.
    ///
    /// Where the gaze is actually trying to get to: the target, pulled back toward straight
    /// ahead by attention and by the centring moods — a face paying attention to something does
    /// not keep glancing away from it — and folded below the horizon.
    ///
    /// Shared by the step and by the parker on purpose. The parker has to ask the *same*
    /// question the step will answer next frame, or it can park in the gap between a target
    /// being chosen and the flight to it being launched — and the wake after that gap hands
    /// `Saccade.stepped` a `dt` longer than the whole flight, which lands it in one frame. That
    /// is a teleport, not a saccade, and it is what a face going back to centre in two jumps is.
    private static func aimedGaze(
        _ state: EyesState,
        input: EyesInput,
        pose: MoodShape
    ) -> GazePoint {
        let pull = min(1, max(0, state.attention) + max(0, pose.centring))
        return Saccade.grounded(
            (state.target * (1 - pull)).clamped(limit: 1 + input.gazeOverdrive)
        )
    }

    /// Whether the neck has arrived. Asked of both axes against the share the current gaze
    /// wants, which is the same target `step` gave the springs — so this cannot drift out of
    /// agreement with the thing it is watching.
    private static func headSettled(_ state: EyesState, input: EyesInput) -> Bool {
        let target = HeadPose.share(
            gaze: GazePoint(x: min(1, max(-1, state.gaze.x)), y: min(1, max(-1, state.gaze.y))),
            turn: input.headTurn,
            tuning: input.headPose
        )
        return state.headX.isSettled(at: target.x) && state.headY.isSettled(at: target.y)
    }

    /// Fixational drift is deliberately parkable. It moves the eye by well under a pixel per
    /// second, so playing it in one lump on the next wake is indistinguishable from animating
    /// it, and the microsaccade that follows is what the sleep is timed against.
    private static func activity(_ state: EyesState, input: EyesInput) -> EyesActivity {
        let drowsiness = state.drowsiness.value
        let pose = drowsed(blend(state), by: drowsiness)
        let target = drowsinessTarget(state, input: input)

        // **Only waking is worth frames.** Going under is a ramp measured in minutes — a
        // hundredth of a lid per second, invisible at any rate — so it plays at the poll rate
        // and costs nothing. Coming back up is 250ms and has to be seen, so it runs.
        let asleep = drowsiness >= asleepAt
        let waking = target < drowsiness - 0.002

        let moving = waking
            // A colour crossing is the one kind of motion that moves nothing. It still needs
            // every frame: a wash played at the sleeping face's one frame a second is four
            // steps, which is a cut with extra stages.
            || !state.tintWeight.isSettled(at: isTinted(state) ? 1 : 0)
            || state.saccade != nil
            // A flight that has been decided on but not launched yet — the wander clock sets a
            // target at the end of one step and the launch happens at the top of the next. Park
            // in between and that next step arrives with a whole second of `dt`, which consumes
            // the entire 50ms flight in one frame. The eye does not saccade there, it appears
            // there.
            || (!asleep
                && (state.gaze - aimedGaze(state, input: input, pose: pose)).length
                    > Saccade.retargetThreshold)
            // Pursuit is the one gaze motion that is not a flight, and it is a slide: it has to
            // be drawn every frame or it is played back as the 50ms staircase the pointer
            // channel emits, which is the thing pursuit exists to smooth out. It lasts a quarter
            // of a second past the last sample, and a hand on the mouse is not an idle machine.
            || state.pursuit > 0
            || state.blink.phase != nil
            || !state.emotionWeight.isSettled(at: 1)
            || !state.lid.isSettled(at: pose.openness)
            // The breath moves the squash spring for as long as the face is under, so asking
            // it to settle would be asking a sleeping face to run at 60fps forever. It is
            // drawn at the poll rate instead, which is what a ten-second swell needs.
            || (!asleep && !state.squash.isSettled(at: input.reduceMotion ? 1 : pose.squash))
            || !state.roll.isSettled(at: rollTarget(pose: pose, state: state, input: input))
            // The neck outlasts the saccade that started it by a good half second, and a park
            // in the middle of a turn is the jump this spring exists to remove, played late.
            || !headSettled(state, input: input)
            || !state.shake.isSettled(at: 0)
        if moving { return .running }

        var sleep = maxPark
        if state.blink.phase == nil, !state.blink.isPostponed, !asleep {
            sleep = min(sleep, state.blink.countdown)
        }
        if state.emotionHold > 0 {
            sleep = min(sleep, state.emotionHold)
        }
        if let countdown = state.vigilCountdown, countdown > 0 {
            sleep = min(sleep, countdown)
        }
        if let hold = state.tintHold, hold > 0 {
            sleep = min(sleep, hold)
        }
        // Neither clock does anything while the face is under — the fidget is off from
        // `asleepAt` up — so a sleeping face must not wake for them. They are timers of the same
        // period as the idle poll below and a different phase, and a wake for each is twice the
        // one-frame-a-second the idle budget is written against.
        if !input.reduceMotion, !asleep {
            sleep = min(sleep, state.wander, state.tremorCountdown)
        }
        // The idle poll. Whatever else is scheduled, a face that is under or on its way there
        // has to look at the clock often enough to notice a keystroke — this is the whole cost
        // of sleeping, and it is one frame a second.
        if drowsiness > 0.001 || target > 0 {
            sleep = min(sleep, sleepPark)
        }
        return .park(until: max(sleep, maxChunk))
    }

    /// One surface's colour: the preference, crossed however far toward the tint the weight
    /// has got. A tint that names no colour for this surface leaves it alone, which is what
    /// makes `--band` and the eyes independent without either having to mention the other.
    private static func tinted(_ base: UInt32, with tint: UInt32?, by weight: Double) -> UInt32 {
        guard let tint else { return base }
        return EyeTint.blend(base, tint, weight)
    }

    // MARK: - Render

    /// The state, resolved into two eyes the renderer can draw.
    ///
    /// `sleep` is taken only for its `dimFloor` — how dark a sleeping face goes is a
    /// preference, and the alternative was storing a copy of it in the state where it could
    /// disagree with the one the reducer stepped against.
    static func render(
        _ state: EyesState,
        sleep: SleepCurve = SleepCurve(),
        palette: EyePalette = EyePalette(),
        headTurn: Double = 0,
        head: HeadPose.Tuning = HeadPose.defaults
    ) -> EyesRender {
        let drowsiness = min(1, max(0, state.drowsiness.value))
        let pose = drowsed(blend(state), by: drowsiness)
        let blinkFactor = Blink.openness(state.blink)
        // The lid spring is allowed past 1 — that is how `alert` and `surprised` get their
        // wide eyes — but `openness` is a 0-1 aperture by contract, so anything over 1 comes
        // out as height on the eye box instead. A wide eye is a taller eye, not a lid that
        // opens further than shut-to-open. The floor is bloub's: a shut eye is a 6% sliver,
        // never a zero-height path that pops out of the picture.
        let openness = opennessFloor
            + (1 - opennessFloor) * min(1, max(0, state.lid.value)) * blinkFactor
        let wide = 1 + max(0, state.lid.value - 1)
        let squash = max(0.2, state.squash.value)
        // Volume, roughly: a squashed eye spreads and a stretched one narrows. Half the
        // vertical change, because a notch is wide and the full conjugate reads as a wobble.
        let spread = 1 + (1 - squash) * 0.45

        // A look pressed past the socket. The position clamps at the socket edge — the eyes
        // cannot leave the wing — and the excess becomes strain: the boxes lean into the
        // direction they cannot travel, which is what reads as looking at the far corner.
        let excessX = max(0, abs(state.gaze.x) - 1)
        let excessY = max(0, abs(state.gaze.y) - 1)
        let inSocket = GazePoint(
            x: min(1, max(-1, state.gaze.x)),
            y: min(1, max(-1, state.gaze.y))
        )
        // The head is wherever its spring has got to — not where this gaze would like it, which
        // is the whole point: the neck lags the eyes. `headTurn` and the tuning are still taken
        // because a share of zero has to draw the flat picture on the frame the slider reaches
        // zero, rather than on the frame the spring finishes unwinding.
        let neck = headTurn > 0
            ? GazePoint(x: state.headX.value, y: state.headY.value)
            : .ahead
        let (yaw, pitch) = HeadPose.angles(share: neck, tuning: head)
        // What the head has not taken, the eyes hold. `offset` keeps its meaning and its units,
        // so the socket clamp above and the strain below both still apply to it unchanged — a
        // `look` past the socket leans the boxes, it does not spin the head further.
        let offset = HeadPose.residual(gaze: inSocket, head: neck) + state.tremor
        let strainX = (1 + 0.35 * excessX) * max(0.7, 1 - 0.25 * excessY)
        let strainY = (1 + 0.35 * excessY) * max(0.7, 1 - 0.25 * excessX)

        func eye(_ side: HeadPose.Side) -> EyesRender.Eye {
            let projected = HeadPose.project(yaw: yaw, pitch: pitch, side: side, tuning: head)
            // Foreshortening is geometry and squash is character, so the squash multiplies the
            // foreshortened box rather than the other way round. Same number either way for
            // scalars; the order is here so the next term lands on the right side of it.
            return EyesRender.Eye(
                offset: offset,
                scaleX: projected.scaleX * spread * strainX,
                scaleY: projected.scaleY * squash * wide * strainY,
                openness: openness,
                smile: pose.smile,
                wedge: pose.wedge,
                droop: pose.droop,
                radius: 0.42,
                depth: projected.depth,
                opacity: projected.opacity
            )
        }

        return EyesRender(
            left: eye(.left),
            right: eye(.right),
            shake: state.shake.value,
            roll: state.roll.value,
            yaw: yaw,
            pitch: pitch,
            head: head,
            // `pose.glow` is already drained by the drowsiness; attention is drained here, so
            // a face that went under holding an unclosed `attention` still goes dark.
            glow: min(1, max(pose.glow, state.attention * 0.85 * (1 - drowsiness))),
            dim: 1 - drowsiness * (1 - sleep.dimFloor),
            eyeHex: tinted(palette.eyes, with: state.tint?.eyes, by: state.tintWeight.value),
            bandHex: tinted(palette.band, with: state.tint?.band, by: state.tintWeight.value)
        )
    }
}
