import Foundation

// Vector arithmetic on gaze points. Local rather than on the contract type, because nothing
// outside the movement model needs to add two gazes together and the contract is shared.
extension GazePoint {
    static func + (a: GazePoint, b: GazePoint) -> GazePoint { GazePoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: GazePoint, b: GazePoint) -> GazePoint { GazePoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: GazePoint, k: Double) -> GazePoint { GazePoint(x: a.x * k, y: a.y * k) }

    var length: Double { (x * x + y * y).squareRoot() }

    /// Unit vector, or straight ahead when there is no direction to normalise.
    var unit: GazePoint {
        let l = length
        return l < 1e-9 ? .ahead : self * (1 / l)
    }
}

/// How the eyes get from one place to another, and what they do when they are not going
/// anywhere. Everything here is a pure function of a state plus a random draw, so a claim
/// about a distribution — how long a 20° flight takes, how often a microsaccade lands — is a
/// claim a test can make in a millisecond.
enum Saccade {
    // MARK: - Main sequence

    /// Flight time for an amplitude in degrees of visual angle. This is the main sequence, the
    /// one relation every real saccade obeys: duration is affine in amplitude, roughly
    /// 21ms of fixed cost plus 2.2ms per degree, so a 20° shift takes about 65ms and a 2°
    /// correction takes about 25ms. Getting this wrong in either direction is what makes
    /// synthetic eyes read as animated rather than alive — a constant duration makes small
    /// shifts crawl, and a constant speed makes large ones take a quarter of a second.
    static func duration(degrees amplitude: Double) -> TimeInterval {
        0.021 + 0.0022 * max(0, amplitude)
    }

    /// Fraction of the flight covered at normalised time `t`. Not linear and not symmetric:
    /// real saccades reach peak velocity about 40% of the way through and decelerate over the
    /// longer remainder. This is the Beta(3,4) CDF, whose derivative `60·t²(1-t)³` peaks at
    /// exactly t = 0.4 — and since displacement is amplitude times this curve over a duration
    /// that is affine in amplitude, peak velocity rises with amplitude on its own, which is
    /// the other half of the main sequence.
    static func progress(_ t: Double) -> Double {
        let u = min(1, max(0, t))
        let u2 = u * u
        let u3 = u2 * u
        return u3 * (20 - 45 * u + 36 * u2 - 10 * u3)
    }

    /// Peak angular velocity in degrees per second, for the tests that assert the main
    /// sequence's velocity half. `60·(0.4)²(0.6)³ = 2.0736` is the profile's peak in units of
    /// mean speed.
    static func peakVelocity(degrees amplitude: Double) -> Double {
        2.0736 * amplitude / duration(degrees: amplitude)
    }

    /// Launch a flight. Ballistic from here: `from`, `to` and `duration` are fixed for the
    /// whole flight and no later target can steer it, because a saccade that bends mid-flight
    /// is a slide, and a slide is the thing that makes eyes look like a cursor.
    static func launch(from: GazePoint, to: GazePoint) -> SaccadeState {
        SaccadeState(from: from, to: to, duration: duration(degrees: from.degrees(to: to)))
    }

    /// Advance a flight. Returns `nil` for the flight once it has landed, and the gaze the eye
    /// is at either way. The position is a function of total elapsed rather than an
    /// accumulation, so a 1s step and sixty 16ms steps land on the same point exactly.
    static func stepped(_ flight: SaccadeState, dt: TimeInterval) -> (SaccadeState?, GazePoint) {
        var next = flight
        next.elapsed += dt
        if next.isDone { return (nil, flight.to) }
        let p = progress(next.elapsed / max(next.duration, 1e-6))
        return (next, flight.from + (flight.to - flight.from) * p)
    }

    /// Whether a target is far enough from where the eyes already point to be worth a flight.
    /// Below this the correction would be smaller than the microsaccades already happening,
    /// so launching one costs a wake-up and buys nothing visible.
    static let retargetThreshold: Double = 0.035

    /// Fold a gaze downward. **The face is a notch: it lives on the top edge of the display, and
    /// there is nothing above it to look at.** Every real target — pointer, window, dock, the
    /// person — is below, so an upward gaze is not a glance at something, it is a pair of eyes
    /// rolling back. What varies is *how far* down, not whether.
    ///
    /// A fold rather than a clamp, so an upward wander draw becomes a downward one of the same
    /// amplitude instead of collapsing onto the horizon — clamping made the idle face spend half
    /// its draws staring dead ahead, which is stiller than it was before.
    static func grounded(_ gaze: GazePoint) -> GazePoint {
        GazePoint(x: gaze.x, y: -abs(gaze.y))
    }

    // MARK: - Smooth pursuit

    /// How long one pointer sample keeps the eye in pursuit. The pointer channel reports at 20Hz,
    /// so this is several samples' worth of grace: it holds through a gap in the stream, and it
    /// runs out a quarter of a second after the pointer actually stops, which is when a moving
    /// target has become a fixation again.
    static let pursuitHold: TimeInterval = 0.25

    /// How long a pointer keeps the *fixation* after it stops moving — as opposed to
    /// `pursuitHold`, which is how long it keeps the *slide*. A pointer that has parked is still
    /// the thing the user is at, and a face that looked at it and then wandered off a quarter of
    /// a second later was not restrained, it was distracted. Long enough to be a fixation and
    /// short enough that a mouse left alone stops owning the gaze — a face that never wanders is
    /// a cursor with eyelids.
    static let fixationHold: TimeInterval = 2.5

