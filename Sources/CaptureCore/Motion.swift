import Foundation

public struct PointerSample: Codable, Sendable {
    public var time: Double
    public var point: CGPoint
    public var pressed: Bool
    public var click: Bool
    public var visible: Bool
    public var shape: String?

    public init(
        time: Double, point: CGPoint, pressed: Bool = false, click: Bool = false, visible: Bool = true,
        shape: String? = nil
    ) {
        self.time = time
        self.point = point
        self.pressed = pressed
        self.click = click
        self.visible = visible
        self.shape = shape
    }
}

public struct PointerTrack: Sendable {
    public let samples: [PointerSample]
    private let clicks: [PointerSample]

    public init(_ samples: [PointerSample], damping: Double) {
        let amount = max(0, min(1, damping))
        var result = samples
        // Symmetric filtering avoids adding lag. Never smooth through presses, drags or exits.
        if amount > 0 {
            let span = 0.13 * amount
            for i in samples.indices {
                let s = samples[i]
                guard s.visible, !s.pressed, !s.click, s.shape != "precision", s.shape != "text" else { continue }
                var x = s.point.x
                var y = s.point.y
                var total: CGFloat = 1
                var mix = amount
                for direction in [-1, 1] {
                    var j = i + direction
                    while samples.indices.contains(j) {
                        let other = samples[j]
                        let dt = abs(s.time - other.time)
                        guard dt < span else { break }
                        if !other.visible || other.pressed || other.click || other.shape != s.shape {
                            mix = min(mix, dt / span)
                            break
                        }
                        let weight = pow(1 - dt / span, 2)
                        total += weight
                        x += other.point.x * weight
                        y += other.point.y * weight
                        j += direction
                    }
                }
                result[i].point = CGPoint(
                    x: s.point.x + (x / total - s.point.x) * mix,
                    y: s.point.y + (y / total - s.point.y) * mix)
            }
        }
        self.samples = result
        clicks = samples.filter { $0.click && $0.visible }
    }

    private func previous(_ series: [PointerSample], _ time: Double) -> PointerSample? {
        var lo = 0
        var hi = series.count
        while lo < hi {
            let idx = (lo + hi) / 2
            if series[idx].time <= time { lo = idx + 1 } else { hi = idx }
        }
        return lo > 0 ? series[lo - 1] : nil
    }

    public func frame(at time: Double) -> (pointer: PointerSample?, pulse: PointerSample?) {
        let s = previous(samples, time)
        let click = previous(clicks, time)
        return (s?.visible == true ? s : nil, click.flatMap { time - $0.time < 0.32 ? $0 : nil })
    }

    public static func glide(_ start: CGPoint, _ end: CGPoint, fraction: Double, damping: Double) -> CGPoint {
        let t = min(1, max(0, fraction))
        let a = min(1, max(0, damping))
        let k = 6 + a * 3
        func spring(_ v: Double) -> Double { 1 - (1 + k * v) * exp(-k * v) }
        let u = a * spring(t) / spring(1) + (1 - a) * t * t * (3 - 2 * t)
        let arc = 0.22 * u * (1 - u)
        let dx = end.x - start.x
        let dy = end.y - start.y
        return CGPoint(x: start.x + u * dx - arc * dy, y: start.y + u * dy + arc * dx)
    }
}
