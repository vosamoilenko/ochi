import AnnotationTools
import CoreGraphics
import Foundation
import simd

// MARK: - A projective map

/// (x, y) → (X/W, Y/W) for (X, Y, W) = M·(x, y, 1). A point is in front while W > 0.
public struct Homography: Equatable, Sendable {
    public let matrix: simd_double3x3

    public init(_ matrix: simd_double3x3) { self.matrix = matrix }

    public func homogeneous(_ p: CGPoint) -> SIMD3<Double> { matrix * SIMD3(Double(p.x), Double(p.y), 1) }

    public func depth(_ p: CGPoint) -> Double { homogeneous(p).z }

    public func apply(_ p: CGPoint) -> CGPoint? {
        let v = homogeneous(p)
        return v.z > 0 ? CGPoint(x: v.x / v.z, y: v.y / v.z) : nil
    }

    /// d(image)/d(x, y) at `p`, as two picture vectors per unit step along x and along y.
    public func jacobian(at p: CGPoint) -> simd_double2x2 {
        let v = homogeneous(p)
        let column = { (c: SIMD3<Double>) in
            SIMD2(c.x * v.z - v.x * c.z, c.y * v.z - v.y * c.z) / (v.z * v.z)
        }
        return simd_double2x2(columns: (column(matrix.columns.0), column(matrix.columns.1)))
    }

    public var inverse: Homography { Homography(matrix.inverse) }
}

// MARK: - Plane space

/// Where an attached mark's numbers live (ADR 0005).
///
/// Plane space is the plane's (u, v) under a similarity: `uv = frame(P)`. The frame is fixed at the
/// quad's centre so that there one plane unit is one picture pixel, its x axis runs along whichever
/// grid direction looks most left-to-right, and it is right-handed on screen, so type never comes
/// out mirrored. A point at the quad's centre therefore has the same numbers in both spaces.
public enum PlaneSpace {
    public static func frame(for plane: PerspectivePlane) -> CGAffineTransform? {
        let h = Homography(plane.homography)
        let centre = CGPoint(x: 0.5, y: 0.5)
        guard let anchor = h.apply(centre) else { return nil }
        let j = h.jacobian(at: centre)
        let scale = sqrt(abs(j.determinant))
        guard scale > 0, scale.isFinite else { return nil }
        let axes = [SIMD2<Double>(1, 0), SIMD2(-1, 0), SIMD2(0, 1), SIMD2(0, -1)].map { a in
            let b = SIMD2(-a.y, a.x)
            let q = simd_double2x2(columns: (a, b))
            return (j * q).determinant > 0 ? q : simd_double2x2(columns: (a, -b))
        }
        let q = axes.max { simd_normalize(j * $0.columns.0).x < simd_normalize(j * $1.columns.0).x }!
        let a = q * (1 / scale)
        let shift = SIMD2(0.5, 0.5) - a * SIMD2(Double(anchor.x), Double(anchor.y))
        return CGAffineTransform(
            a: a.columns.0.x, b: a.columns.0.y, c: a.columns.1.x, d: a.columns.1.y,
            tx: shift.x, ty: shift.y
        )
    }

    /// Every plane that carries marks gets its frame written down, so later edits to its lines move
    /// the marks with the surface instead of re-deriving their units. `nil` when nothing changes.
    static func freezingFrames(_ items: [Item], picture: CGRect) -> [Item]? {
        let carried = Set(items.compactMap(\.plane))
        guard !carried.isEmpty else { return nil }
        var changed = false
        let next = items.map { item -> Item in
            guard item.tool == .perspective, item.planeFrame == nil, carried.contains(item.id),
                  let plane = item.perspectivePlane(in: picture), let frame = frame(for: plane)
            else { return item }
            changed = true
            var frozen = item
            frozen.planeFrame = frame
            return frozen
        }
        return changed ? next : nil
    }
}

public extension Item {
    /// This plane's frame: the frozen one, or the one its lines give now.
    func planeSpaceFrame(in picture: CGRect) -> CGAffineTransform? {
        planeFrame ?? perspectivePlane(in: picture).flatMap(PlaneSpace.frame)
    }

    /// The plane-space projection of a perspective item, or `nil` while it does not solve.
    func planeProjection(in picture: CGRect) -> PlaneProjection? {
        guard let plane = perspectivePlane(in: picture), let frame = planeSpaceFrame(in: picture) else {
            return nil
        }
        return PlaneProjection(plane: plane, frame: frame)
    }

