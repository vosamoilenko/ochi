import SwiftUI

/// How a gathered item is marked on the canvas.
///
/// One crisp, high-contrast selection frame — solid edge plus white-filled grips with a subtle
/// outline so handles stay legible on both dark and light screenshots. `tint` lets a host choose
/// its own accent colour (for example amber over arbitrary screenshots).
public enum SelectionSkin: String, CaseIterable, Identifiable, Sendable {
    case classic = "Classic"

    public var id: String { rawValue }
    public var symbol: String { "square.dashed" }
    public var tint: Color { Color(hex: 0x0D99FF) }

    public func paint(
        _ box: CGRect, in context: inout GraphicsContext, ui: CGFloat, showsHandles: Bool,
        tint override: Color? = nil
    ) {
        let corners = [
            CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
            CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)
        ]
        paint(
            corners: corners,
            grips: showsHandles ? Self.grips(of: box) : [],
            in: &context, ui: ui, tint: override
        )
    }

    public func paint(
        corners: [CGPoint], grips: [CGPoint], in context: inout GraphicsContext, ui: CGFloat,
        tint override: Color? = nil
    ) {
        guard corners.count > 2 else { return }
        let accent = override ?? tint
        var edge = Path()
        edge.addLines(corners)
        edge.closeSubpath()
        context.stroke(edge, with: .color(.black.opacity(0.35)), lineWidth: 2.5 * ui)
        context.stroke(edge, with: .color(accent), lineWidth: 1.25 * ui)
        for point in grips {
            let grip = Path(CGRect(
                x: point.x - 3.5 * ui, y: point.y - 3.5 * ui,
                width: 7 * ui, height: 7 * ui
            ))
            context.fill(grip, with: .color(.white))
            context.stroke(grip, with: .color(accent), lineWidth: 1.5 * ui)
        }
    }

    public func paintHover(
        _ box: CGRect, in context: inout GraphicsContext, ui: CGFloat, tint override: Color? = nil
    ) {
        context.stroke(Path(box), with: .color((override ?? tint).opacity(0.85)), lineWidth: 1.5 * ui)
    }

    public func paintHover(
        corners: [CGPoint], in context: inout GraphicsContext, ui: CGFloat, tint override: Color? = nil
    ) {
        guard corners.count > 2 else { return }
        var edge = Path()
        edge.addLines(corners)
        edge.closeSubpath()
        context.stroke(edge, with: .color((override ?? tint).opacity(0.85)), lineWidth: 1.5 * ui)
    }

    public static func grips(of rect: CGRect) -> [CGPoint] { ResizeHandle.points(of: rect) }

    public static func corners(of rect: CGRect) -> [CGPoint] {
        ResizeHandle.points(of: rect, cornersOnly: true)
    }
}
