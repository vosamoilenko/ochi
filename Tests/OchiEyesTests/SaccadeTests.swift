import Foundation
import Testing

@testable import OchiEyes

/// The main sequence and the ballistic rule. Both are claims about numbers, which is the whole
/// reason the movement model is a pure function: a face that flicks correctly and one that
/// slides differ by these two facts and by nothing a screenshot would show.
@Suite struct SaccadeMainSequenceTests {
    /// Duration is affine in amplitude: 21ms of fixed cost plus 2.2ms per degree. Pinned to a
    /// millisecond because this relation is the difference between eyes that flick and eyes
    /// that move at one speed regardless of how far they are going.
    @Test func durationFollowsTheMainSequence() {
        for amplitude in [0.0, 1, 2, 5, 10, 20, 30] {
            let expected = 0.021 + 0.0022 * amplitude
            #expect(abs(Saccade.duration(degrees: amplitude) - expected) < 0.001)
        }
    }

    @Test func durationIsMonotonicInAmplitude() {
        let amplitudes = stride(from: 0.0, through: 30.0, by: 0.5)
        var previous = -1.0
        for amplitude in amplitudes {
            let duration = Saccade.duration(degrees: amplitude)
            #expect(duration > previous)
            previous = duration
        }
    }

    /// The headline number: a 20° shift is a 65ms flight. Measured through `GazePoint`, so this
    /// also pins the face-units-to-degrees conversion the rest of the model depends on.
    @Test func twentyDegreesTakesAboutSixtyFiveMilliseconds() {
        let half = 20 / GazePoint.halfFieldDegrees / 2
        let flight = Saccade.launch(from: GazePoint(x: -half, y: 0), to: GazePoint(x: half, y: 0))
        #expect(abs(flight.duration - 0.065) < 0.002)
    }

    /// Peak velocity rising with amplitude is the other half of the main sequence, and it comes
    /// out of the profile for free rather than being a second table to keep in step.
    @Test func peakVelocityRisesWithAmplitude() {
        var previous = 0.0
        for amplitude in [1.0, 2, 5, 10, 20, 30] {
            let peak = Saccade.peakVelocity(degrees: amplitude)
            #expect(peak > previous)
            previous = peak
        }
        // Real 10° saccades peak in the mid-hundreds of degrees per second.
        #expect(Saccade.peakVelocity(degrees: 10) > 350)
        #expect(Saccade.peakVelocity(degrees: 10) < 600)
    }

    /// The skew is the point. A symmetric profile is an ease-in-out, and an ease-in-out is what
    /// makes a saccade read as a tween.
    @Test func velocityPeaksAtFortyPercentThrough() {
        let h = 0.001
        var best = 0.0
        var bestVelocity = 0.0
        for i in 1..<1000 {
            let t = Double(i) / 1000
            let velocity = (Saccade.progress(t + h) - Saccade.progress(t - h)) / (2 * h)
            if velocity > bestVelocity {
                bestVelocity = velocity
                best = t
            }
        }
        #expect(abs(best - 0.4) < 0.01)
    }

    @Test func progressSpansTheWholeFlightAndOnlyMovesForward() {
        #expect(Saccade.progress(0) == 0)
        #expect(abs(Saccade.progress(1) - 1) < 1e-9)
        #expect(Saccade.progress(-1) == 0)
        #expect(abs(Saccade.progress(2) - 1) < 1e-9)
        var previous = -1.0
        for i in 0...200 {
            let p = Saccade.progress(Double(i) / 200)
            #expect(p >= previous)
            previous = p
        }
    }
}

@Suite struct SaccadeBallisticTests {
    /// Ballistic: a target arriving mid-flight is queued, not steered into. Without this the
    /// eyes bend toward every new target and the whole thing reads as a cursor following a mouse.
    @Test func aTargetArrivingMidFlightDoesNotChangeWhereThisOneLands() throws {
        var random = SeededRandom(seed: 1)
        var state = EyesState()
        state = EyeReducer.step(
            state,
            input: EyesInput(dt: 1.0 / 240, events: [.look(GazePoint(x: 0.8, y: 0))], liveliness: 0),
            random: &random
        ).0
        let launched = try #require(state.saccade)

        state = EyeReducer.step(
            state,
            input: EyesInput(dt: 1.0 / 240, events: [.look(GazePoint(x: -0.9, y: 0.3))], liveliness: 0),
            random: &random
        ).0
        let steered = try #require(state.saccade)
        #expect(steered.to == launched.to)
        #expect(steered.duration == launched.duration)
        #expect(state.target == GazePoint(x: -0.9, y: 0.3))

        // Run until the first flight is over and check where it actually put the eye. The queued
        // target only gets a flight of its own afterwards.
        while let flight = state.saccade, flight.to == launched.to {
            state = EyeReducer.step(state, input: EyesInput(dt: 1.0 / 240, liveliness: 0), random: &random).0
        }
        #expect(abs(state.gaze.x - 0.8) < 1e-9)
        #expect(abs(state.gaze.y) < 1e-9)
        // Grounded on the way out: every aim is folded below the horizon, so the queued flight
        // lands at the target's mirror rather than at the raw point that was asked for.
        let queued = try #require(state.saccade)
        #expect(queued.to == GazePoint(x: -0.9, y: -0.3))
    }