    /// The item's own outline box, turned the way it is drawn: four points in its own space.
    func turnedCorners(in picture: CGRect) -> [CGPoint] {
        let box = outline(in: picture)
        let pivot = ToolPoint(center)
        return [
            CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
            CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)
        ].map { ToolGeometry.rotated(ToolPoint($0), around: pivot, degrees: -rotation).cg }
    }
}

// MARK: - Projecting plane-space geometry

/// Plane space → picture, normalised so W = 1 at the plane's quad centre.
///
/// W is affine in plane space and W = 0 is the line that lands at infinity in the picture; behind
/// it (W < 0) a point would land past the horizon. Geometry is clipped to `W ≥ minDepth` in plane
/// space before anything is divided, so nothing is ever drawn beyond the vanishing line.
public struct PlaneProjection: Equatable, Sendable {
    public static let minDepth = 1e-3

    public let forward: Homography
    public let backward: Homography

    public init(plane: PerspectivePlane, frame: CGAffineTransform) {
        let f = simd_double3x3(rows: [
            SIMD3(frame.a, frame.c, frame.tx), SIMD3(frame.b, frame.d, frame.ty), SIMD3(0, 0, 1)
        ])
        let depth = (plane.homography * SIMD3(0.5, 0.5, 1)).z
        self.init(plane.homography * f * (1 / depth))
    }

    init(_ matrix: simd_double3x3) {
        forward = Homography(matrix)
        backward = forward.inverse
    }

    public func image(of p: CGPoint) -> CGPoint? {
        forward.depth(p) >= Self.minDepth ? forward.apply(p) : nil
    }

    public func local(of p: CGPoint) -> CGPoint? {
        backward.apply(p).flatMap { forward.depth($0) >= Self.minDepth ? $0 : nil }
    }

    /// Picture pixels per plane unit at `p`, area-wise.
    public func scale(at p: CGPoint) -> Double { sqrt(abs(forward.jacobian(at: p).determinant)) }

    /// The same projection with an item's turn folded in front of it, so the item is drawn in its
    /// own unturned space.
    public func turned(_ item: Item) -> PlaneProjection {
        guard item.rotation != 0 else { return self }
        let c = item.center
        let t = CGAffineTransform(translationX: c.x, y: c.y)
            .rotated(by: -item.rotation * .pi / 180)
            .translatedBy(x: -c.x, y: -c.y)
        let m = simd_double3x3(rows: [SIMD3(t.a, t.c, t.tx), SIMD3(t.b, t.d, t.ty), SIMD3(0, 0, 1)])
        return PlaneProjection(forward.matrix * m)
    }

    /// A closed polygon, clipped to the front and projected.
    public func polygon(_ points: [CGPoint]) -> [CGPoint] {
        clipped(points).compactMap(forward.apply)
    }

