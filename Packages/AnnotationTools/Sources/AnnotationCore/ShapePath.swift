import AnnotationTools
import CoreGraphics
import SwiftUI

/// Where the parametric settings become outlines.
///
/// The package keeps the numbers — radii, arc turns, point counts — and this file is the only place
/// that knows what they look like. Nothing here holds state: every function is a box plus a few
/// numbers in, one `Path` out, so the same call renders the canvas, the layer thumbnail, and any
/// future export.
public enum ShapePath {
    // MARK: Rectangle

    /// A rectangle with four independent radii and Figma's corner smoothing.
    ///
    /// Radius says how *large* the rounded region is; smoothing says how the straight edge *enters*
    /// it. At zero the corner is a circular quarter-arc. Above zero the curve starts further back
    /// along each edge — `(1 + smoothing) × radius` — while the control points move in to keep the
    /// corner's apex where the circle had it, which is the continuous, squircle look.
    public static func rectangle(in rect: CGRect, corners: CornerRadii, smoothing: Double) -> Path {
        let radii = corners.resolved
        guard rect.width > 0, rect.height > 0 else { return Path() }
        guard !corners.isZero else { return Path(rect) }

        let smoothing = min(1, max(0, smoothing))
        let reach = 1 + smoothing
        var tangents = [
            radii.topLeading, radii.topTrailing, radii.bottomTrailing, radii.bottomLeading
        ].map { max(0, $0) * reach }

        // Two corners share an edge, so neither may eat more of it than is there.
        let edges = [
            (0, 1, rect.width), (1, 2, rect.height), (2, 3, rect.width), (3, 0, rect.height)
        ]
        let fit = edges.reduce(1.0) { limit, edge in
            let demand = tangents[edge.0] + tangents[edge.1]
            return demand > edge.2 ? min(limit, edge.2 / demand) : limit
        }
        tangents = tangents.map { $0 * fit }

        // The control-point fraction that holds the apex still as the tangents reach further back.
        // 0.5523 is the circular quarter-arc constant, which is what smoothing 0 must reproduce.
        let pull = min(0.95, max(0, (4 - 2.3431 / reach) / 3))

        let topLeft = CGPoint(x: rect.minX, y: rect.minY)
        let topRight = CGPoint(x: rect.maxX, y: rect.minY)
        let bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)
        let bottomLeft = CGPoint(x: rect.minX, y: rect.maxY)

