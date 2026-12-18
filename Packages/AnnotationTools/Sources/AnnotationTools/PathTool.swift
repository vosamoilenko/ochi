import Foundation

/// One anchor of a Bézier path, stated the way Figma and Illustrator state it: a point on the curve
/// plus the two control points that decide how the curve arrives at it and how it leaves.
///
/// Handles are absolute, not offsets, so every transform a host already applies to a point list —
/// move, scale, rotate — transforms a node correctly with no special case.
public struct PathNode: Codable, Equatable, Sendable {
    public var point: ToolPoint
    /// Where the segment *into* this node aims. Equal to `point` for a corner.
    public var inHandle: ToolPoint
    /// Where the segment *out of* this node aims. Equal to `point` for a corner.
    public var outHandle: ToolPoint

    public init(point: ToolPoint, inHandle: ToolPoint, outHandle: ToolPoint) {
        self.point = point
        self.inHandle = inHandle
        self.outHandle = outHandle
    }

    /// A click, not a drag: both handles collapsed onto the anchor.
    public init(corner point: ToolPoint) {
        self.init(point: point, inHandle: point, outHandle: point)
    }

    /// A drag out of the anchor: the handle you pulled, and its mirror on the far side.
    public init(smooth point: ToolPoint, outHandle: ToolPoint) {
        self.init(point: point, inHandle: outHandle.reflected(about: point), outHandle: outHandle)
    }

    public var isCorner: Bool { point.isNear(inHandle) && point.isNear(outHandle) }

    /// Handles of equal length on one line through the anchor — the state a plain drag produces and
    /// an Option-drag breaks.
    public var isMirrored: Bool {
        !isCorner && inHandle.isNear(outHandle.reflected(about: point))
    }

    public func moved(dx: Double, dy: Double) -> PathNode {
        PathNode(
            point: point.moved(dx: dx, dy: dy),
            inHandle: inHandle.moved(dx: dx, dy: dy),
            outHandle: outHandle.moved(dx: dx, dy: dy)
        )
    }

    /// Moves the anchor and takes its handles with it, which is what dragging an anchor means.
    public func movedAnchor(to next: ToolPoint) -> PathNode {
        moved(dx: next.x - point.x, dy: next.y - point.y)
    }

    /// Sets one handle. Unless the pair is broken, the other follows it across the anchor.
    public func settingHandle(_ side: PathHandle, to target: ToolPoint, mirrored: Bool) -> PathNode {
        var node = self
        switch side {
        case .out:
            node.outHandle = target
            if mirrored { node.inHandle = target.reflected(about: point) }
        case .in:
            node.inHandle = target
            if mirrored { node.outHandle = target.reflected(about: point) }
        }
        return node
    }
}

public enum PathHandle: Equatable, Sendable {
    case `in`
    case out
}

/// A whole path: its anchors, and whether the last one runs back into the first.
public struct PathShape: Codable, Equatable, Sendable {
    public var nodes: [PathNode]
    public var isClosed: Bool

    public init(nodes: [PathNode] = [], isClosed: Bool = false) {
        self.nodes = nodes
        self.isClosed = isClosed
    }

    public var isEmpty: Bool { nodes.isEmpty }
    /// Two anchors is the least that draws anything.
    public var isDrawable: Bool { nodes.count > 1 }
}

/// The pen, as pure state. Every operation takes a shape and returns a new one, so the host owns
/// exactly one mutable thing — the draft — and undo is a matter of keeping old values.
public enum PathTool {
    /// How close the pointer must come to an anchor or handle to grab it.
    public static let grabRadius: Double = 8

    // MARK: Building

    /// Adds an anchor. `snapped` is Shift: the new anchor lands on a 45° ray from the last one.
    public static func appending(
        _ shape: PathShape,
        at point: ToolPoint,
        snapped: Bool = false
    ) -> PathShape {
        guard !shape.isClosed else { return shape }
        var next = shape
        let landing = snapped && !shape.nodes.isEmpty
            ? ToolGeometry.snappedTo45(from: shape.nodes[shape.nodes.count - 1].point, to: point)
            : point
        next.nodes.append(PathNode(corner: landing))
        return next
    }

    /// The drag that follows a click: it shapes the handles of the anchor just placed. `mirrored` is
    /// off for an Option-drag, which pulls one side only and leaves a cusp.
    public static func draggingHandle(
        _ shape: PathShape,
        of index: Int,
        side: PathHandle,
        to point: ToolPoint,
        mirrored: Bool = true
    ) -> PathShape {
        guard shape.nodes.indices.contains(index) else { return shape }
        var next = shape
        next.nodes[index] = next.nodes[index].settingHandle(side, to: point, mirrored: mirrored)
        return next
    }

    public static func movingNode(_ shape: PathShape, at index: Int, to point: ToolPoint) -> PathShape {
        guard shape.nodes.indices.contains(index) else { return shape }
        var next = shape
        next.nodes[index] = next.nodes[index].movedAnchor(to: point)
        return next
    }

