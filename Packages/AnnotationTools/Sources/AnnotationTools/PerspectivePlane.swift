import CoreGraphics
import Foundation
import simd

public struct PerspectiveLines: Codable, Hashable, Sendable {
    public struct Segment: Codable, Hashable, Sendable {
        public var start: CGPoint
        public var end: CGPoint

        public init(_ start: CGPoint, _ end: CGPoint) {
            self.start = start
            self.end = end
        }
    }

    public struct Pair: Codable, Hashable, Sendable {
        public var a: Segment
        public var b: Segment

        public init(_ a: Segment, _ b: Segment) {
            self.a = a
            self.b = b
        }
    }

    public var first: Pair
    public var second: Segment
    public var fourth: Segment?

    public init(first: Pair, second: Segment, fourth: Segment? = nil) {
        self.first = first
        self.second = second
        self.fourth = fourth
    }
}

public enum PerspectiveDirection: String, Codable, Hashable, Sendable {
    case first, second
}

public enum PerspectiveDegeneracy: Error, Hashable, Sendable {
    case shortSegment(PerspectiveDirection)
    case coincidentPair(PerspectiveDirection)
    case parallelDirections
    case noRightAngle
    case notConvex
    case crossesVanishingLine
}

/// The camera a three-line plane is solved under: square pixels, the principal point at the centre
/// of `picture`, and a horizontal field of view in degrees across its width.
public struct PerspectiveCamera: Hashable, Sendable {
    public var picture: CGRect
    public var fieldOfView: Double

    public init(picture: CGRect, fieldOfView: Double) {
        self.picture = picture
        self.fieldOfView = fieldOfView
    }

    public var focalLength: Double {
        picture.width / 2 / tan(PerspectiveFieldOfView.clamped(fieldOfView) * .pi / 360)
    }

    public var intrinsics: simd_double3x3 {
        let f = focalLength
        return simd_double3x3(rows: [
            SIMD3(f, 0, picture.midX), SIMD3(0, f, picture.midY), SIMD3(0, 0, 1)
        ])
    }
}

public struct PerspectivePlane: Equatable, Sendable {
    public let firstVanishingPoint: SIMD3<Double>
    public let secondVanishingPoint: SIMD3<Double>
    public let vanishingLine: SIMD3<Double>
    public let corners: [CGPoint]
    public let homography: simd_double3x3
    public let inverse: simd_double3x3

    public func image(of point: CGPoint) -> CGPoint? {
        Perspective.point(homography * SIMD3(point.x, point.y, 1))
    }

    public func plane(of point: CGPoint) -> CGPoint? {
        Perspective.point(inverse * SIMD3(point.x, point.y, 1))
    }
}

public typealias PerspectiveSolution = Result<PerspectivePlane, PerspectiveDegeneracy>

public enum Perspective {
    public static let minSegmentLength = 4.0
    public static let coincidenceDistance = 2.0
    public static let minCrossingSine = sin(Double.pi / 180)
    public static let minBasisDeterminant = 1e-12
    public static let minRelativeDepth = 1e-12

    /// Four lines fix the plane up to a projective map. Three need the camera: lines 1 and 2 give
    /// the first vanishing point, the second direction is taken at a right angle to it, and the
    /// cells come out square for that camera.
    public static func solve(_ lines: PerspectiveLines, camera: PerspectiveCamera) -> PerspectiveSolution {
        let seconds = [lines.second] + (lines.fourth.map { [$0] } ?? [])
        if [lines.first.a, lines.first.b].contains(where: { length($0) < minSegmentLength }) {
            return .failure(.shortSegment(.first))
        }
        if seconds.contains(where: { length($0) < minSegmentLength }) {
            return .failure(.shortSegment(.second))
        }
        if coincide(lines.first.a, lines.first.b) { return .failure(.coincidentPair(.first)) }
        if let fourth = lines.fourth, coincide(lines.second, fourth) {
            return .failure(.coincidentPair(.second))
        }
        let crossings = [lines.first.a, lines.first.b].flatMap { f in seconds.map { abs(sine(f, $0)) } }
        if crossings.contains(where: { $0 < minCrossingSine }) {
            return .failure(.parallelDirections)
        }
        return lines.fourth.map { fourLines(lines, fourth: $0) } ?? threeLines(lines, camera: camera)
    }