    /// A flight is a function of elapsed rather than an accumulation, so the frame rate cannot
    /// change where it lands or how long it takes.
    @Test func flightPositionDoesNotDependOnFrameRate() {
        let flight = Saccade.launch(from: .ahead, to: GazePoint(x: 1, y: 0.4))
        func run(step: TimeInterval) -> GazePoint {
            var current: SaccadeState? = flight
            var gaze = GazePoint.ahead
            while let f = current {
                (current, gaze) = Saccade.stepped(f, dt: step)
            }
            return gaze
        }
        #expect(run(step: 0.001) == run(step: 0.02))
        #expect(run(step: 0.001) == flight.to)
    }
}

@Suite struct SaccadeFixationTests {
    /// Idle targets are biased small and toward centre. A uniform draw over the square sends the
    /// eyes to a corner as often as to the middle, which reads as a machine picking coordinates.
    @Test func wanderTargetsAreBiasedSmallAndTowardCentre() {
        var random = SeededRandom(seed: 7)
        var amplitudes: [Double] = []
        var centred = 0
        for _ in 0..<2000 {
            let target = Saccade.wanderTarget(
                random: &random,
                from: .ahead,
                liveliness: 1,
                centring: 0
            )
            if target == .ahead { centred += 1 }
            amplitudes.append(target.length)
        }
        let sorted = amplitudes.sorted()
        let median = sorted[sorted.count / 2]
        #expect(median < 0.2)
        #expect(sorted.last! > 0.5, "the occasional large excursion has to happen")
        #expect(Double(centred) / 2000 > 0.2, "a third of shifts are a return to centre")
        #expect(Double(centred) / 2000 < 0.45)
    }

    @Test func wanderRateScalesWithLivelinessAndMood() {
        func meanInterval(liveliness: Double, rate: Double) -> Double {
            var random = SeededRandom(seed: 5)
            var total = 0.0
            for _ in 0..<3000 {
                total += Saccade.wanderInterval(random: &random, liveliness: liveliness, rate: rate)
            }
            return total / 3000
        }
        #expect(meanInterval(liveliness: 1, rate: 1) < meanInterval(liveliness: 0, rate: 1))
        #expect(meanInterval(liveliness: 0.6, rate: 2) < meanInterval(liveliness: 0.6, rate: 1))
    }

    /// Microsaccades are 0.2-0.5° and corrective. The second half matters more: without the bias
    /// against accumulated drift the offset is a random walk that pins itself to the limit.
    @Test func microsaccadesAreSmallAndPullBackTowardCentre() {
        var random = SeededRandom(seed: 3)
        var accumulated = GazePoint.ahead
        var worst = 0.0
        for _ in 0..<4000 {
            let next = Saccade.microsaccade(random: &random, accumulated: accumulated)
            let degrees = (next - accumulated).length * GazePoint.halfFieldDegrees
            #expect(degrees > 0.19)
            #expect(degrees < 0.51)
            accumulated = next
            worst = max(worst, accumulated.length)
        }
        #expect(worst <= Saccade.tremorLimit + 1e-9)
        #expect(accumulated.length * GazePoint.halfFieldDegrees < 0.6)
    }

    /// One to two a second, jittered. Evenly spaced microsaccades are a vibration.
    @Test func microsaccadesArriveOneOrTwoPerSecond() {
        var random = SeededRandom(seed: 11)
        var intervals: [Double] = []
        for _ in 0..<2000 { intervals.append(Saccade.tremorInterval(random: &random)) }
        let mean = intervals.reduce(0, +) / Double(intervals.count)
        #expect(mean > 0.5 && mean < 1.0)
        #expect(intervals.min()! >= 0.5)
        #expect(intervals.max()! <= 1.0)
        #expect(Set(intervals.map { Int($0 * 1000) }).count > 100, "not a fixed cadence")
    }
}