    /// Runs the last anchor back into the first. Only a path with a body to enclose can close.
    public static func closing(_ shape: PathShape) -> PathShape {
        guard shape.nodes.count > 2 else { return shape }
        var next = shape
        next.isClosed = true
        return next
    }

    public static func removingNode(_ shape: PathShape, at index: Int) -> PathShape {
        guard shape.nodes.indices.contains(index) else { return shape }
        var next = shape
        next.nodes.remove(at: index)
        if next.nodes.count < 3 { next.isClosed = false }
        return next
    }

    /// Option-click on an anchor: a corner becomes smooth, a smooth anchor becomes a corner. The
    /// smooth form is derived from the neighbours, so the curve keeps going the way it was going.
    public static func togglingSmooth(_ shape: PathShape, at index: Int) -> PathShape {
        guard shape.nodes.indices.contains(index) else { return shape }
        var next = shape
        let node = next.nodes[index]
        if node.isCorner {
            next.nodes[index] = smoothed(node, in: shape, at: index)
        } else {
            next.nodes[index] = PathNode(corner: node.point)
        }
        return next
    }

    /// Handles along the chord between the neighbours, each a third of the shorter arm — the
    /// Catmull-Rom tangent every vector editor uses for "make this smooth".
    static func smoothed(_ node: PathNode, in shape: PathShape, at index: Int) -> PathNode {
        let count = shape.nodes.count
        guard count > 1 else { return node }
        let previous = neighbour(shape, of: index, offset: -1)?.point ?? node.point
        let following = neighbour(shape, of: index, offset: 1)?.point ?? node.point
        let dx = following.x - previous.x
        let dy = following.y - previous.y
        let length = hypot(dx, dy)
        guard length > 0 else { return node }
        let reach = min(node.point.distance(to: previous), node.point.distance(to: following)) / 3
        let unit = ToolPoint(x: dx / length, y: dy / length)
        return PathNode(
            point: node.point,
            inHandle: node.point.moved(dx: -unit.x * reach, dy: -unit.y * reach),
            outHandle: node.point.moved(dx: unit.x * reach, dy: unit.y * reach)
        )
    }

    private static func neighbour(_ shape: PathShape, of index: Int, offset: Int) -> PathNode? {
        let count = shape.nodes.count
        let wanted = index + offset
        if shape.isClosed { return shape.nodes[((wanted % count) + count) % count] }
        return shape.nodes.indices.contains(wanted) ? shape.nodes[wanted] : nil
    }

    // MARK: Hit testing

    /// The anchor under the pointer, front-most first — the newest anchor wins a tie, because it is
    /// the one the pen just put there.
    public static func node(
        in shape: PathShape,
        at point: ToolPoint,
        radius: Double = grabRadius
    ) -> Int? {
        shape.nodes.indices.reversed().first { shape.nodes[$0].point.distance(to: point) <= radius }
    }

    /// The handle under the pointer. Only anchors listed in `exposed` offer one: a vector editor
    /// shows handles for what you are working on, and grabbing an invisible handle is a trap.
    public static func handle(
        in shape: PathShape,
        at point: ToolPoint,
        exposed: Set<Int>? = nil,
        radius: Double = grabRadius
    ) -> (index: Int, side: PathHandle)? {
        for index in shape.nodes.indices.reversed() {
            if let exposed, !exposed.contains(index) { continue }
            let node = shape.nodes[index]
            guard !node.isCorner else { continue }
            if node.outHandle.distance(to: point) <= radius { return (index, .out) }
            if node.inHandle.distance(to: point) <= radius { return (index, .in) }
        }
        return nil
    }

    /// Whether a click here would close the path: on the first anchor, with enough body behind it.
    public static func closes(
        _ shape: PathShape,
        at point: ToolPoint,
        radius: Double = grabRadius
    ) -> Bool {
        guard !shape.isClosed, shape.nodes.count > 2, let first = shape.nodes.first else { return false }
        return first.point.distance(to: point) <= radius
    }

    /// Whether a click here would end an open path: on its last anchor.
    public static func ends(
        _ shape: PathShape,
        at point: ToolPoint,
        radius: Double = grabRadius
    ) -> Bool {
        guard !shape.isClosed, shape.isDrawable, let last = shape.nodes.last else { return false }
        return last.point.distance(to: point) <= radius
    }
}

// MARK: - Point arithmetic

extension ToolPoint {
    public func moved(dx: Double, dy: Double) -> ToolPoint {
        ToolPoint(x: x + dx, y: y + dy)
    }

    public func distance(to other: ToolPoint) -> Double {
        hypot(other.x - x, other.y - y)
    }

    /// This point turned through `pivot` — how a handle finds its twin on the far side of the
    /// anchor.
    public func reflected(about pivot: ToolPoint) -> ToolPoint {
        ToolPoint(x: 2 * pivot.x - x, y: 2 * pivot.y - y)
    }

    func isNear(_ other: ToolPoint, tolerance: Double = 0.01) -> Bool {
        distance(to: other) <= tolerance
    }
}
