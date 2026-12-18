import SwiftUI
import Testing

@testable import OchiEyes

/// The wing's whole job is to be indistinguishable from the hardware it grows out of, and all
/// three of those claims are geometric: the top edge is straight, the inner edge is straight and
/// exactly on the cutout boundary, and the two sides are exact mirrors. None of that needs a window, so none of it is checked by eye.
struct EyeWingTests {
    private let rect = CGRect(x: 0, y: 0, width: 86, height: 32)

    /// One path as a list of segments with their start point resolved, so a curve can be
    /// compared against another curve rather than against a screenshot.
    private enum Segment: Equatable {
        case line(from: CGPoint, to: CGPoint)
        case quad(from: CGPoint, control: CGPoint, to: CGPoint)
        case close(from: CGPoint, to: CGPoint)
    }

    private func segments(of path: Path) -> [Segment] {
        var result: [Segment] = []
        var current = CGPoint.zero
        var start = CGPoint.zero
        path.forEach { element in
            switch element {
            case .move(let point):
                current = point
                start = point
            case .line(let point):
                result.append(.line(from: current, to: point))
                current = point
            case .quadCurve(let point, let control):
                result.append(.quad(from: current, control: control, to: point))
                current = point
            case .curve(let point, _, _):
                result.append(.line(from: current, to: point))
                current = point
            case .closeSubpath:
                result.append(.close(from: current, to: start))
                current = start
            }
        }
        return result
    }

    private func mirrored(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.maxX - (point.x - rect.minX), y: point.y)
    }

    private func mirrored(_ segment: Segment, in rect: CGRect) -> Segment {
        switch segment {
        case .line(let from, let to):
            .line(from: mirrored(from, in: rect), to: mirrored(to, in: rect))
        case .quad(let from, let control, let to):
            .quad(
                from: mirrored(from, in: rect),
                control: mirrored(control, in: rect),
                to: mirrored(to, in: rect)
            )
        case .close(let from, let to):
            .close(from: mirrored(from, in: rect), to: mirrored(to, in: rect))
        }
    }

    // MARK: The inner edge

    /// The edge facing the cutout is a straight vertical line on the boundary itself. A radius
    /// or an inset here would show a sliver of desktop between the wing and the cutout, which is
    /// the one thing that gives the whole illusion away.
    @Test func theTrailingWingsInnerEdgeIsSquareAndFlushOnTheCutoutSide() {
        let path = EyeWingShape(side: .trailing).path(in: rect)
        let inner = segments(of: path).compactMap { segment -> (CGPoint, CGPoint)? in
            if case .close(let from, let to) = segment { return (from, to) }
            return nil
        }

        #expect(inner.count == 1)
        #expect(inner.first?.0.x == rect.minX)
        #expect(inner.first?.1.x == rect.minX)
        #expect(inner.first?.0.y == rect.maxY)
        #expect(inner.first?.1.y == rect.minY)
    }

    @Test func theLeadingWingsInnerEdgeIsSquareAndFlushOnTheOtherSide() {
        let path = EyeWingShape(side: .leading).path(in: rect)
        let inner = segments(of: path).compactMap { segment -> (CGPoint, CGPoint)? in
            if case .close(let from, let to) = segment { return (from, to) }
            return nil
        }

        #expect(inner.count == 1)
        #expect(inner.first?.0.x == rect.maxX)
        #expect(inner.first?.1.x == rect.maxX)
    }

    /// The top edge spans the full width at `minY` and does not dip. It is the bezel, and a
    /// wing whose top edge curved would be a curve drawn across the hardware.
    @Test func theTopEdgeIsFlatAcrossTheWholeWidth() {
        for side in [EyeWingShape.Side.leading, .trailing] {
            let top = segments(of: EyeWingShape(side: side).path(in: rect)).first
            guard case .line(let from, let to) = top else {
                Issue.record("the first segment of a \(side) wing should be the bezel edge")
                continue
            }
            #expect(from.y == rect.minY)
            #expect(to.y == rect.minY)
            #expect(min(from.x, to.x) == rect.minX)
            #expect(max(from.x, to.x) == rect.maxX)
        }
    }

    // MARK: Mirroring and bounds

    /// The two wings are exact mirrors, segment for segment. Drawn from one set of rules rather
    /// than two, because a silhouette that is a point and a half wider on one side is a notch
    /// that looks broken and nothing that says why.
    @Test func theTwoSidesAreExactMirrors() {
        let leading = segments(of: EyeWingShape(side: .leading).path(in: rect))
        let trailing = segments(of: EyeWingShape(side: .trailing).path(in: rect))

        #expect(leading.count == trailing.count)
        #expect(leading == trailing.map { mirrored($0, in: rect) })
    }

    /// Nothing leaves the rect the window was sized to. The band is exactly as wide as its
    /// window, so a path a point outside it is a path that gets clipped.
    @Test func thePathStaysInsideItsRect() {
        for side in [EyeWingShape.Side.leading, .trailing] {
            let bounds = EyeWingShape(side: side).path(in: rect).boundingRect
            #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(bounds))
        }
    }

    /// A wing narrower or shorter than its own corner radii still draws inside itself. The
    /// wing's width is a slider and its height is whatever the machine's cutout measures, so
    /// neither is something the shape gets to assume.
    @Test func aWingTooSmallForItsCornersStillStaysInside() {
        let tiny = CGRect(x: 0, y: 0, width: 6, height: 4)
        for side in [EyeWingShape.Side.leading, .trailing] {
            let bounds = EyeWingShape(side: side).path(in: tiny).boundingRect
            #expect(tiny.insetBy(dx: -0.01, dy: -0.01).contains(bounds))
        }
    }
}
