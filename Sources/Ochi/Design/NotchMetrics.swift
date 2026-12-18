import SwiftUI

struct NotchMetrics: Codable, Equatable, Sendable {
    // MARK: The cutout

    var xOffset: Double = 0
    var widthOffset: Double = 0
    var heightOffset: Double = 0
    var cornerRadius: Double = Token.Metric.notchRadius

    // MARK: The audio strip

    var stripWidthOffset: Double = 0
    var stripCornerRadius: Double = Token.Metric.notchRadius

    // MARK: Derived

    var radius: CGFloat { CGFloat(Self.radiusRange.clamp(cornerRadius)) }
    var stripRadius: CGFloat { CGFloat(Self.radiusRange.clamp(stripCornerRadius)) }

    var isDefault: Bool { self == NotchMetrics() }

    // MARK: Codable

    init() {}

    /// Every key optional: the synthesized decoder is all-or-nothing, so a new field would reset every stored value.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func stored<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decode(T.self, forKey: key)) ?? fallback
        }
        let defaults = NotchMetrics()
        xOffset = stored(.xOffset, defaults.xOffset)
        widthOffset = stored(.widthOffset, defaults.widthOffset)
        heightOffset = stored(.heightOffset, defaults.heightOffset)
        cornerRadius = stored(.cornerRadius, defaults.cornerRadius)
        stripWidthOffset = stored(.stripWidthOffset, defaults.stripWidthOffset)
        stripCornerRadius = stored(.stripCornerRadius, defaults.stripCornerRadius)
    }

    // MARK: Clamping

    var clamped: NotchMetrics {
        var copy = self
        copy.xOffset = Self.nudgeRange.clamp(xOffset)
        copy.widthOffset = Self.widthRange.clamp(widthOffset)
        copy.heightOffset = Self.heightRange.clamp(heightOffset)
        copy.cornerRadius = Self.radiusRange.clamp(cornerRadius)
        copy.stripWidthOffset = Self.stripWidthRange.clamp(stripWidthOffset)
        copy.stripCornerRadius = Self.radiusRange.clamp(stripCornerRadius)
        return copy
    }

    // MARK: Bands

    static let step: Double = 0.5
    static let nudgeRange: ClosedRange<Double> = -16...16
    static let widthRange: ClosedRange<Double> = -40...120
    static let heightRange: ClosedRange<Double> = -12...24
    static let stripWidthRange: ClosedRange<Double> = -40...200
    static let radiusRange: ClosedRange<Double> = 0...28
}