    private static func fourLines(_ lines: PerspectiveLines, fourth: PerspectiveLines.Segment) -> PerspectiveSolution {
        let f0 = line(lines.first.a), f1 = line(lines.first.b)
        let s0 = line(lines.second), s1 = line(fourth)
        let vanishing1 = normalize(cross(f0, f1)), vanishing2 = normalize(cross(s0, s1))
        let c00 = euclidean(cross(f0, s0)), c11 = euclidean(cross(f1, s1))

        let basis = simd_double3x3(columns: (vanishing1, vanishing2, c00))
        guard abs(basis.determinant) > minBasisDeterminant else { return .failure(.notConvex) }
        let scale = basis.inverse * c11
        return plane(simd_double3x3(columns: (scale.x * vanishing1, scale.y * vanishing2, scale.z * c00)))
    }

    /// Worked in camera rays, x = K⁻¹p, so the numbers are near 1. Direction 1 is the ray to the
    /// first vanishing point. Direction 2 is at a right angle to it and in the plane through the
    /// camera and line 3, whose normal is Kᵀl₃, so it is their cross product. That is the polar of
    /// the first vanishing point with respect to ω = K⁻ᵀK⁻¹, met with line 3. The homography is then
    /// [β·v₁, α·v₂, O]: O on lines 1 and 3, α putting (0, 1) on line 2, and β making K⁻¹H's first
    /// two columns equally long, which makes a cell square on the plane.
    private static func threeLines(_ lines: PerspectiveLines, camera: PerspectiveCamera) -> PerspectiveSolution {
        let k = camera.intrinsics, kInverse = k.inverse
        let f0 = line(lines.first.a), f1 = line(lines.first.b), s0 = line(lines.second)
        let vanishing1 = normalize(cross(f0, f1))
        let ray2 = cross(normalize(kInverse * vanishing1), normalize(k.transpose * s0))
        guard simd_length(ray2) > minCrossingSine else { return .failure(.noRightAngle) }
        let vanishing2 = normalize(k * ray2)
        let origin = euclidean(cross(f0, s0)), next = euclidean(cross(f1, s0))
        guard abs(simd_double3x3(columns: (vanishing1, vanishing2, normalize(origin))).determinant)
            > minBasisDeterminant
        else { return .failure(.notConvex) }

        let span = cross(origin, vanishing2)
        let atOrigin = dot(cross(next, vanishing2), span) / simd_length_squared(span)
        let alongSecond = dot(cross(next, origin), -span) / simd_length_squared(span)
        guard atOrigin > minBasisDeterminant else { return .failure(.crossesVanishingLine) }
        let alpha = alongSecond / atOrigin

        let reach = [lines.first.a.start, lines.first.a.end].max {
            abs(dot(s0, homogeneous($0))) < abs(dot(s0, homogeneous($1)))
        }!
        let side = dot(s0, homogeneous(reach)) * dot(s0, vanishing1) < 0 ? -1.0 : 1.0
        let beta = side * abs(alpha) * simd_length(kInverse * vanishing2) / simd_length(kInverse * vanishing1)

        return plane(simd_double3x3(columns: (beta * vanishing1, alpha * vanishing2, origin)))
    }

    private static func plane(_ raw: simd_double3x3) -> PerspectiveSolution {
        let homography = raw * (1 / frobenius(raw))
        let unit = [SIMD3<Double>(0, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 1, 1), SIMD3(0, 1, 1)]
        let mapped = unit.map { homography * $0 }
        switch mapped.filter({ $0.z > 0 }).count {
        case 4: break
        case 2: return .failure(.crossesVanishingLine)
        default: return .failure(.notConvex)
        }

        let centre = homography * SIMD3(0.5, 0.5, 1)
        let horizon = normalize(cross(homography.columns.0, homography.columns.1))
        return .success(PerspectivePlane(
            firstVanishingPoint: normalize(homography.columns.0),
            secondVanishingPoint: normalize(homography.columns.1),
            vanishingLine: dot(horizon, centre) < 0 ? -horizon : horizon,
            corners: mapped.compactMap(point),
            homography: homography,
            inverse: homography.inverse
        ))
    }

