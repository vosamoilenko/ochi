import Foundation
import Testing

@testable import OchiEyes

/// Counts closures over a simulated stretch of time. Every claim about the blink rate is a claim
/// about a distribution, so the only honest way to make one is to run the minutes.
private func blinkStarts(
    seed: UInt64,
    minutes: Double,
    fps: Double = 60,
    events: (Int) -> [EyesEvent] = { _ in [] },
    liveliness: Double = 0.6,
    reduceMotion: Bool = false
) -> [BlinkState] {
    var random = SeededRandom(seed: seed)
    var state = EyesState()
    var starts: [BlinkState] = []
    let dt = 1 / fps
    var wasOpen = true
    for frame in 0..<Int(minutes * 60 * fps) {
        let input = EyesInput(
            dt: dt,
            events: events(frame),
            liveliness: liveliness,
            reduceMotion: reduceMotion
        )
        state = EyeReducer.step(state, input: input, random: &random).0
        if wasOpen, state.blink.phase != nil { starts.append(state.blink) }
        wasOpen = state.blink.phase == nil
    }
    return starts
}

@Suite struct BlinkRateTests {
    /// A resting face blinks 15-20 times a minute. Ten simulated minutes on five seeds, because
    /// one minute of a right-skewed interval distribution says nothing.
    @Test func restingRateIsFifteenToTwentyPerMinute() {
        for seed in [1, 7, 42, 99, 1234] as [UInt64] {
            let perMinute = Double(blinkStarts(seed: seed, minutes: 10).count) / 10
            #expect(perMinute >= 15, "seed \(seed) blinked \(perMinute)/min")
            #expect(perMinute <= 20, "seed \(seed) blinked \(perMinute)/min")
        }
    }

    /// Lognormal, not uniform. The spread is what gives the bursty-then-quiet pattern a real face
    /// has; a uniform draw would put almost nothing in the tails.
    @Test func intervalsAreRightSkewedAndRespectTheRefractoryFloor() {
        var random = SeededRandom(seed: 5)
        var intervals: [Double] = []
        for _ in 0..<5000 {
            intervals.append(Blink.interval(random: &random, rate: 1, liveliness: 0.6))
        }
        #expect(intervals.min()! >= Blink.refractory)
        let mean = intervals.reduce(0, +) / Double(intervals.count)
        let sorted = intervals.sorted()
        let median = sorted[sorted.count / 2]
        #expect(mean > median, "a right-skewed distribution has its mean above its median")
        #expect(sorted.last! > 6, "the quiet stretches have to happen")
    }

    /// Tired blinks nearly twice as often, alert almost not at all. The mood table's `blinkRate`
    /// is the only thing that moves this, so a mood that forgets to set it is visibly wrong.
    @Test func moodMovesTheRate() {
        func count(_ emotion: Emotion) -> Int {
            blinkStarts(seed: 4, minutes: 5, events: { frame in
                frame == 0 ? [.emote(emotion, intensity: 1, hold: 600)] : []
            }).count
        }
        #expect(count(.tired) > count(.neutral))
        #expect(count(.alert) < count(.neutral))
        #expect(count(.focused) < count(.neutral))
    }

    /// Liveliness at zero is a calmer face, not a frozen one.
    @Test func livelinessMovesTheRate() {
        let calm = blinkStarts(seed: 8, minutes: 5, liveliness: 0).count
        let lively = blinkStarts(seed: 8, minutes: 5, liveliness: 1).count
        #expect(lively > calm)
        #expect(calm > 0)
    }

    /// Doubles are the one exception to the refractory floor, and they have to actually happen —
    /// a rate that is exactly one number is a machine ticking.
    @Test func someBlinksComeInPairs() {
        var random = SeededRandom(seed: 6)
        var state = EyesState()
        var gaps: [Double] = []
        var sinceStart = 0.0
        var wasOpen = true
        for _ in 0..<Int(20 * 60 * 60) {
            state = EyeReducer.step(state, input: EyesInput(dt: 1.0 / 60), random: &random).0
            sinceStart += 1.0 / 60
            if wasOpen, state.blink.phase != nil {
                gaps.append(sinceStart)
                sinceStart = 0
            }
            wasOpen = state.blink.phase == nil
        }
        let doubles = gaps.filter { $0 < Blink.refractory }
        #expect(!doubles.isEmpty, "no double blink in twenty minutes")
        #expect(Double(doubles.count) / Double(gaps.count) < 0.12, "doubles are rare, not the rule")
    }
}

