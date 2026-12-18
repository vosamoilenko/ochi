import AppKit

/// Everything the app assumes about where the notch is. Isolated deliberately:
/// when a macOS release changes the auxiliary-area behavior, only this file breaks.
struct NotchGeometry: Equatable, Sendable {
    /// Notch cutout in global screen coordinates (bottom-left origin).
    let notchRect: CGRect
    /// The user's corrections to all of it. Carried on the resolved value so the band window and
    /// the view inside it turn the same corner.
    let metrics: NotchMetrics

    /// Fallbacks for Macs and external displays with no cutout.
    private static let syntheticNotchSize = CGSize(
        width: Token.Metric.syntheticNotchWidth,
        height: Token.Metric.seamHeight
    )

    /// A pure function of the screen and the metrics, so the band can be re-framed the moment
    /// either changes.
    static func resolve(for screen: NSScreen, metrics: NotchMetrics = NotchMetrics()) -> NotchGeometry {
        let frame = screen.frame
        let isHardware = screen.safeAreaInsets.top > 0
        // The safe-area inset *is* the cutout: 32pt on a 14" M-series, and the same 32pt the
        // auxiliary menu-bar areas report as their height. The tempting alternative —
        // `frame.maxY - visibleFrame.maxY` — reads 34pt, but that 2pt is the padding macOS
        // leaves under the menu bar before window content starts, not hardware. Sizing the band
        // to it hung every notch surface 2pt (4 physical px) below the cutout, which is the
        // step you can see where the shell meets the bezel.
        let hardwareHeight = isHardware ? screen.safeAreaInsets.top : 0

        // Measure the width from the real gap between the two menu-bar areas, but take the
        // *position* from the screen: the cutout is centered on every notched Mac, while the two
        // auxiliary rects arrive floored to whole points. On a 14" they are 0–663 and 848–1512,
        // so the gap's midX is 755.5 against a screen midX of 756 — half a point, one physical
        // pixel, and visible as a sliver of shell to the left of the cutout.
        let measuredGap: CGRect? = {
            guard let left = screen.auxiliaryTopLeftArea,
                  let right = screen.auxiliaryTopRightArea,
                  right.minX > left.maxX
            else { return nil }
            let width = (right.minX - left.maxX).rounded()
            return CGRect(
                x: frame.midX - width / 2,
                y: frame.maxY - hardwareHeight,
                width: width,
                height: hardwareHeight
            )
        }()

        let reported = measuredGap ?? CGRect(
            x: frame.midX - syntheticNotchSize.width / 2,
            y: frame.maxY - syntheticNotchSize.height,
            width: syntheticNotchSize.width,
            height: syntheticNotchSize.height
        )

        // The user's corrections, applied here and nowhere else. Width grows about the reported
        // centre so widening the cutout does not also shift it, and height grows downward
        // because the top edge is the top of the screen and cannot move.
        let tuned = metrics.clamped
        let notchWidth = max(1, reported.width + tuned.widthOffset)
        let notchHeight = max(1, reported.height + tuned.heightOffset)
        let notchRect = CGRect(
            x: reported.midX - notchWidth / 2 + tuned.xOffset,
            y: frame.maxY - notchHeight,
            width: notchWidth,
            height: notchHeight
        )

        return NotchGeometry(
            notchRect: notchRect,
            metrics: tuned
        )
    }

    /// The cutout's height, or the synthesized one on a display without a cutout.
    var seamHeight: CGFloat {
        notchRect.height > 0 ? notchRect.height : Token.Metric.seamHeight
    }

    /// The cutout's width, or the synthesized one on a display without a cutout.
    var notchBandWidth: CGFloat {
        notchRect.width > 0 ? notchRect.width : Self.syntheticNotchSize.width
    }

    /// How tall the face's band draws — the cutout plus whatever the user hangs below it.
    var faceBandHeight: CGFloat {
        max(1, (seamHeight + CGFloat(metrics.faceHeightOffset)).rounded())
    }
}

extension NSScreen {
    /// The screen the pointer is on — the face follows the pointer, not the main display.
    static var underPointer: NSScreen? {
        let location = NSEvent.mouseLocation
        return screens.first { $0.frame.contains(location) } ?? main
    }
}
