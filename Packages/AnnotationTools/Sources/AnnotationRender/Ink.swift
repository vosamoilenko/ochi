import CoreGraphics

/// A freehand stroke as ink: the pointer's samples, steadied, and a line that thins where the hand
/// moved fast and swells where it slowed.
///
/// There is no clock in a stroke. The pointer is sampled at a steady rate, so the gap between two
/// samples is the speed, and a stroke saved before this existed draws the same way as a new one.
public enum Ink {
    public struct Sample: Equatable, Sendable {
        public var point: CGPoint
        public var radius: CGFloat
    }

    /// How much of the way a steadied point goes towards the sample behind it. Lower is steadier.
    static let follow: CGFloat = 0.6
    /// The gap between samples, in line weights, at which the line is at its thinnest.
    static let fastest: CGFloat = 4
    /// How quickly the weight follows a change of speed, per sample.
    static let response: CGFloat = 0.3
    /// The weight at full speed and at rest, as fractions of the weight that was set.
    static let thinnest: CGFloat = 0.35
    static let thickest: CGFloat = 1.15

    public static func samples(_ points: [CGPoint], width: CGFloat) -> [Sample] {
        guard let first = points.first, let last = points.last, width > 0 else { return [] }
        var steady = [first]
        for point in points.dropFirst() {
            let previous = steady[steady.count - 1]
            steady.append(CGPoint(
                x: previous.x + (point.x - previous.x) * follow,
                y: previous.y + (point.y - previous.y) * follow
            ))
        }
        // Steadying trails the hand, so the pointer's own last position closes the stroke.
        steady.append(last)

        var pressure: CGFloat = 0.5
        var result: [Sample] = []
        for (index, point) in steady.enumerated() {
            if index > 0 {
                let previous = steady[index - 1]
                let speed = min(1, hypot(point.x - previous.x, point.y - previous.y) / (fastest * width))
                pressure += ((1 - speed) - pressure) * response
            }
            result.append(Sample(point: point, radius: width / 2 * (thinnest + (thickest - thinnest) * pressure)))
        }
        return rounded(rounded(result))
    }

    /// One pass of corner cutting: every segment gives up its ends for two points a quarter in.
    private static func rounded(_ samples: [Sample]) -> [Sample] {
        guard samples.count > 2 else { return samples }
        func mix(_ a: Sample, _ b: Sample, _ t: CGFloat) -> Sample {
            Sample(
                point: CGPoint(x: a.point.x + (b.point.x - a.point.x) * t, y: a.point.y + (b.point.y - a.point.y) * t),
                radius: a.radius + (b.radius - a.radius) * t
            )
        }
        var result = [samples[0]]
        for (a, b) in zip(samples, samples.dropFirst()) {
            result.append(mix(a, b, 0.25))
            result.append(mix(a, b, 0.75))
        }
        result.append(samples[samples.count - 1])
        return result
    }

    public struct Run: Equatable, Sendable {
        public var points: [CGPoint]
        public var width: CGFloat
    }

    /// The largest jump in weight between two neighbouring runs, in picture units. Below what the
    /// eye reads as a step.
    static let grain: CGFloat = 0.5

    /// The stroke as a few even lines laid end to end: neighbours whose weight is within `grain`
    /// are one line, and each line starts on the last point of the one before it. One filled
    /// outline of discs and bands looks the same and takes a quarter of a second per stroke.
    public static func runs(_ samples: [Sample]) -> [Run] {
        var result: [Run] = []
        for (a, b) in zip(samples, samples.dropFirst()) {
            let width = ((a.radius + b.radius) / grain).rounded() * grain
            if result.last?.width == width {
                result[result.count - 1].points.append(b.point)
            } else {
                result.append(Run(points: [a.point, b.point], width: max(width, grain)))
            }
        }
        return result
    }
}
