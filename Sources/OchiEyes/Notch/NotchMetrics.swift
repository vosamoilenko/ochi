import SwiftUI

/// The geometry every notch surface is measured from, in one value.
///
/// `NotchGeometry` asks macOS where the cutout is and gets an answer that is *close*: the
/// auxiliary menu-bar rects arrive floored to whole points, `safeAreaInsets` is the band and not
/// the silhouette, and the cutout's corner radius is not reported at all. On top of that the
/// hardware differs — a 14", a 16" and an external display with no cutout at all are three
/// different pictures — and the difference between "reads as part of the machine" and "reads as
/// a window someone drew" is two or three points on one edge.
///
/// So this is the one part of the design that is *base* rather than appearance: no colour, no
/// material, no opacity. Points and radii, in two groups — the cutout the app believes it has and
/// the face's band — the second measured against the first, so nudging the cutout moves the band.
///
/// Stored under `notchMetrics`, the key and JSON shape NotchClipboard used, so its values import
/// unchanged; its strip fields are ignored on decode. The views read the clamped `CGFloat`
/// accessors and never the raw `Double`s.
struct NotchMetrics: Codable, Equatable, Sendable {
    // MARK: The cutout

    /// Sideways nudge of the whole cutout, in points. Positive is right.
    ///
    /// Exists because the reported gap is not always centred: on a 14" the two auxiliary rects
    /// are 0–663 and 848–1512, which puts their midpoint half a point left of the screen's.
    /// `NotchGeometry` centres the cutout on the screen for that reason; this is the escape
    /// hatch for hardware where centred is the wrong answer.
    var xOffset: Double = 0
    /// Added to the measured cutout width. Negative narrows it.
    var widthOffset: Double = 0
    /// Added to the measured cutout height — which is what every surface here starts from, so
    /// this is the knob that stops the assembly hanging below the hardware.
    var heightOffset: Double = 0
    /// The cutout's bottom corners. macOS reports the notch's size but never its corners, so
    /// there is no measured value to start from — only `Token.Metric.notchRadius`, which was
    /// eyeballed off one machine.
    var cornerRadius: Double = Token.Metric.notchRadius

    // MARK: The face's band

    /// Added to the cutout height for the band the eyes live in. Separate from `heightOffset`
    /// because the two say different things: that one is "the hardware is this tall", this one is
    /// "the face hangs this far past it".
    var faceHeightOffset: Double = 0
    /// The wing's outer bottom corner. Defaults to the cutout's, because the wing is claiming to
    /// be more notch — see `EyeWingShape`.
    var faceCornerRadius: Double = Token.Metric.notchRadius
    /// The concave flare under the wing's outer top corner, and the inset the eyes keep from it.
    var faceFlare: Double = Token.Metric.panelFlare

    // MARK: Derived

    /// The cutout's own corners, as the shapes want them.
    var radius: CGFloat { CGFloat(Self.radiusRange.clamp(cornerRadius)) }
    var faceRadius: CGFloat { CGFloat(Self.radiusRange.clamp(faceCornerRadius)) }
    var flare: CGFloat { CGFloat(Self.flareRange.clamp(faceFlare)) }

    /// Whether this is the shipped geometry. What the Reset chip reads — a chip that is live when
    /// there is nothing to reset is a chip that lies.
    var isDefault: Bool { self == NotchMetrics() }

    // MARK: Codable

    init() {}

    /// Every key optional, every miss falling back to the default. This one is the bench most likely to grow a field, and a new field must
    /// not reset a cutout someone measured against their own hardware.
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
        faceHeightOffset = stored(.faceHeightOffset, defaults.faceHeightOffset)
        faceCornerRadius = stored(.faceCornerRadius, defaults.faceCornerRadius)
        faceFlare = stored(.faceFlare, defaults.faceFlare)
    }

    // MARK: Clamping

    /// Applied on every write, as `eyes` is: no slider, and no JSON left by an older
    /// build, may produce a cutout with no width or a radius bigger than the band is tall.
    var clamped: NotchMetrics {
        var copy = self
        copy.xOffset = Self.nudgeRange.clamp(xOffset)
        copy.widthOffset = Self.widthRange.clamp(widthOffset)
        copy.heightOffset = Self.heightRange.clamp(heightOffset)
        copy.cornerRadius = Self.radiusRange.clamp(cornerRadius)
        copy.faceHeightOffset = Self.faceHeightRange.clamp(faceHeightOffset)
        copy.faceCornerRadius = Self.radiusRange.clamp(faceCornerRadius)
        copy.faceFlare = Self.flareRange.clamp(faceFlare)
        return copy
    }

    // MARK: Bands

    /// Half a point either way is the whole complaint this type exists to answer, so the step is
    /// half a point — one device pixel at 2x — and the bands are small. A cutout nudged 20pt
    /// sideways is not a correction, it is a different feature.
    static let step: Double = 0.5
    static let nudgeRange: ClosedRange<Double> = -16...16
    /// Wide enough to cover a mis-measured gap in either direction, and to let someone who wants
    /// a deliberately fatter notch have one, without reaching the menu bar's own items.
    static let widthRange: ClosedRange<Double> = -40...120
    /// The floor is generous downward because the measured band can over-report; the ceiling is
    /// where the cutout has stopped being a cutout and become a bar.
    static let heightRange: ClosedRange<Double> = -12...24
    static let faceHeightRange: ClosedRange<Double> = -12...40
    /// Zero is square, which is a real answer on a display with no cutout at all.
    static let radiusRange: ClosedRange<Double> = 0...28
    static let flareRange: ClosedRange<Double> = 0...24
}