    public static func gridLines(
        _ plane: PerspectivePlane, cellsInside: Int, extend: Int, clip: CGRect
    ) -> [(CGPoint, CGPoint)] {
        guard cellsInside > 0, extend >= 0 else { return [] }
        let low = Double(-extend) / Double(cellsInside)
        let high = Double(cellsInside + extend) / Double(cellsInside)
        let steps = (-extend...(cellsInside + extend)).map { Double($0) / Double(cellsInside) }
        let h = plane.homography
        let lines = steps.flatMap { k in
            [
                (h * SIMD3(k, 0, 1), h.columns.1),
                (h * SIMD3(0, k, 1), h.columns.0)
            ]
        }
        return lines.compactMap { origin, direction in
            clipped(origin: origin, direction: direction, range: low...high, to: clip)
        }
    }

    static func clipped(
        origin: SIMD3<Double>, direction: SIMD3<Double>, range: ClosedRange<Double>, to rect: CGRect
    ) -> (CGPoint, CGPoint)? {
        let tiny = minRelativeDepth * max(simd_length(origin), simd_length(direction))
        let bounds: [(Double, Double)] = [
            (origin.z - tiny, direction.z),
            (origin.x - rect.minX * origin.z, direction.x - rect.minX * direction.z),
            (rect.maxX * origin.z - origin.x, rect.maxX * direction.z - direction.x),
            (origin.y - rect.minY * origin.z, direction.y - rect.minY * direction.z),
            (rect.maxY * origin.z - origin.y, rect.maxY * direction.z - direction.y)
        ]
        var lower = range.lowerBound, upper = range.upperBound
        for (a, b) in bounds {
            if b == 0 {
                if a < 0 { return nil }
            } else if b > 0 {
                lower = max(lower, -a / b)
            } else {
                upper = min(upper, -a / b)
            }
        }
        guard lower < upper,
              let start = point(origin + lower * direction),
              let end = point(origin + upper * direction)
        else { return nil }
        return (clamp(start, to: rect), clamp(end, to: rect))
    }

    static func point(_ v: SIMD3<Double>) -> CGPoint? {
        v.z > 0 ? CGPoint(x: v.x / v.z, y: v.y / v.z) : nil
    }

    private static func clamp(_ p: CGPoint, to rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, rect.minX), rect.maxX), y: min(max(p.y, rect.minY), rect.maxY))
    }

    private static func line(_ s: PerspectiveLines.Segment) -> SIMD3<Double> {
        cross(homogeneous(s.start), homogeneous(s.end))
    }

    private static func homogeneous(_ p: CGPoint) -> SIMD3<Double> { SIMD3(p.x, p.y, 1) }

    private static func length(_ s: PerspectiveLines.Segment) -> Double {
        hypot(s.end.x - s.start.x, s.end.y - s.start.y)
    }

    private static func distance(_ p: CGPoint, to l: SIMD3<Double>) -> Double {
        abs(l.x * p.x + l.y * p.y + l.z) / hypot(l.x, l.y)
    }

    private static func coincide(_ a: PerspectiveLines.Segment, _ b: PerspectiveLines.Segment) -> Bool {
        let near = { (s: PerspectiveLines.Segment, l: SIMD3<Double>) in
            max(distance(s.start, to: l), distance(s.end, to: l)) <= coincidenceDistance
        }
        return near(b, line(a)) || near(a, line(b))
    }

    private static func sine(_ a: PerspectiveLines.Segment, _ b: PerspectiveLines.Segment) -> Double {
        let da = SIMD2(a.end.x - a.start.x, a.end.y - a.start.y)
        let db = SIMD2(b.end.x - b.start.x, b.end.y - b.start.y)
        return (da.x * db.y - da.y * db.x) / (simd_length(da) * simd_length(db))
    }

    private static func euclidean(_ v: SIMD3<Double>) -> SIMD3<Double> { v / v.z }

    private static func frobenius(_ m: simd_double3x3) -> Double {
        sqrt(simd_length_squared(m.columns.0) + simd_length_squared(m.columns.1)
            + simd_length_squared(m.columns.2))
    }
}

