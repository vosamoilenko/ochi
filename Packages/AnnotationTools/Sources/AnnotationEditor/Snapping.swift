import AnnotationCore
import CoreGraphics
import Foundation

/// Centre-line snapping for a moving selection, as arithmetic over lines.
///
/// The approach is frwd-2's (`design/src/editor/snap.js`: `nearest`, `snapBox`, `guidesOf`): a box
/// offers its lines on each axis, a target is the same line of the artboard or of another item,
/// the box moves by the smallest shift that puts one of its lines on a target within reach, and
/// says what it caught so a guide can be drawn there. Only the centre lines take part here.
enum Snapping {
    /// How near a centre line has to come to be caught, in screen points. Divided by the zoom
    /// before use, so the pull feels the same at any magnification.
    static let reach: CGFloat = 6

    /// Two lines this close are the same one, in artboard units.
    private static let same: CGFloat = 0.5

    enum Axis: Hashable, Sendable {
        /// A vertical line at some x.
        case x
        /// A horizontal line at some y.
        case y
    }

    /// A line the moving box sits on: where it is along `axis`, and how far it runs across the
    /// other axis, spanning the box and everything it met.
    struct Guide: Equatable, Sendable {
        var axis: Axis
        var at: CGFloat
        var from: CGFloat
        var to: CGFloat
    }

    struct Result: Equatable {
        var offset: CGSize
        var guides: [Guide]
    }

    /// What a selection may snap to: the artboard, and every item not in it.
    /// Boxes are as the screen shows them, so a mark on a plane offers its projected box.
    static func targets(canvas: CGSize, items: [Item], excluding ids: Set<Item.ID>) -> [CGRect] {
        let picture = CGRect(origin: .zero, size: canvas)
        let planes = PlaneIndex(items, picture: picture)
        return [picture] + items.filter { !ids.contains($0.id) }.compactMap {
            TransformMath.box(of: $0, in: picture, planes: planes)
        }
    }

    /// `box` moved by `offset`, then pulled onto the nearest centre line within `reach` on each of
    /// `axes`. A reach of zero is snapping off.
    static func snap(
        _ box: CGRect, by offset: CGSize, to targets: [CGRect], reach: CGFloat, axes: Set<Axis>
    ) -> Result {
        let moved = box.offsetBy(dx: offset.width, dy: offset.height)
        guard reach > 0 else { return Result(offset: offset, guides: []) }
        let shiftX = axes.contains(.x) ? nearest(moved.midX, targets.map(\.midX), reach) ?? 0 : 0
        let shiftY = axes.contains(.y) ? nearest(moved.midY, targets.map(\.midY), reach) ?? 0 : 0
        let snapped = moved.offsetBy(dx: shiftX, dy: shiftY)
        return Result(
            offset: CGSize(width: offset.width + shiftX, height: offset.height + shiftY),
            guides: guides(of: snapped, on: targets, axes: axes)
        )
    }

    /// The smallest shift that puts `value` on one of `targets`, or `nil` past `reach`.
    static func nearest(_ value: CGFloat, _ targets: [CGFloat], _ reach: CGFloat) -> CGFloat? {
        targets
            .map { $0 - value }
            .filter { abs($0) <= reach }
            .min { abs($0) < abs($1) }
    }

    /// The centre lines `box` now shares with targets, each running across the box and every
    /// target that shares it.
    private static func guides(of box: CGRect, on targets: [CGRect], axes: Set<Axis>) -> [Guide] {
        var result: [Guide] = []
        if axes.contains(.x) {
            let met = targets.filter { abs($0.midX - box.midX) < same }
            if !met.isEmpty {
                let span = met.reduce(box) { $0.union($1) }
                result.append(Guide(axis: .x, at: box.midX, from: span.minY, to: span.maxY))
            }
        }
        if axes.contains(.y) {
            let met = targets.filter { abs($0.midY - box.midY) < same }
            if !met.isEmpty {
                let span = met.reduce(box) { $0.union($1) }
                result.append(Guide(axis: .y, at: box.midY, from: span.minX, to: span.maxX))
            }
        }
        return result
    }
}

extension CanvasModel {
    /// `offset` pulled onto the nearest centre line within reach, for the items named in `ids` as
    /// they stand in `baseline`. Writes the guides the canvas draws. `snaps: false` is ⌘ held.
    func snappedOffset(
        _ offset: CGSize, moving ids: Set<Item.ID>, in baseline: [Item],
        axes: Set<Snapping.Axis>, snaps: Bool
    ) -> CGSize {
        let planes = PlaneIndex(baseline, picture: picture)
        guard let box = TransformMath.bounds(
            of: baseline.filter { ids.contains($0.id) }, in: picture, planes: planes
        ) else {
            snapGuides = []
            return offset
        }
        let result = Snapping.snap(
            box, by: offset,
            to: Snapping.targets(canvas: canvasSize, items: baseline, excluding: ids),
            reach: snaps ? Snapping.reach / viewport.zoom : 0,
            axes: axes
        )
        snapGuides = result.guides
        return result.offset
    }
}
