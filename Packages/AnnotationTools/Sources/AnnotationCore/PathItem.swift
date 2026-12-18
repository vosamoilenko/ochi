import AnnotationTools
import SwiftUI

// MARK: - A pen path inside an Item

/// The anchors of a path, stored in the same flat point list every other item uses: three points per
/// anchor — the handle coming in, the anchor, the handle going out.
///
/// Keeping them in `points` is not a trick, it is what makes the rest of the app free: moving,
/// scaling and rotating a path is the same `map` over points as moving a freehand mark, because an
/// affine map of a Bézier's control points is exactly the same map of its curve.
public extension Item {
    var pathShape: PathShape? {
        get {
            guard tool == .path, points.count >= 3, points.count % 3 == 0 else { return nil }
            let nodes = stride(from: 0, to: points.count, by: 3).map { index in
                PathNode(
                    point: ToolPoint(points[index + 1]),
                    inHandle: ToolPoint(points[index]),
                    outHandle: ToolPoint(points[index + 2])
                )
            }
            return PathShape(nodes: nodes, isClosed: isClosed)
        }
        set {
            guard let newValue else { return }
            points = newValue.nodes.flatMap { [$0.inHandle.cg, $0.point.cg, $0.outHandle.cg] }
            isClosed = newValue.isClosed
        }
    }
}

// MARK: - Outline

public extension ShapePath {
    /// The curve itself: one cubic per segment, each steered by the outgoing handle of the anchor it
    /// leaves and the incoming handle of the anchor it reaches. A corner's handles sit on its
    /// anchor, which makes that cubic a straight line — so lines and curves need no separate case.
    static func bezier(_ shape: PathShape) -> Path {
        var path = Path()
        guard let first = shape.nodes.first else { return path }
        path.move(to: first.point.cg)
        for index in 1..<max(1, shape.nodes.count) {
            path.addSegment(from: shape.nodes[index - 1], to: shape.nodes[index])
        }
        if shape.isClosed, let last = shape.nodes.last {
            path.addSegment(from: last, to: first)
            path.closeSubpath()
        }
        return path
    }

    /// The segment the pen would add if you clicked where the pointer is.
    static func bezierPreview(from node: PathNode, to point: CGPoint) -> Path {
        var path = Path()
        path.move(to: node.point.cg)
        path.addSegment(from: node, to: PathNode(corner: ToolPoint(point)))
        return path
    }
}

public extension Path {
    fileprivate mutating func addSegment(from: PathNode, to: PathNode) {
        addCurve(to: to.point.cg, control1: from.outHandle.cg, control2: to.inHandle.cg)
    }
}
