import Foundation

/// The blink scheduler: a clock with a refractory period, a suppression rule and a rebound.
/// Pure, so "this face blinks 15-20 times a minute" is a test that runs ten simulated minutes
/// and not a thing somebody watched once.
enum Blink {
    // MARK: - Rate

    /// Mean seconds between blinks at rate 1. A resting human is 15-20 blinks per minute, so
    /// the whole cycle — interval plus the ~0.13s closure — has to average about 3.5s. The
    /// draw below is lognormal about this median, which lands the mean a shade higher.
    static let medianInterval: TimeInterval = 2.95

    /// Shortest gap the scheduler will draw. Two blinks inside two seconds is a twitch, not a
    /// blink rate, and the lognormal's left tail produces them often enough to notice. Double
    /// blinks are the deliberate exception and bypass this.
    static let refractory: TimeInterval = 2

    /// Seconds until the next blink. Lognormal because inter-blink intervals really are:
    /// uniform intervals read as a metronome, while a right-skewed draw gives the bursty-then-
    /// quiet pattern that a real face has. σ = 0.55 is enough spread to feel unplanned without
    /// producing the ten-second stares a wider σ does.
    static func interval(
        random: inout SeededRandom,
        rate: Double,
        liveliness: Double
    ) -> TimeInterval {
        let scale = max(0.1, rate * (0.75 + 0.45 * max(0, min(1, liveliness))))
        let draw = Foundation.exp(Foundation.log(medianInterval) + 0.55 * random.normal())
        return max(refractory, min(14, draw) / scale)
    }

    /// Roughly one blink in eighteen comes in pairs, which at the baseline rate is about one
    /// double a minute. Rare enough to stay a surprise, common enough that the face is not a
    /// machine ticking at one rate.
    static let doubleChance: Double = 0.055

    /// Gap between the two halves of a double blink. Deliberately inside the refractory floor,
    /// which is what makes it read as one gesture rather than two blinks close together.
    static func doubleGap(random: inout SeededRandom) -> TimeInterval {
        0.14 + 0.16 * random.unit()
    }

    // MARK: - Closure

    /// The two halves of one closure, in seconds. Total 110-150ms, which is a real blink, and
    /// asymmetric: the lid falls under its own muscle release in about 40-65ms and is lifted
    /// back up more slowly, over 65-95ms. The asymmetry is the entire difference between a
    /// blink and a flicker, and it is why the two halves are sampled together — a total drawn
    /// first keeps the closure inside its measured envelope however the split lands.
    static func closure(random: inout SeededRandom) -> (down: TimeInterval, up: TimeInterval) {
        let total = 0.11 + 0.04 * random.unit()
        let down = total * (0.38 + 0.06 * random.unit())
        return (down, total - down)
    }

    /// Attention above this postpones a blink instead of taking it. Suppression while
    /// concentrating is a documented reflex, and it is the cheapest signal the face has for
    /// "it is busy".
    static let suppressAbove: Double = 0.55

    /// Attention below this releases a postponed blink. The gap from `suppressAbove` is
    /// hysteresis: attention that hovers on the threshold would otherwise stutter the lids.
    static let releaseBelow: Double = 0.35

    // MARK: - Geometry

    /// Lid multiplier for whatever half of a closure the state is in, 1 wide to 0 shut. Cosine
    /// eased on both halves so the lid has no corner at the moment it reverses, which is the
    /// one place a linear blink is visibly wrong.
    static func openness(_ blink: BlinkState) -> Double {
        guard let phase = blink.phase else { return 1 }
        if phase < blink.down {
            return eased(1 - phase / max(blink.down, 1e-6))
        }
        let up = (phase - blink.down) / max(blink.up, 1e-6)
        return up >= 1 ? 1 : eased(up)
    }

    /// Total seconds one closure lasts.
    static func closureDuration(_ blink: BlinkState) -> TimeInterval { blink.down + blink.up }

    private static func eased(_ t: Double) -> Double {
        let u = min(1, max(0, t))
        return 0.5 - 0.5 * Foundation.cos(.pi * u)
    }
}