@Suite struct BlinkClosureTests {
    /// A closure is 100-150ms end to end. Faster is a flicker, slower is a face falling asleep.
    @Test func everyClosureIsInsideItsEnvelope() {
        for blink in blinkStarts(seed: 21, minutes: 10) {
            let total = Blink.closureDuration(blink)
            #expect(total >= 0.1, "closure of \(total)s is a flicker")
            #expect(total <= 0.15, "closure of \(total)s is a doze")
        }
    }

    /// Asymmetric, always. The lid falls under a muscle release and is lifted back more slowly,
    /// and that asymmetry is the entire difference between a blink and a flash.
    @Test func theLidFallsFasterThanItLifts() {
        let starts = blinkStarts(seed: 22, minutes: 10)
        #expect(!starts.isEmpty)
        for blink in starts {
            #expect(blink.down < blink.up, "down \(blink.down) up \(blink.up)")
        }
    }

    /// Sampled per blink rather than fixed, so no two blinks are the same blink.
    @Test func closureDurationsVaryPerBlink() {
        let totals = Set(blinkStarts(seed: 23, minutes: 5).map { Int(Blink.closureDuration($0) * 10000) })
        #expect(totals.count > 20)
    }

    /// The lid shuts at the crossover and is wide at both ends. Anything else means the renderer
    /// draws a lid that jumps at the moment the blink reverses.
    @Test func opennessShutsAtTheCrossoverAndOpensAtBothEnds() {
        let blink = BlinkState(phase: 0, down: 0.05, up: 0.09)
        #expect(Blink.openness(blink) == 1)
        var shut = blink
        shut.phase = 0.05
        #expect(Blink.openness(shut) < 0.001)
        var reopened = blink
        reopened.phase = 0.14
        #expect(Blink.openness(reopened) > 0.999)
        #expect(Blink.openness(BlinkState()) == 1, "lids not moving means wide open")
    }
}

@Suite struct BlinkAttentionTests {
    /// Suppression while concentrating is a real reflex, and it is the cheapest way the face has
    /// of saying it is busy.
    @Test func sustainedAttentionPostponesTheBlink() {
        var random = SeededRandom(seed: 31)
        var state = EyesState(blink: BlinkState(countdown: 0.5))
        state = EyeReducer.step(
            state,
            input: EyesInput(dt: 1.0 / 60, events: [.attention(0.9)]),
            random: &random
        ).0
        for _ in 0..<600 {
            state = EyeReducer.step(state, input: EyesInput(dt: 1.0 / 60), random: &random).0
            #expect(state.blink.phase == nil, "a blink got through ten seconds of attention")
        }
        #expect(state.blink.isPostponed)
    }

    /// And the rebound: the held blink fires the moment attention drops. Suppression plus rebound
    /// is what reads as "it was concentrating" with no words on screen.
    @Test func theHeldBlinkReboundsWhenAttentionDrops() {
        var random = SeededRandom(seed: 32)
        var state = EyesState(blink: BlinkState(countdown: 0.5))
        state = EyeReducer.step(
            state,
            input: EyesInput(dt: 1.0 / 60, events: [.attention(0.9)]),
            random: &random
        ).0
        for _ in 0..<180 {
            state = EyeReducer.step(state, input: EyesInput(dt: 1.0 / 60), random: &random).0
        }
        #expect(state.blink.isPostponed)

        state = EyeReducer.step(
            state,
            input: EyesInput(dt: 1.0 / 60, events: [.attention(0)]),
            random: &random
        ).0
        #expect(state.blink.phase != nil, "the rebound has to land on the very next frame")
        #expect(!state.blink.isPostponed)
    }

    /// `blinkNow` outranks the schedule, because a channel that has just seen something worth
    /// blinking at should not have to wait out a countdown.
    @Test func blinkNowFiresImmediately() {
        var random = SeededRandom(seed: 33)
        var state = EyesState(blink: BlinkState(countdown: 30))
        state = EyeReducer.step(
            state,
            input: EyesInput(dt: 1.0 / 60, events: [.blinkNow]),
            random: &random
        ).0
        #expect(state.blink.phase != nil)
    }

    /// Reduced motion is not a dead face. Tremor and wander go; blinks stay, at the same rate.
    @Test func reducedMotionKeepsBlinking() {
        let normal = blinkStarts(seed: 34, minutes: 5).count
        let reduced = blinkStarts(seed: 34, minutes: 5, reduceMotion: true).count
        #expect(reduced > 0)
        #expect(abs(Double(normal - reduced)) < Double(normal) * 0.25)
    }
}
