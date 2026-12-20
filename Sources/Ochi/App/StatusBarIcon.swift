import AppKit

/// Vector status bar icons matching Ochi's twin-eye notch face:
/// - Active: playful 3/4 head-turn twin squircle eyes (macOS template).
/// - Paused: gentle closed sleeping arcs (macOS template, dimmed).
/// - Recording: viewfinder corners framing the eyes with a red indicator dot (appearance-adaptive).
enum StatusBarIcon {
    static let canvasSize = NSSize(width: 18, height: 18)
    private static let designGrid: CGFloat = 22
    private static let recordRed = NSColor(
        srgbRed: 0xE5 / 255.0,
        green: 0x48 / 255.0,
        blue: 0x4D / 255.0,
        alpha: 1
    )

    enum State: Equatable, Sendable {
        case active
        case paused
        case recording
    }

    static func state(recording: Bool, paused: Bool) -> State {
        if recording { return .recording }
        return paused ? .paused : .active
    }

    static func accessibilityDescription(for state: State) -> String {
        switch state {
        case .active: "Ochi"
        case .paused: "Ochi (paused)"
        case .recording: "Ochi (recording)"
        }
    }

    static func image(for state: State) -> NSImage {
        let image = NSImage(size: canvasSize, flipped: true) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            cg.saveGState()
            defer { cg.restoreGState() }

            let scale = min(rect.width, rect.height) / designGrid
            let offsetX = rect.minX + (rect.width - designGrid * scale) / 2
            let offsetY = rect.minY + (rect.height - designGrid * scale) / 2
            cg.translateBy(x: offsetX, y: offsetY)
            cg.scaleBy(x: scale, y: scale)

            switch state {
            case .active:
                drawActiveEyes(color: .black)
            case .paused:
                drawSleepingArcs(color: .black)
            case .recording:
                drawRecordingViewfinder(ink: .labelColor)
            }
            return true
        }
        image.isTemplate = state != .recording
        image.accessibilityDescription = accessibilityDescription(for: state)
        return image
    }

    // MARK: Drawing

    private static func drawActiveEyes(color: NSColor) {
        color.setFill()
        NSBezierPath(
            roundedRect: NSRect(x: 2.6, y: 7.7, width: 6.2, height: 6.8),
            xRadius: 2.7,
            yRadius: 2.7
        ).fill()
        NSBezierPath(
            roundedRect: NSRect(x: 11.3, y: 7.2, width: 7.9, height: 7.5),
            xRadius: 3.2,
            yRadius: 3.2
        ).fill()
    }

    private static func drawSleepingArcs(color: NSColor) {
        color.setStroke()
        for originX: CGFloat in [3.0, 12.6] {
            let arc = NSBezierPath()
            arc.move(to: NSPoint(x: originX, y: 10.5))
            arc.curve(
                to: NSPoint(x: originX + 5.8, y: 10.5),
                controlPoint1: NSPoint(x: originX + 1.0, y: 12.9),
                controlPoint2: NSPoint(x: originX + 4.8, y: 12.9)
            )
            arc.lineWidth = 2.1
            arc.lineCapStyle = .round
            arc.stroke()
        }
    }

    private static func drawRecordingViewfinder(ink: NSColor) {
        ink.setStroke()
        let brackets = NSBezierPath()
        brackets.lineWidth = 1.6
        brackets.lineCapStyle = .round
        brackets.lineJoinStyle = .round

        // Top-left corner
        brackets.move(to: NSPoint(x: 2.0, y: 7.0))
        brackets.line(to: NSPoint(x: 2.0, y: 5.2))
        brackets.curve(
            to: NSPoint(x: 4.2, y: 3.0),
            controlPoint1: NSPoint(x: 2.0, y: 3.9),
            controlPoint2: NSPoint(x: 2.9, y: 3.0)
        )
        brackets.line(to: NSPoint(x: 6.0, y: 3.0))

        // Top-right corner
        brackets.move(to: NSPoint(x: 16.0, y: 3.0))
        brackets.line(to: NSPoint(x: 17.8, y: 3.0))
        brackets.curve(
            to: NSPoint(x: 20.0, y: 5.2),
            controlPoint1: NSPoint(x: 19.1, y: 3.0),
            controlPoint2: NSPoint(x: 20.0, y: 3.9)
        )
        brackets.line(to: NSPoint(x: 20.0, y: 7.0))

        // Bottom-right corner
        brackets.move(to: NSPoint(x: 20.0, y: 15.0))
        brackets.line(to: NSPoint(x: 20.0, y: 16.8))
        brackets.curve(
            to: NSPoint(x: 17.8, y: 19.0),
            controlPoint1: NSPoint(x: 20.0, y: 18.1),
            controlPoint2: NSPoint(x: 19.1, y: 19.0)
        )
        brackets.line(to: NSPoint(x: 16.0, y: 19.0))

        // Bottom-left corner
        brackets.move(to: NSPoint(x: 6.0, y: 19.0))
        brackets.line(to: NSPoint(x: 4.2, y: 19.0))
        brackets.curve(
            to: NSPoint(x: 2.0, y: 16.8),
            controlPoint1: NSPoint(x: 2.9, y: 19.0),
            controlPoint2: NSPoint(x: 2.0, y: 18.1)
        )
        brackets.line(to: NSPoint(x: 2.0, y: 15.0))
        brackets.stroke()

        // Twin eyes inside the viewfinder
        ink.setFill()
        NSBezierPath(
            roundedRect: NSRect(x: 5.4, y: 8.4, width: 4.6, height: 5.2),
            xRadius: 2.0,
            yRadius: 2.0
        ).fill()
        NSBezierPath(
            roundedRect: NSRect(x: 11.8, y: 8.4, width: 4.6, height: 5.2),
            xRadius: 2.0,
            yRadius: 2.0
        ).fill()

        // Red recording dot
        recordRed.setFill()
        NSBezierPath(ovalIn: NSRect(x: 15.45, y: 2.45, width: 4.7, height: 4.7)).fill()
    }
}