public extension PerspectiveLines {
    var segments: [Segment] { [first.a, first.b, second] + (fourth.map { [$0] } ?? []) }

    var points: [CGPoint] { segments.flatMap { [$0.start, $0.end] } }

    init?(segments: [Segment]) {
        guard (3...4).contains(segments.count) else { return nil }
        self.init(
            first: Pair(segments[0], segments[1]), second: segments[2],
            fourth: segments.count == 4 ? segments[3] : nil
        )
    }

    init?(points: [CGPoint]) {
        guard points.count.isMultiple(of: 2) else { return nil }
        self.init(segments: stride(from: 0, to: points.count, by: 2).map { Segment(points[$0], points[$0 + 1]) })
    }

    static func direction(ofSegment index: Int) -> PerspectiveDirection {
        index < 2 ? .first : .second
    }
}

public extension PerspectiveDirection {
    var name: String { self == .first ? "first direction" : "second direction" }
}

public extension PerspectiveDegeneracy {
    var reason: String {
        switch self {
        case .shortSegment(let direction): "An edge of the \(direction.name) is too short"
        case .coincidentPair(let direction):
            "Lines of the \(direction.name) are almost the same line"
        case .parallelDirections: "The two directions are almost parallel"
        case .noRightAngle: "Line 3 cannot be at a right angle to lines 1 and 2 with this field of view"
        case .notConvex: "The lines do not frame a four-sided area"
        case .crossesVanishingLine: "The framed area crosses the horizon"
        }
    }
}

public enum PerspectiveGrid {
    public static let cells = 1...8
    public static let defaultCells = 4
    public static let extraCells = 2

    public static func clamped(_ count: Int) -> Int {
        min(max(count, cells.lowerBound), cells.upperBound)
    }
}

public enum PerspectiveFieldOfView {
    public static let degrees = 10.0...120.0
    public static let defaultDegrees = 60.0

    public static func clamped(_ value: Double) -> Double {
        min(max(value, degrees.lowerBound), degrees.upperBound)
    }
}

public extension PerspectivePlane {
    func contains(_ point: CGPoint) -> Bool {
        guard let local = plane(of: point) else { return false }
        return (0...1).contains(local.x) && (0...1).contains(local.y)
    }
}

public extension Perspective {
    static func isAtInfinity(_ v: SIMD3<Double>) -> Bool {
        abs(v.z) < minRelativeDepth * simd_length(v)
    }

    static func extended(
        _ segment: PerspectiveLines.Segment, toward vanishing: SIMD3<Double>, clip: CGRect
    ) -> (CGPoint, CGPoint)? {
        if isAtInfinity(vanishing) {
            return clipped(
                origin: SIMD3(Double(segment.start.x), Double(segment.start.y), 1),
                direction: SIMD3(vanishing.x, vanishing.y, 0),
                range: -Double.infinity...Double.infinity, to: clip
            )
        }
        let v = vanishing.z < 0 ? -vanishing : vanishing
        let target = CGPoint(x: v.x / v.z, y: v.y / v.z)
        let near = [segment.start, segment.end].min {
            hypot($0.x - target.x, $0.y - target.y) < hypot($1.x - target.x, $1.y - target.y)
        }!
        let origin = SIMD3(Double(near.x), Double(near.y), 1)
        return clipped(origin: origin, direction: v - origin, range: 0...1, to: clip)
    }

    static func horizon(_ plane: PerspectivePlane, clip: CGRect) -> (CGPoint, CGPoint)? {
        let l = plane.vanishingLine
        let normal = l.x * l.x + l.y * l.y
        guard normal > minRelativeDepth * simd_length_squared(l) else { return nil }
        let (x, y) = (Double(clip.midX), Double(clip.midY))
        let k = (l.x * x + l.y * y + l.z) / normal
        return clipped(
            origin: SIMD3(x - k * l.x, y - k * l.y, 1),
            direction: SIMD3(-l.y, l.x, 0),
            range: -Double.infinity...Double.infinity, to: clip
        )
    }
}
