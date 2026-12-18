import AnnotationTools
import CoreGraphics
import CoreImage

/// What a blur or a pixelate does to the picture showing through it.
///
/// **Strength is a multiple, not an amount.** The default that hides a line of text is a property
/// of the *picture* — text is the size it is because of how big the screenshot is — so the number
/// on the panel scales that default rather than naming a radius. 1× is the sane redaction, 0.1×
/// barely softens, 8× is a smear. It used to be a percentage from nothing to everything, which
/// meant the useful settings were all crowded around one end of the slider and none of them
/// survived being applied to a picture of a different size.
public enum Redaction: Sendable {
    /// How strong a redaction is by default, as a fraction of the **picture's** smaller side.
    ///
    /// Not a fraction of the redacted rectangle's own side: that made strength a property of how
    /// big a box you happened to drag, so a wide rectangle over one line blurred it into oblivion
    /// while a tight one over the same line left it legible.
    public static func blurSigma(canvasExtent: CGFloat) -> CGFloat { max(4, canvasExtent * 0.012) }

    /// The pixelate block. Coarser than the blur, because a mosaic reads as deliberate where a
    /// blur can look like a focus problem.
    public static func pixelateScale(canvasExtent: CGFloat) -> CGFloat {
        max(6, canvasExtent * 0.020)
    }

    /// The bounds a strength control offers, and the multiple a fresh effect starts at.
    public static let strengthRange: ClosedRange<Double> = 0.1...8
    public static let defaultStrength: Double = 1

    /// One rectangle of `source`, filtered. `region` is in the bitmap's own coordinates.
    ///
    /// **The filter is clamped before it runs.** `CIGaussianBlur` samples outside its input's
    /// extent and returns a larger, softer image; run on a bare crop it produces a rectangle whose
    /// edges fade to transparent — a redaction with a soft edge leaks exactly the pixels it was
    /// meant to hide. Clamping extends the edge pixels outward so the blur has real data to
    /// sample, and the result is cropped straight back.
    public static func filtered(
        _ source: CGImage,
        effect: ToolEffect,
        strength: Double,
        region: CGRect,
        canvasExtent: CGFloat
    ) -> CGImage? {
        let rect = region.integral
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        let amount = max(strengthRange.lowerBound, strength)
        let input = CIImage(cgImage: source).cropped(to: rect).clampedToExtent()
        let output: CIImage
        switch effect {
        case .none:
            return nil
        case .blur:
            output = input
                .applyingGaussianBlur(sigma: blurSigma(canvasExtent: canvasExtent) * amount)
                .cropped(to: rect)
        case .pixelate:
            output = input
                .applyingFilter("CIPixellate", parameters: [
                    // Anchored to the picture's origin, not the rectangle's, so two redactions
                    // drawn side by side share one grid instead of each starting a new one.
                    kCIInputCenterKey: CIVector(x: 0, y: 0),
                    kCIInputScaleKey: pixelateScale(canvasExtent: canvasExtent) * amount
                ])
                .cropped(to: rect)
        }
        return context.createCGImage(output, from: rect)
    }

    /// One CoreImage context for the process. Building one per redaction is a GPU pipeline compile
    /// per rectangle, which is the cost this class of API is notorious for.
    private static let context = CIContext(options: [.useSoftwareRenderer: false])
}