        var path = Path()
        path.move(to: CGPoint(x: rect.minX + tangents[0], y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tangents[1], y: rect.minY))
        path.addCorner(at: topRight, to: CGPoint(x: rect.maxX, y: rect.minY + tangents[1]), pull: pull)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - tangents[2]))
        path.addCorner(at: bottomRight, to: CGPoint(x: rect.maxX - tangents[2], y: rect.maxY), pull: pull)
        path.addLine(to: CGPoint(x: rect.minX + tangents[3], y: rect.maxY))
        path.addCorner(at: bottomLeft, to: CGPoint(x: rect.minX, y: rect.maxY - tangents[3]), pull: pull)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tangents[0]))
        path.addCorner(at: topLeft, to: CGPoint(x: rect.minX + tangents[0], y: rect.minY), pull: pull)
        path.closeSubpath()
        return path
    }

    // MARK: Ellipse

    /// A circle, a pie, a ring, or a slice of one — all from the same layer, and none of them
    /// changing its box. `start` and `sweep` are turns, zero at twelve o'clock.
    public static func ellipse(in rect: CGRect, arc: ArcParameters) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let ratio = min(0.99, max(0, arc.innerRatio))
        let sweep = max(-1, min(1, arc.sweep))
        if arc.isFullEllipse { return Path(ellipseIn: rect) }

        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = CGPoint(x: rect.width / 2, y: rect.height / 2)
        let from = Angle.radians((arc.start - 0.25) * 2 * .pi)
        let to = Angle.radians((arc.start + sweep - 0.25) * 2 * .pi)

        // A whole turn cannot be drawn as one arc segment, so a full ring is two closed ovals and
        // an even-odd fill instead.
        if abs(sweep) >= 1 {
            var path = Path(ellipseIn: rect)
            path.addPath(Path(ellipseIn: rect.insetBy(
                dx: rect.width / 2 * (1 - ratio), dy: rect.height / 2 * (1 - ratio)
            )))
            return path
        }

        var path = Path()
        let clockwise = sweep < 0
        if ratio <= 0 {
            path.move(to: center)
            path.addUnitArc(center: center, radius: radius, from: from, to: to, clockwise: clockwise)
        } else {
            let inner = CGPoint(x: radius.x * ratio, y: radius.y * ratio)
            path.move(to: point(center, radius, from))
            path.addUnitArc(center: center, radius: radius, from: from, to: to, clockwise: clockwise)
            path.addLine(to: point(center, inner, to))
            path.addUnitArc(center: center, radius: inner, from: to, to: from, clockwise: !clockwise)
        }
        path.closeSubpath()
        return path
    }

    // MARK: Polygon and star

    public static func polygon(in rect: CGRect, count: Int, radius: Double) -> Path {
        outline(ToolGeometry.polygonVertices(in: rect.tool, count: count), radius: radius)
    }

    public static func star(in rect: CGRect, count: Int, innerRatio: Double, radius: Double) -> Path {
        outline(
            ToolGeometry.starVertices(in: rect.tool, count: count, innerRatio: innerRatio),
            radius: radius
        )
    }

    /// A closed run of vertices, optionally rounded. Corner rounding here is the tangent-arc kind,
    /// which handles the sharp inner vertices of a star as readily as a polygon's blunt ones.
    private static func outline(_ vertices: [ToolPoint], radius: Double) -> Path {
        let points = vertices.map(\.cg)
        guard points.count > 2 else { return Path() }
        guard radius > 0 else {
            var path = Path()
            path.move(to: points[0])
            for point in points.dropFirst() { path.addLine(to: point) }
            path.closeSubpath()
            return path
        }

        let cgPath = CGMutablePath()
        let start = midpoint(points[points.count - 1], points[0])
        cgPath.move(to: start)
        for index in points.indices {
            let corner = points[index]
            let next = points[(index + 1) % points.count]
            cgPath.addArc(
                tangent1End: corner,
                tangent2End: midpoint(corner, next),
                radius: CGFloat(radius)
            )
        }
        cgPath.closeSubpath()
        return Path(cgPath)
    }

    // MARK: Stroke alignment

    /// Inside and outside strokes, drawn by moving the *shape* rather than the pen: the outline is
    /// rebuilt in a box inset or outset by half the weight, and then stroked down the middle of it.
    /// Exact for boxes and ovals, and close enough for a polygon that no eye separates it.
    public static func alignedBox(_ rect: CGRect, alignment: StrokeAlignment, weight: Double) -> CGRect {
        switch alignment {
        case .center: rect
        case .inside: rect.insetBy(dx: weight / 2, dy: weight / 2)
        case .outside: rect.insetBy(dx: -weight / 2, dy: -weight / 2)
        }
    }

    /// A radius belongs to the outline it was measured on, so moving the outline moves it too.
    public static func alignedCorners(
        _ corners: CornerRadii, alignment: StrokeAlignment, weight: Double
    ) -> CornerRadii {
        let delta: Double = switch alignment {
        case .center: 0
        case .inside: -weight / 2
        case .outside: weight / 2
        }
        guard delta != 0 else { return corners }
        var moved = corners
        moved.topLeading = max(0, corners.topLeading + delta)
        moved.topTrailing = max(0, corners.topTrailing + delta)
        moved.bottomTrailing = max(0, corners.bottomTrailing + delta)
        moved.bottomLeading = max(0, corners.bottomLeading + delta)
        return moved
    }

    // MARK: Endpoints

    /// The geometry an endpoint adds beyond the stroke itself. `nil` for the three plain caps,
    /// which are the stroke's own ends and are set on the stroke style instead.
    public static func endpoint(
        _ cap: StrokeCap, at tip: CGPoint, from origin: CGPoint, weight: Double
    ) -> Path? {
        guard cap.isArrowhead else { return nil }
        let angle = atan2(tip.y - origin.y, tip.x - origin.x)
        let span = hypot(tip.x - origin.x, tip.y - origin.y)
        let size = headLength(weight: weight, span: span)
        let spread = headSpread

        func offset(_ distance: CGFloat, _ turn: CGFloat) -> CGPoint {
            CGPoint(x: tip.x - cos(angle + turn) * distance, y: tip.y - sin(angle + turn) * distance)
        }

        var path = Path()
        switch cap {
        case .triangleArrow:
            path.move(to: tip)
            path.addLine(to: offset(size, -spread))
            path.addLine(to: offset(size, spread))
            path.closeSubpath()
        case .reverseTriangle:
            let base = offset(size, 0)
            path.move(to: base)
            path.addLine(to: offset(-size * 0.05, -spread * 2.4))
            path.addLine(to: offset(-size * 0.05, spread * 2.4))
            path.closeSubpath()
        case .diamond:
            path.move(to: tip)
            path.addLine(to: offset(size / 2, -.pi / 4))
            path.addLine(to: offset(size, 0))
            path.addLine(to: offset(size / 2, .pi / 4))
            path.closeSubpath()
        case .lineArrow:
            path.move(to: offset(size, -spread * 1.6))
            path.addLine(to: tip)
            path.addLine(to: offset(size, spread * 1.6))
        default:
            return nil
        }
        return path
    }

    /// How long an arrowhead is. It is measured off the stroke so the head stays in proportion at
    /// every weight, and capped against the line it sits on so a fat stroke on a short line is a
    /// line with a head rather than a head with a stub.
    public static func headLength(weight: Double, span: CGFloat) -> CGFloat {
        max(4, min(weight * 3.2, span * 0.6))
    }

    /// Half the angle the two flanks open to. Wide enough that the head still reads as a head at
    /// heavy weights, where a narrow spread disappears into the shaft behind it.
    public static let headSpread = CGFloat.pi / 5

    /// How far back from the tip the shaft must stop so it ends inside the head instead of poking
    /// out of its flanks. Only the filled heads cover the shaft; a stroked one *is* the shaft.
    public static func shaftInset(_ cap: StrokeCap, weight: Double, span: CGFloat) -> CGFloat {
        // Only the heads that sit *over* the tip hide a shaft end: a reverse triangle points the
        // other way and needs the shaft to reach the tip it is anchored to.
        guard cap == .triangleArrow || cap == .diamond else { return 0 }
        // Deep enough into the wedge that the whole cap — round or square, half a weight across —
        // clears both flanks, so the shaft ends inside the head and never shoulders out of it.
        let length = headLength(weight: weight, span: span)
        return min(length, CGFloat(weight / 2) / sin(headSpread))
    }

    /// An open arrowhead is stroked, not filled — the one endpoint that keeps the pen's weight.
    public static func isOpenEndpoint(_ cap: StrokeCap) -> Bool { cap == .lineArrow }

    // MARK: Helpers

    private static func point(_ center: CGPoint, _ radius: CGPoint, _ angle: Angle) -> CGPoint {
        CGPoint(
            x: center.x + cos(angle.radians) * radius.x,
            y: center.y + sin(angle.radians) * radius.y
        )
    }

    private static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }
}

