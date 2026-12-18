import AnnotationTools
import CoreGraphics
import Foundation

// MARK: - Scaling and turning an item about a point that is not its own

/// The geometry behind the modal G / S / R transforms: an item scaled or turned about a pivot the
/// whole selection shares, as a new item.
///
/// Two kinds of item, two ways of carrying the change:
///
/// - **Drawn from points** — pen, marker, line, arrow, connector, path. The point list *is* the
///   ink, so the map is applied to the points themselves and the result is exact for any affine
///   map, a Bézier's handles included. Any rotation the item already wore is baked into its points
///   first, so the result has `rotation == 0` and states only what it looks like.
/// - **A box** — rectangle, ellipse, polygon, star, picture, text, badge, sticky note, and the
///   rectangles that carry a blur or a pixelate. The box keeps its numbers: its centre is carried
///   by the map, its size is scaled, and a turn is added to `rotation`, which the painter honours
///   for every kind.
public extension Item {
    /// Kinds whose ink is their point list.
    static let pointDrawnTools: Set<ToolID> = [
        .pen, .marker, .line, .arrow, .connector, .path, .perspective
    ]

    /// Kinds whose size is their type size rather than their box, so they can only grow evenly.
    static let typeSizedTools: Set<ToolID> = [.text, .badge, .stickyNote]

    var isPointDrawn: Bool { Self.pointDrawnTools.contains(tool) }

    /// The box the item covers on screen: its outline turned the way the painter turns it, then
    /// boxed again. What the selection's centre and every snap line are measured from.
    func visualBounds(in picture: CGRect) -> CGRect {
        let box = outline(in: picture)
        guard rotation != 0 else { return box }
        let pivot = ToolPoint(center)
        let corners = [
            CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
            CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY)
        ].map { ToolGeometry.rotated(ToolPoint($0), around: pivot, degrees: -rotation).cg }
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        return CGRect(
            x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!
        )
    }

    /// The same ink with its turn written into the points. Only meaningful for a point-drawn item;
    /// a box keeps its turn as a number.
    func bakingRotation() -> Item {
        guard rotation != 0, isPointDrawn else { return self }
        let pivot = ToolPoint(center)
        var copy = self
        copy.points = points.map {
            ToolGeometry.rotated(ToolPoint($0), around: pivot, degrees: -rotation).cg
        }
        copy.rotation = 0
        return copy
    }

    /// Turned about `pivot` by `degrees` as the screen sees it: positive is clockwise on a y-down
    /// canvas, the direction `atan2` grows in. The panel counts the other way, so a box's
    /// `rotation` loses what the screen gains.
    func rotated(byScreenDegrees degrees: Double, about pivot: CGPoint) -> Item {
        guard degrees != 0 else { return self }
        let origin = ToolPoint(pivot)
        if isPointDrawn {
            var copy = bakingRotation()
            copy.points = copy.points.map {
                ToolGeometry.rotated(ToolPoint($0), around: origin, degrees: degrees).cg
            }
            return copy
        }
        let from = center
        let to = ToolGeometry.rotated(ToolPoint(from), around: origin, degrees: degrees).cg
        var copy = moved(by: CGSize(width: to.x - from.x, height: to.y - from.y))
        copy.rotation = ToolGeometry.normalizedRotation(rotation - degrees)
        return copy
    }

    /// Scaled about `pivot` by `scaleX` along the screen's x axis and `scaleY` along its y axis.
    ///
    /// A box keeps its turn, so a stretch along one screen axis of a turned box is carried as the
    /// stretch each of its own sides gets — the nearest box to the true, sheared result. An item
    /// that cannot stretch — a picture with its aspect locked, and the three placed kinds whose
    /// size is their type size — grows evenly by whichever factor moved further from 1, while its
    /// centre still follows the stretch.
    func scaled(x scaleX: CGFloat, y scaleY: CGFloat, about pivot: CGPoint) -> Item {
        guard scaleX != 1 || scaleY != 1 else { return self }
        func carry(_ point: CGPoint) -> CGPoint {
            CGPoint(x: pivot.x + (point.x - pivot.x) * scaleX, y: pivot.y + (point.y - pivot.y) * scaleY)
        }
        if isPointDrawn {
            var copy = bakingRotation()
            copy.points = copy.points.map(carry)
            return copy
        }

        let target = carry(center)
        let (sideX, sideY) = sideScales(x: scaleX, y: scaleY)
        let even = abs(sideX - 1) >= abs(sideY - 1) ? sideX : sideY
        var copy = self
        if Self.typeSizedTools.contains(tool) {
            copy.style.fontSize = max(1, style.fontSize * even)
            if tool == .text, points.count > 1 {
                let box = rect
                copy.points = [
                    box.origin,
                    CGPoint(x: box.minX + box.width * even, y: box.minY + box.height * even)
                ]
            }
        } else {
            let box = frame
            let size = isAspectLocked
                ? CGSize(width: box.width * even, height: box.height * even)
                : CGSize(width: box.width * sideX, height: box.height * sideY)
            copy.frame = CGRect(
                x: box.midX - max(1, size.width) / 2, y: box.midY - max(1, size.height) / 2,
                width: max(1, size.width), height: max(1, size.height)
            )
        }
        let now = copy.center
        return copy.moved(by: CGSize(width: target.x - now.x, height: target.y - now.y))
    }

    /// How much each of the item's own sides stretches when the screen is stretched by
    /// `scaleX` × `scaleY`. The two screen factors for an upright item.
    private func sideScales(x scaleX: CGFloat, y scaleY: CGFloat) -> (CGFloat, CGFloat) {
        guard rotation != 0 else { return (scaleX, scaleY) }
        let radians = -rotation * .pi / 180
        let (cosine, sine) = (cos(radians), sin(radians))
        // The item's own x side runs along (cos, sin) on screen and its y side along (−sin, cos).
        return (
            hypot(scaleX * cosine, scaleY * sine),
            hypot(scaleX * sine, scaleY * cosine)
        )
    }
}
