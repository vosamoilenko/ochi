import AnnotationTools
import CoreGraphics

/// One of the eight grips on a selection: four corners and four edge midpoints.
///
/// A grip is only two things — where it sits on the box, and the point it drags against. The
/// opposite grip stays exactly where it is, which is what makes a pull feel like stretching a
/// corner rather than nudging the whole shape. Everything here is a pure function of the box and
/// the pointer, so a resize can be replayed, undone, or driven from the panel with the same maths.
public enum ResizeHandle: CaseIterable, Hashable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    /// Where the grip sits inside the box, 0…1 on each axis. `0.5` means "this axis is not mine",
    /// which is the whole difference between a corner and an edge.
    public var unit: CGPoint {
        switch self {
        case .topLeft: CGPoint(x: 0, y: 0)
        case .top: CGPoint(x: 0.5, y: 0)
        case .topRight: CGPoint(x: 1, y: 0)
        case .right: CGPoint(x: 1, y: 0.5)
        case .bottomRight: CGPoint(x: 1, y: 1)
        case .bottom: CGPoint(x: 0.5, y: 1)
        case .bottomLeft: CGPoint(x: 0, y: 1)
        case .left: CGPoint(x: 0, y: 0.5)
        }
    }

    public var isCorner: Bool { unit.x != 0.5 && unit.y != 0.5 }

    public func point(in box: CGRect) -> CGPoint {
        CGPoint(x: box.minX + box.width * unit.x, y: box.minY + box.height * unit.y)
    }

    /// Every grip of a box, corners first — the order the skins paint them in.
    public static func points(of box: CGRect, cornersOnly: Bool = false) -> [CGPoint] {
        allCases.filter { !cornersOnly || $0.isCorner }.map { $0.point(in: box) }
    }

    /// The grip a press caught, or nothing. `reach` is in artboard units so the caller can keep the
    /// catch radius constant on screen however far the picture is zoomed.
    public static func nearest(to point: CGPoint, in box: CGRect, within reach: CGFloat) -> ResizeHandle? {
        // Corners win ties: at a corner two edge grips are also within reach, and the corner is the
        // one being pointed at.
        let ranked = allCases.sorted { $0.isCorner && !$1.isCorner }
        return ranked.first { handle in
            let grip = handle.point(in: box)
            return hypot(grip.x - point.x, grip.y - point.y) <= reach
        }
    }

    /// The resize itself: the box this grip makes when it is dragged to `point`.
    ///
    /// `uniform` keeps the proportions the box started with (⇧); `fromCenter` pins the middle
    /// instead of the opposite grip (⌥). An edge grip owns one axis only, so the other is left at
    /// the size it had — and stays centred on where it was, which is what makes a ⇧-edge drag grow
    /// evenly instead of drifting.
    public func resizing(
        _ box: CGRect, to point: CGPoint, uniform: Bool = false, fromCenter: Bool = false
    ) -> CGRect {
        let center = CGPoint(x: box.midX, y: box.midY)
        let pin = CGPoint(
            x: box.minX + box.width * (1 - unit.x),
            y: box.minY + box.height * (1 - unit.y)
        )
        let reach = fromCenter ? 2.0 : 1.0
        var width = unit.x == 0.5 ? box.width : abs(point.x - (fromCenter ? center.x : pin.x)) * reach
        var height = unit.y == 0.5 ? box.height : abs(point.y - (fromCenter ? center.y : pin.y)) * reach

        if uniform, box.width > 0, box.height > 0 {
            let ratio = box.height / box.width
            if unit.x == 0.5 {
                width = height / ratio
            } else if unit.y == 0.5 {
                height = width * ratio
            } else {
                // A corner is pulled in two directions at once; the bolder of the two leads.
                let scale = max(width / box.width, height / box.height)
                width = box.width * scale
                height = box.height * scale
            }
        }
        width = max(width, 1)
        height = max(height, 1)

        guard !fromCenter else {
            return CGRect(
                x: center.x - width / 2, y: center.y - height / 2, width: width, height: height
            )
        }
        // Which side of the pin the box lands on is the *drag's* to say, not the grip's: pull a
        // corner past the one it is pinned against and the shape mirrors, the way every design
        // tool does it. Reading it off `unit` instead would leave the box growing away from the
        // pointer once the drag crossed over.
        let x = unit.x == 0.5
            ? center.x - width / 2
            : (point.x >= pin.x ? pin.x : pin.x - width)
        let y = unit.y == 0.5
            ? center.y - height / 2
            : (point.y >= pin.y ? pin.y : pin.y - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
