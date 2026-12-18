import SwiftUI

/// The two recording surfaces share one eye shape and the same top-edge footprint.
public struct RecordingFace: View {
    public static let size = CGSize(width: 238, height: 32)

    public enum Mode: Sendable {
        case listening(level: Double, onset: Double)
        case processing
        case video
    }

    let mode: Mode
    let time: TimeInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ mode: Mode, time: TimeInterval) {
        self.mode = mode
        self.time = time
    }

    struct Pose {
        var offset: CGPoint = .zero
        var tilt: Double = 0
        var height: CGFloat = 3.55
        var smile: CGFloat = 0
        var blink: CGFloat = 0
        var spacing: CGFloat = 6.7
        var finder: CGRect?
    }

    private static func ease(_ value: Double) -> Double {
        let x = min(1, max(0, value))
        return x * x * (3 - 2 * x)
    }

    static func pose(_ mode: Mode, at t: TimeInterval, reduced: Bool) -> Pose {
        var pose = Pose()
        switch mode {
        case .listening(let level, let onset):
            guard !reduced else { return pose }
            let drift = sin(0.94 * t)
            pose.offset = CGPoint(x: 6 * drift, y: 0.8 - 3 * level - 2 * onset)
            pose.tilt = -0.17 * drift * level
            pose.height += 0.86 * level
            pose.smile = ease((level - 0.74) / 0.18)
        case .processing:
            pose.height = 1.5
            return pose
        case .video:
            let look = reduced ? 0 : ease(0.5 + sin(1.75 * t)) - 0.5
            let sweep = ((t + 0.2).truncatingRemainder(dividingBy: 3.6) - 0.32) / 0.21
            let focus = reduced ? 0 : exp(-sweep * sweep)
            pose.offset.x = 45 * look + (reduced ? 0 : sin(t * 1.05) * 0.85)
            pose.tilt = 0.14 * look
            pose.height = 4.7 - 2 * focus
            pose.spacing = 7.4
            let halfWidth = 23 + 6 * focus
            pose.finder = CGRect(
                x: 119 + look * 36 - halfWidth, y: 5.5 - focus,
                width: halfWidth * 2, height: 21 + 2 * focus)
        }
        if !reduced {
            let phase = (t + 2.26).truncatingRemainder(dividingBy: 4.8)
            pose.blink = ease(phase / 0.045) * (1 - ease((phase - 0.045) / 0.1))
        }
        return pose
    }

    public var body: some View {
        let pose = Self.pose(mode, at: time, reduced: reduceMotion)
        Canvas { context, size in
            context.translateBy(x: size.width / 2 - 119, y: size.height / 2 - 16)
            if let finder = pose.finder {
                for x: CGFloat in [-1, 1] {
                    for y: CGFloat in [-1, 1] {
                        var corner = context
                        corner.translateBy(x: finder.midX + x * finder.width / 2, y: finder.midY + y * finder.height / 2)
                        corner.scaleBy(x: -x, y: -y)
                        var path = Path()
                        path.move(to: CGPoint(x: 6, y: 0))
                        path.addLine(to: CGPoint(x: 2.5, y: 0))
                        path.addQuadCurve(to: CGPoint(x: 0, y: 2.5), control: .zero)
                        path.addLine(to: CGPoint(x: 0, y: 6))
                        corner.stroke(path, with: .color(.white.opacity(0.94)), style: .init(lineWidth: 1.45, lineCap: .round))
                    }
                }
            }
            if case .listening = mode {
                context.fill(Path(ellipseIn: CGRect(x: 14, y: 12, width: 8, height: 8)), with: .color(.red))
            }
            context.translateBy(x: 119 + pose.offset.x, y: 16 + pose.offset.y)
            context.rotate(by: .radians(pose.tilt))
            for side: CGFloat in [-1, 1] {
                let x = pose.spacing * side
                let h = (pose.height + side * 0.18) * (1 - pose.blink)
                let smile = pose.smile * (1 - pose.blink)
                if smile > 0.03 {
                    let span = 3 * smile
                    var arc = Path()
                    arc.move(to: CGPoint(x: x - span, y: smile))
                    arc.addCurve(
                        to: CGPoint(x: x + span, y: smile),
                        control1: CGPoint(x: x - span * 0.65, y: -5 * smile),
                        control2: CGPoint(x: x + span * 0.65, y: -5 * smile))
                    let weight = (2 * h + 0.88) * (1 - smile) + 1.85 * smile
                    context.stroke(arc, with: .color(.white), style: .init(lineWidth: weight, lineCap: .round))
                } else {
                    let w = 3.8 + pose.blink * 0.38
                    let rect = CGRect(x: x - w, y: -h - 0.44, width: 2 * w, height: 2 * h + 0.88)
                    context.fill(Path(roundedRect: rect, cornerRadius: min(w, rect.height / 2)), with: .color(.white))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