    /// Past this offset the eye gives up on sliding and flies. Real pursuit has a limited
    /// velocity and a *catch-up saccade* is what happens when the target outruns it — a pointer
    /// flung across the display, or the first sample after the eye was looking somewhere else.
    static let pursuitCapture: Double = 0.3

    /// Time constant of the slide, in seconds. Small enough that the eye is not visibly towed
    /// behind the pointer, large enough that the 50ms staircase coming out of the channel is
    /// smoothed into one continuous movement.
    static let pursuitTau: TimeInterval = 0.08

    /// Follow a moving target. Exponential approach rather than a spring, for the reason
    /// everything else here is a closed form: `1 - e^(-dt/τ)` composes exactly, so a 1s step
    /// after a park lands exactly where sixty frames would have, and there is no velocity to
    /// carry an overshoot the eye never had.
    ///
    /// The lag is the point. A gaze pinned to the pointer is a cursor with eyelids; a gaze
    /// that trails it by a few hundredths of a second is something watching it.
    static func pursued(from: GazePoint, to: GazePoint, dt: TimeInterval) -> GazePoint {
        let k = 1 - Foundation.exp(-max(0, dt) / pursuitTau)
        return from + (to - from) * k
    }

    // MARK: - Idle wander

    /// Seconds until the next idle gaze shift. Lognormal rather than uniform for the same
    /// reason as the blink interval: uniform intervals read as a metronome, and real fixation
    /// durations are right-skewed — mostly around a second, occasionally five.
    static func wanderInterval(
        random: inout SeededRandom,
        liveliness: Double,
        rate: Double
    ) -> TimeInterval {
        let scale = max(0.15, rate * (0.45 + 1.1 * max(0, min(1, liveliness))))
        let draw = Foundation.exp(Foundation.log(2.2) + 0.6 * random.normal())
        return max(0.35, min(9, draw) / scale)
    }

    /// Where the idle gaze goes next. Deliberately not uniform over the square: most real gaze
    /// shifts are small and near where the eyes already were, so the amplitude is a folded
    /// normal biased small, one draw in twelve is a genuine excursion to the edge, and one in
    /// three is a return to centre — which is what keeps the gaze from random-walking into a
    /// corner and staying there.
    static func wanderTarget(
        random: inout SeededRandom,
        from current: GazePoint,
        liveliness: Double,
        centring: Double
    ) -> GazePoint {
        let reach = max(0, min(1, liveliness)) * (1 - max(0, min(1, centring)))
        if random.unit() < 0.32 { return .ahead }
        let amplitude: Double
        if random.unit() < 0.08 {
            amplitude = 0.6 + 0.4 * random.unit()
        } else {
            amplitude = min(0.55, abs(random.normal()) * 0.24)
        }
        let angle = random.unit() * 2 * .pi
        // The face is a notch: it is far wider than it is tall, so vertical travel has to be
        // compressed or the eyes spend half their time looking at their own eyelids.
        let offset = GazePoint(
            x: Foundation.cos(angle) * amplitude,
            y: Foundation.sin(angle) * amplitude * 0.5
        )
        return (current * 0.35 + offset * reach).clamped
    }

    // MARK: - Fixational tremor

    /// Where slow ocular drift has carried the eye by this moment, in gaze units. Two slow
    /// sinusoids at incommensurable periods, so the eye never retraces the same path — a
    /// periodic drift is visible as a twitch on a loop, and the whole point of drift is that
    /// you cannot see it happening, only that the face is not frozen.
    ///
    /// A position rather than a velocity, so the reducer can add the exact difference across a
    /// step instead of integrating one. That is what makes a 1s step after a park land on the
    /// same drift as sixty frames would have, to the last bit, rather than within an epsilon.
    /// The amplitudes are about 0.14° and 0.12°, which is the measured envelope for drift.
    static func driftOffset(elapsed: TimeInterval) -> GazePoint {
        GazePoint(
            x: 0.009 * Foundation.sin(2 * .pi * elapsed / 2.9),
            y: 0.008 * Foundation.sin(2 * .pi * elapsed / 4.3 + 1.1)
        )
    }

    /// Largest fixational offset allowed, in gaze units. `GazePoint.halfFieldDegrees` makes
    /// this about 0.6° — past that it stops being fixation and starts being a lazy eye.
    static let tremorLimit: Double = 0.04

    /// One microsaccade. Amplitude 0.2-0.5° because that is the measured range, and direction
    /// biased against wherever the drift has already carried the eye: microsaccades are
    /// corrective, and without that bias the accumulated offset is a random walk that ends up
    /// pinned to `tremorLimit` and looks like a squint.
    static func microsaccade(random: inout SeededRandom, accumulated: GazePoint) -> GazePoint {
        let degrees = 0.2 + 0.3 * random.unit()
        let amplitude = degrees / GazePoint.halfFieldDegrees
        let angle = random.unit() * 2 * .pi
        let scatter = GazePoint(x: Foundation.cos(angle), y: Foundation.sin(angle))
        let corrective = accumulated.unit * -1
        let direction = (corrective * 0.7 + scatter * 0.3).unit
        let next = accumulated + direction * amplitude
        let l = next.length
        return l > tremorLimit ? next * (tremorLimit / l) : next
    }

    /// Seconds until the next microsaccade. One to two per second is the measured rate, and
    /// the jitter matters: evenly spaced microsaccades are a vibration, not a fixation.
    static func tremorInterval(random: inout SeededRandom) -> TimeInterval {
        0.5 + 0.5 * random.unit()
    }
}
