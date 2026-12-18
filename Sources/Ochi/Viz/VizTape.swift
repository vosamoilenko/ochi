import Foundation

/// History advances on a fixed tick, not per frame, so the scroll speed is the same at 60 Hz and 120 Hz.
struct VizTape {
    static let tick: TimeInterval = 1.0 / 30.0
    static let length = 512

    private(set) var env = VizRing<Float>(repeating: 0, count: VizTape.length)
    private(set) var signal = VizRing<Float>(repeating: 0, count: VizTape.length)
    private(set) var frac: Double = 0
    private(set) var count = 0

    private var accumulated: TimeInterval = 0
    /// Kept across pushes: a phase reset kinks the trace at every tick boundary.
    private var phase: Double = 0

    struct Options {
        var speed: Double = 1
        var harmonics: Double = 0.35
    }

    /// `while`, not `if`: a dropped frame or an unhidden window arrives with several ticks' worth of time.
    mutating func push(
        env level: Float,
        dt: TimeInterval,
        options: Options = Options()
    ) {
        let tick = Self.tick / max(0.01, options.speed)
        accumulated += max(0, dt)
        accumulated = min(accumulated, tick * 8)
        while accumulated >= tick {
            accumulated -= tick
            count += 1
            env.push(level)
            signal.push(carrier(level, options: options, tick: tick))
        }
        frac = accumulated / tick
    }

    mutating func clear() {
        env = VizRing(repeating: 0, count: Self.length)
        signal = VizRing(repeating: 0, count: Self.length)
        frac = 0
        count = 0
        accumulated = 0
        phase = 0
    }

    // MARK: Carrier

    private mutating func carrier(
        _ level: Float, options: Options, tick: TimeInterval
    ) -> Float {
        let hz = 1.0 + 2.4 * Double(level)
        phase += hz * .pi * 2 * tick
        let h = options.harmonics
        let shape =
            (sin(phase) + h * 0.55 * sin(phase * 2 + 0.9) + h * 0.3 * sin(phase * 3.7 + 2.1))
            / (1 + 0.85 * h)
        return Float(Double(level) * shape)
    }
}

struct VizRing<Element>: RandomAccessCollection {
    private var storage: [Element]
    private var head = 0

    init(repeating value: Element, count: Int) {
        storage = [Element](repeating: value, count: Swift.max(1, count))
    }

    var startIndex: Int { 0 }
    var endIndex: Int { storage.count }

    subscript(k: Int) -> Element {
        precondition(k >= 0 && k < storage.count, "VizRing index out of range")
        let slot = head + k
        return storage[slot < storage.count ? slot : slot - storage.count]
    }

    mutating func push(_ value: Element) {
        head = head == 0 ? storage.count - 1 : head - 1
        storage[head] = value
    }
}
