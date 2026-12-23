import AppKit

struct NotchGeometry: Equatable, Sendable {
    let notchRect: CGRect
    let panelFrame: CGRect
    let isHardware: Bool
    let metrics: NotchMetrics

    private static let syntheticNotchSize = CGSize(
        width: Token.Metric.syntheticNotchWidth,
        height: Token.Metric.seamHeight
    )

    static func resolve(
        for screen: NSScreen,
        panelHeight: CGFloat,
        metrics: NotchMetrics = NotchMetrics()
    ) -> NotchGeometry {
        let frame = screen.frame
        let isHardware = screen.safeAreaInsets.top > 0
        // `safeAreaInsets.top` is the cutout height; `frame.maxY - visibleFrame.maxY` is 2pt taller because it includes menu-bar padding.
        let hardwareHeight = isHardware ? screen.safeAreaInsets.top : 0

        // Width from the gap between the auxiliary menu-bar rects, position from the screen centre:
        // the rects arrive floored to whole points, which puts their midpoint half a point off.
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

        let tuned = metrics.clamped
        let notchWidth = max(1, reported.width + tuned.widthOffset)
        let notchHeight = max(1, reported.height + tuned.heightOffset)
        let notchRect = CGRect(
            x: reported.midX - notchWidth / 2 + tuned.xOffset,
            y: frame.maxY - notchHeight,
            width: notchWidth,
            height: notchHeight
        )

        let panelWidth = min(
            Token.Metric.panelMaxWidth,
            max(Token.Metric.panelMinWidth, frame.width - Token.Metric.panelScreenInset)
        )
        let height = min(max(0, panelHeight), frame.height)
        let width = min(panelWidth, frame.width)
        let panelFrame = CGRect(
            x: min(max(notchRect.midX - width / 2, frame.minX), frame.maxX - width),
            y: frame.maxY - height,
            width: width,
            height: height
        )

        return NotchGeometry(
            notchRect: notchRect,
            panelFrame: panelFrame,
            isHardware: isHardware,
            metrics: tuned
        )
    }

    var hoverRect: CGRect {
        notchRect.insetBy(dx: -10, dy: 0)
    }

    var exitRect: CGRect {
        panelFrame.insetBy(dx: -8, dy: -8)
    }

    var seamHeight: CGFloat {
        notchRect.height > 0 ? notchRect.height : Token.Metric.seamHeight
    }

    // A monitor's synthetic notch is a hover target. It has no camera obscuring the recording.
    var recordingInset: CGFloat { isHardware ? seamHeight : 0 }

    var notchBandWidth: CGFloat {
        notchRect.width > 0 ? notchRect.width : Self.syntheticNotchSize.width
    }

    var stripWidth: CGFloat {
        max(1, (notchBandWidth + CGFloat(metrics.stripWidthOffset)).rounded())
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static var underPointer: NSScreen? {
        let location = NSEvent.mouseLocation
        return screens.first { $0.frame.contains(location) } ?? main
    }
}
