import Foundation

public struct ToolPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ToolRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Pure constraint helpers copied from the annotation canvas boundary, without a canvas type.
public enum ToolGeometry {
    public static func rectangle(from start: ToolPoint, to end: ToolPoint) -> ToolRect {
        ToolRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    public static func snappedTo45(from start: ToolPoint, to end: ToolPoint) -> ToolPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        guard distance > 0 else { return start }
        let step = Double.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        return ToolPoint(x: start.x + cos(angle) * distance, y: start.y + sin(angle) * distance)
    }

    public static func squared(from start: ToolPoint, to end: ToolPoint) -> ToolRect {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let side = max(abs(dx), abs(dy))
        let corner = ToolPoint(
            x: start.x + (dx < 0 ? -side : side),
            y: start.y + (dy < 0 ? -side : side)
        )
        return rectangle(from: start, to: corner)
    }

    public static func centered(from center: ToolPoint, to edge: ToolPoint) -> ToolRect {
        let dx = abs(edge.x - center.x)
        let dy = abs(edge.y - center.y)
        return ToolRect(x: center.x - dx, y: center.y - dy, width: dx * 2, height: dy * 2)
    }

    public static func axisLocked(from start: ToolPoint, to end: ToolPoint) -> ToolPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        return abs(dx) >= abs(dy)
            ? ToolPoint(x: end.x, y: start.y)
            : ToolPoint(x: start.x, y: end.y)
    }

    public static func aspectLocked(
        from anchor: ToolPoint,
        to end: ToolPoint,
        aspectRatio: Double
    ) -> ToolPoint {
        guard aspectRatio > 0 else { return end }
        let dx = end.x - anchor.x
        let dy = end.y - anchor.y
        if abs(dx) / max(abs(dy), .leastNonzeroMagnitude) > aspectRatio {
            return ToolPoint(x: end.x, y: anchor.y + abs(dx) / aspectRatio * (dy < 0 ? -1 : 1))
        }
        return ToolPoint(x: anchor.x + abs(dy) * aspectRatio * (dx < 0 ? -1 : 1), y: end.y)
    }
}

// MARK: - Parametric outlines

/// The vertices of the regular shapes, in the box the user dragged.
///
/// Pure point maths only: how a corner is rounded and how the outline is painted belong to the
/// host's drawing layer, but *where the corners are* is the same on every surface.
extension ToolGeometry {
    /// A regular polygon inscribed in `rect`, first vertex at the top — Figma's orientation, so a
    /// three-point polygon reads as a triangle standing on its base.
    public static func polygonVertices(in rect: ToolRect, count: Int) -> [ToolPoint] {
        vertices(in: rect, count: ShapePoints.clamped(count), innerRatio: 1)
    }

    /// A star: `count` outer points with an inner vertex between each pair, `innerRatio` of the way
    /// out. At a ratio of 1 the inner vertices reach the outer ones and the star becomes a polygon
    /// of twice as many sides — the same continuum Figma's Ratio handle travels.
    public static func starVertices(
        in rect: ToolRect, count: Int, innerRatio: Double
    ) -> [ToolPoint] {
        vertices(
            in: rect,
            count: ShapePoints.clamped(count),
            innerRatio: min(1, max(0.01, innerRatio))
        )
    }

    /// One generator for both: a polygon is a star whose inner vertices are omitted.
    ///
    /// The vertices are laid out on the unit circle and then stretched to *fill* the box, the way
    /// Figma's polygon does: a triangle stands on the bottom edge with its apex on the top one,
    /// rather than hiding inside an unseen circle with daylight on every side. That is also what
    /// keeps the selection box on the ink — the box the user dragged is the box the shape occupies.
    private static func vertices(in rect: ToolRect, count: Int, innerRatio: Double) -> [ToolPoint] {
        let isStar = innerRatio < 1
        let steps = isStar ? count * 2 : count
        let step = 2 * Double.pi / Double(steps)
        let top = -Double.pi / 2
        let unit = (0..<steps).map { index -> ToolPoint in
            let scale = isStar && !index.isMultiple(of: 2) ? innerRatio : 1
            let angle = top + step * Double(index)
            return ToolPoint(x: cos(angle) * scale, y: sin(angle) * scale)
        }
        let xs = unit.map(\.x)
        let ys = unit.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max(),
              maxX > minX, maxY > minY else { return unit }
        return unit.map {
            ToolPoint(
                x: rect.x + ($0.x - minX) / (maxX - minX) * rect.width,
                y: rect.y + ($0.y - minY) / (maxY - minY) * rect.height
            )
        }
    }

    /// Rotation about a chosen origin — the shape's centre by default, but Figma lets the origin
    /// move, so the caller passes it.
    public static func rotated(
        _ point: ToolPoint, around origin: ToolPoint, degrees: Double
    ) -> ToolPoint {
        guard degrees != 0 else { return point }
        let radians = degrees * .pi / 180
        let dx = point.x - origin.x
        let dy = point.y - origin.y
        return ToolPoint(
            x: origin.x + dx * cos(radians) - dy * sin(radians),
            y: origin.y + dx * sin(radians) + dy * cos(radians)
        )
    }

    /// Figma keeps rotation in −180…180 and flips the sign against CSS. This is the normalisation
    /// the numeric field writes back, so typing 190 reads back as −170 rather than drifting.
    public static func normalizedRotation(_ degrees: Double) -> Double {
        var value = degrees.truncatingRemainder(dividingBy: 360)
        if value > 180 { value -= 360 }
        if value < -180 { value += 360 }
        return value == -0 ? 0 : value
    }
}
