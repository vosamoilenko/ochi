import AnnotationTools
import CoreGraphics
import Foundation

public extension Item {
    var perspectiveLines: PerspectiveLines? {
        get { tool == .perspective ? PerspectiveLines(points: points) : nil }
        set { if let newValue { points = newValue.points } }
    }

    /// A three-line plane is solved under the camera stored on it (`cameraFrame`), or, for an item
    /// not yet in a document, under one centred on `picture`.
    func perspectiveSolution(in picture: CGRect) -> PerspectiveSolution? {
        perspectiveLines.map {
            Perspective.solve(
                $0, camera: PerspectiveCamera(picture: cameraFrame ?? picture, fieldOfView: style.fieldOfView)
            )
        }
    }

    func perspectivePlane(in picture: CGRect) -> PerspectivePlane? { try? perspectiveSolution(in: picture)?.get() }

    func perspectiveContains(_ point: CGPoint, tolerance: CGFloat, in picture: CGRect) -> Bool {
        if perspectivePlane(in: picture)?.contains(point) == true { return true }
        return (perspectiveLines?.segments ?? []).contains {
            Self.distance(from: point, to: $0) <= tolerance + style.width / 2
        }
    }

    private static func distance(from p: CGPoint, to s: PerspectiveLines.Segment) -> CGFloat {
        let d = CGPoint(x: s.end.x - s.start.x, y: s.end.y - s.start.y)
        let span = d.x * d.x + d.y * d.y
        let t = span > 0 ? max(0, min(1, ((p.x - s.start.x) * d.x + (p.y - s.start.y) * d.y) / span)) : 0
        return hypot(p.x - (s.start.x + t * d.x), p.y - (s.start.y + t * d.y))
    }
}