    /// A path in plane space as a filled outline in the picture: curves are flattened finely enough
    /// that the projected chords stay within `tolerance` picture pixels, every subpath is closed
    /// and clipped to the front, then each point is projected. Fill the result; never stroke it.
    public func project(_ path: CGPath, tolerance: Double = 0.2) -> CGPath {
        var contours: [[CGPoint]] = []
        var current: [CGPoint] = []
        func flush() {
            if current.count > 2 { contours.append(current) }
            current = []
        }
        path.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint:
                flush()
                current = [e.points[0]]
            case .addLineToPoint:
                current.append(e.points[0])
            case .addQuadCurveToPoint:
                let p0 = current.last ?? e.points[0], c = e.points[0], p3 = e.points[1]
                let c1 = CGPoint(x: p0.x + (c.x - p0.x) * 2 / 3, y: p0.y + (c.y - p0.y) * 2 / 3)
                let c2 = CGPoint(x: p3.x + (c.x - p3.x) * 2 / 3, y: p3.y + (c.y - p3.y) * 2 / 3)
                flatten(p0, c1, c2, p3, tolerance: tolerance, depth: 0, into: &current)
            case .addCurveToPoint:
                let p0 = current.last ?? e.points[0]
                flatten(p0, e.points[0], e.points[1], e.points[2], tolerance: tolerance, depth: 0, into: &current)
            case .closeSubpath:
                flush()
            @unknown default:
                break
            }
        }
        flush()
        let out = CGMutablePath()
        for contour in contours {
            let projected = polygon(contour)
            guard projected.count > 2 else { continue }
            out.addLines(between: projected)
            out.closeSubpath()
        }
        return out
    }

    private func flatten(
        _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint,
        tolerance: Double, depth: Int, into out: inout [CGPoint]
    ) {
        let control = [p0, p1, p2, p3]
        if control.allSatisfy({ forward.depth($0) >= Self.minDepth }) {
            // A projected Bézier is a rational Bézier on the projected control points, with
            // positive weights here, so it lies in their hull: a flat projected hull is a flat curve.
            let q = control.compactMap(forward.apply)
            if depth >= 16 || Self.flatness(q) <= tolerance {
                out.append(p3)
                return
            }
        } else if depth >= 6 {
            out.append(p3)
            return
        }
        let m = { (a: CGPoint, b: CGPoint) in CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        let a = m(p0, p1), b = m(p1, p2), c = m(p2, p3)
        let ab = m(a, b), bc = m(b, c), mid = m(ab, bc)
        flatten(p0, a, ab, mid, tolerance: tolerance, depth: depth + 1, into: &out)
        flatten(mid, bc, c, p3, tolerance: tolerance, depth: depth + 1, into: &out)
    }

    private static func flatness(_ q: [CGPoint]) -> Double {
        let (a, b) = (q[0], q[3])
        let d = CGPoint(x: b.x - a.x, y: b.y - a.y)
        let span = hypot(d.x, d.y)
        return [q[1], q[2]].map { p in
            span < 1e-9
                ? hypot(p.x - a.x, p.y - a.y)
                : abs((p.x - a.x) * d.y - (p.y - a.y) * d.x) / span
        }.max()!
    }

    /// Sutherland–Hodgman against `W ≥ minDepth`. W is affine in plane space, so the cut is exact.
    private func clipped(_ points: [CGPoint]) -> [CGPoint] {
        let depths = points.map { forward.depth($0) - Self.minDepth }
        guard depths.contains(where: { $0 < 0 }) else { return points }
        return points.indices.flatMap { i -> [CGPoint] in
            let j = (i + 1) % points.count
            let (a, b, da, db) = (points[i], points[j], depths[i], depths[j])
            let keep = da >= 0 ? [a] : []
            guard (da >= 0) != (db >= 0) else { return keep }
            let t = da / (da - db)
            return keep + [CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)]
        }
    }
}

// MARK: - Which space an item is drawn in

public enum Placement: Equatable, Sendable {
    /// Picture pixels: an unattached item, or one whose plane is no longer in the document.
    case picture
    /// Plane space, through this projection (without the item's own turn).
    case plane(PlaneProjection)
    /// On a plane that does not solve right now. Not drawn, not hit.
    case unavailable
}

/// Every plane's projection, solved once for a walk over the items.
public struct PlaneIndex: Sendable {
    private var planes: [UUID: PlaneProjection?] = [:]

    public static let none = PlaneIndex()

    private init() {}

    public init(_ items: [Item], picture: CGRect) {
        guard items.contains(where: { $0.plane != nil }) else { return }
        for item in items where item.tool == .perspective {
            planes[item.id] = .some(item.planeProjection(in: picture))
        }
    }

    public func projection(onPlane id: UUID) -> PlaneProjection? { planes[id] ?? nil }

    public func placement(of item: Item) -> Placement {
        guard let id = item.plane, let entry = planes[id] else { return .picture }
        return entry.map(Placement.plane) ?? .unavailable
    }
}

// MARK: - Carrying an item between spaces

extension Item {
    /// The same mark through a projective map, as a flat mark of the same kind: a point-drawn mark
    /// has every point carried; a box keeps its kind and is carried at its centre — moved there,
    /// turned and sized by the map's local derivative. Lengths in the style follow the local scale.
    func carried(through map: Homography) -> Item? {
        if isPointDrawn {
            let flat = bakingRotation()
            let anchor = flat.center
            guard map.depth(anchor) > 0 else { return nil }
            var copy = flat
            copy.points = flat.points.map { p in
                let v = map.homogeneous(p)
                let w = max(v.z, PlaneProjection.minDepth * map.depth(anchor))
                return CGPoint(x: v.x / w, y: v.y / w)
            }
            copy.style = style.scaled(by: sqrt(abs(map.jacobian(at: anchor).determinant)))
            return copy
        }
        let c = center
        guard let target = map.apply(c) else { return nil }
        let j = map.jacobian(at: c)
        let r = -rotation * .pi / 180
        let vx = j * SIMD2(cos(r), sin(r)), vy = j * SIMD2(-sin(r), cos(r))
        let k = sqrt(abs(j.determinant))
        var copy = self
        copy.rotation = ToolGeometry.normalizedRotation(-atan2(vx.y, vx.x) * 180 / .pi)
        copy.style = style.scaled(by: k)
        if Self.typeSizedTools.contains(tool) {
            if tool == .text, points.count > 1 {
                let box = rect
                copy.points = [box.origin, CGPoint(x: box.minX + box.width * k, y: box.minY + box.height * k)]
            }
        } else {
            let (sx, sy) = isAspectLocked ? (k, k) : (simd_length(vx), simd_length(vy))
            let box = frame
            copy.frame = CGRect(
                x: c.x - box.width * sx / 2, y: c.y - box.height * sy / 2,
                width: box.width * sx, height: box.height * sy
            )
        }
        let now = copy.center
        return copy.moved(by: CGSize(width: target.x - now.x, height: target.y - now.y))
    }
}

