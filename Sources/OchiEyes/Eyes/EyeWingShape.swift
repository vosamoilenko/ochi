import SwiftUI

/// One wing of the face: a black fin that grows out of one side of the cutout so the notch
/// reads as wider than the hardware is.
///
/// Three of the four edges are the same rules `NotchShape` follows, for the same reason — the
/// wing has to read as part of the display rather than as something drawn on top of it. The
/// top edge is flush and square because it *is* the bezel, and a radius or a line there is a
/// radius across the hardware. The outer top corner carries the shell's concave flare, so the
/// wing looks like it unfolded out of the machine. The outer bottom corner is rounded to the
/// hardware cutout's own radius, because the wing is claiming to be more notch — a corner
/// softer than the real one right beside it is what gives the claim away.
///
/// The inner edge is the exception: square, unrounded, and exactly on the cutout boundary.
/// Any radius there would put a sliver of desktop between the wing and the cutout, and the
/// whole illusion is that there is no boundary at all.
struct EyeWingShape: Shape {
    /// Which side of the cutout this wing hangs off. The inner edge is the one facing the
    /// cutout, so the side decides which edge stays square and which one flares.
    enum Side: Equatable, Sendable {
        case leading
        case trailing
    }

    var side: Side
    var flare: CGFloat = Token.Metric.panelFlare
    var bottomRadius: CGFloat = Token.Metric.notchRadius

    func path(in rect: CGRect) -> Path {
        let flare = max(0, min(self.flare, rect.width / 2, rect.height / 2))
        let bottom = max(0, min(bottomRadius, rect.width - flare, rect.height - flare))

        // Written once for the trailing wing and mirrored, rather than twice: the two sides
        // have to be exact mirrors or the silhouette is lopsided by whatever the second copy
        // drifted by.
        let outer = side == .trailing ? rect.maxX : rect.minX
        let inner = side == .trailing ? rect.minX : rect.maxX
        let inward: CGFloat = side == .trailing ? -1 : 1

        var path = Path()
        // Inner top corner, then straight along the bezel to the outer top corner.
        path.move(to: CGPoint(x: inner, y: rect.minY))
        path.addLine(to: CGPoint(x: outer, y: rect.minY))
        // The shell's flare: full width at the bezel, narrowing to a straight edge below.
        path.addQuadCurve(
            to: CGPoint(x: outer + inward * flare, y: rect.minY + flare),
            control: CGPoint(x: outer + inward * flare, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: outer + inward * flare, y: rect.maxY - bottom))
        path.addQuadCurve(
            to: CGPoint(x: outer + inward * (flare + bottom), y: rect.maxY),
            control: CGPoint(x: outer + inward * flare, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: inner, y: rect.maxY))
        // The close is the inner edge — a straight line back up the cutout boundary.
        path.closeSubpath()
        return path
    }
}