private extension Path {
    /// One corner: a cubic whose control points are pulled toward the corner. `pull` of 0.5523 is a
    /// circular arc; higher values hold the edge longer and round the middle harder.
    mutating func addCorner(at corner: CGPoint, to end: CGPoint, pull: Double) {
        let start = currentPoint ?? end
        guard start != end else { return }
        addCurve(
            to: end,
            control1: CGPoint(
                x: start.x + (corner.x - start.x) * pull,
                y: start.y + (corner.y - start.y) * pull
            ),
            control2: CGPoint(
                x: end.x + (corner.x - end.x) * pull,
                y: end.y + (corner.y - end.y) * pull
            )
        )
    }

    /// An elliptical arc, which `Path` only offers on circles — so the circle is drawn in a unit
    /// space and scaled into the box on the way in.
    mutating func addUnitArc(
        center: CGPoint, radius: CGPoint, from: Angle, to: Angle, clockwise: Bool
    ) {
        var unit = Path()
        unit.addArc(
            center: .zero, radius: 1, startAngle: from, endAngle: to, clockwise: clockwise
        )
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
            .scaledBy(x: max(radius.x, 0.0001), y: max(radius.y, 0.0001))
        addPath(unit, transform: transform)
    }
}

public extension CGRect {
    var tool: ToolRect { ToolRect(x: minX, y: minY, width: width, height: height) }
}