// MARK: - The document's side

public extension Doc {
    var planes: PlaneIndex { cachedPlanes }

    func placement(of item: Item) -> Placement { planes.placement(of: item) }

    /// Plane space → picture for marks on `id`, or `nil` when it is not a plane that solves.
    func projection(onPlane id: Item.ID) -> PlaneProjection? {
        item(id)?.planeProjection(in: bounds)
    }

    /// A picture point in the plane space of `id`.
    func planePoint(_ point: CGPoint, onPlane id: Item.ID) -> CGPoint? {
        projection(onPlane: id)?.local(of: point)
    }

    /// A plane-space point of `id`, in the picture.
    func picturePoint(_ point: CGPoint, onPlane id: Item.ID) -> CGPoint? {
        projection(onPlane: id)?.image(of: point)
    }

    /// The item's turned outline as the picture shows it: four corners for a flat item, the
    /// projected (and clipped) quad for one on a plane, nothing while its plane does not solve.
    func pictureCorners(of item: Item, planes: PlaneIndex? = nil) -> [CGPoint] {
        switch (planes ?? self.planes).placement(of: item) {
        case .picture: item.turnedCorners(in: bounds)
        case .plane(let p): p.polygon(item.turnedCorners(in: bounds))
        case .unavailable: []
        }
    }

    /// What selection, hover and the marquee box an item by. Unturned for a flat item, as before;
    /// the projected quad's box for one on a plane; `.null` while its plane does not solve.
    func pictureOutline(of item: Item, planes: PlaneIndex? = nil) -> CGRect {
        let index = planes ?? self.planes
        if case .picture = index.placement(of: item) { return item.outline(in: bounds) }
        let corners = pictureCorners(of: item, planes: index)
        return corners.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    func contains(
        _ item: Item, _ point: CGPoint, tolerance: CGFloat = Item.grabMargin, planes: PlaneIndex? = nil
    ) -> Bool {
        switch (planes ?? self.planes).placement(of: item) {
        case .picture:
            return item.contains(point, tolerance: tolerance, in: bounds)
        case .plane(let p):
            guard let local = p.local(of: point) else { return false }
            return item.contains(local, tolerance: tolerance / p.scale(at: local), in: bounds)
        case .unavailable:
            return false
        }
    }

    /// Lays items on a plane: each is carried into its plane space so it starts where it was, the
    /// size it was, now foreshortened with the surface. A plane, a crop, an item already on this
    /// plane, or a plane that does not solve leaves the doc unchanged for that item.
    func attaching(_ ids: Set<Item.ID>, to planeID: Item.ID) -> Doc {
        let flat = detaching(ids.subtracting(items.filter { $0.plane == planeID }.map(\.id)))
        var next = flat
        if let index = next.index(of: planeID), next.items[index].planeFrame == nil {
            next.items[index].planeFrame = next.items[index].planeSpaceFrame(in: bounds)
        }
        guard let projection = next.projection(onPlane: planeID) else { return self }
        next.items = next.items.map { item in
            guard ids.contains(item.id), item.plane == nil, Self.attachable(item.tool),
                  var carried = item.carried(through: projection.backward) else { return item }
            carried.plane = planeID
            return carried
        }
        return next
    }

    static func attachable(_ tool: ToolID) -> Bool {
        ![.perspective, .crop, .eraser, .select].contains(tool)
    }

    /// Takes items off their planes and flattens them onto the picture where they show, keeping
    /// their kind. An item whose plane does not solve keeps its numbers, which were picture pixels
    /// at the plane's centre when the frame was frozen.
    func detaching(_ ids: Set<Item.ID>) -> Doc {
        let index = planes
        var next = self
        next.items = items.map { item in
            guard ids.contains(item.id), item.plane != nil else { return item }
            var flat = item
            if case .plane(let p) = index.placement(of: item), let carried = item.carried(through: p.forward) {
                flat = carried
            }
            flat.plane = nil
            return flat
        }
        return next
    }
}
