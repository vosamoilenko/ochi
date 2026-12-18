import CoreGraphics
import Foundation

/// Where the artboard sits under the window, and how big it is drawn.
///
/// Figma's model: the picture has one fixed size in its own units, and the view onto it has a scale
/// and an offset. Nothing here mutates — every gesture asks for the viewport it wants next.
struct Viewport: Equatable {
    static let minZoom: CGFloat = 0.02
    static let maxZoom: CGFloat = 64
    /// What the ± buttons and ⌘+/⌘− step through, and what a menu offers.
    static let stops: [CGFloat] = [0.02, 0.05, 0.1, 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 8, 16, 32, 64]

    var zoom: CGFloat = 1
    /// How far the artboard's centre sits from the viewport's centre, in screen points.
    var pan: CGSize = .zero

    /// The artboard's rectangle on screen, given the space the editor has and the picture's size.
    func frame(of canvas: CGSize, in viewport: CGSize) -> CGRect {
        let size = CGSize(width: canvas.width * zoom, height: canvas.height * zoom)
        return CGRect(
            x: (viewport.width - size.width) / 2 + pan.width,
            y: (viewport.height - size.height) / 2 + pan.height,
            width: size.width,
            height: size.height
        )
    }

    /// Picture point → screen point.
    func screenPoint(_ point: CGPoint, canvas: CGSize, in viewport: CGSize) -> CGPoint {
        let box = frame(of: canvas, in: viewport)
        return CGPoint(x: box.minX + point.x * zoom, y: box.minY + point.y * zoom)
    }

    /// Screen point → picture point.
    func canvasPoint(_ point: CGPoint, canvas: CGSize, in viewport: CGSize) -> CGPoint {
        let box = frame(of: canvas, in: viewport)
        return CGPoint(x: (point.x - box.minX) / zoom, y: (point.y - box.minY) / zoom)
    }

    func panned(by delta: CGSize) -> Viewport {
        Viewport(zoom: zoom, pan: CGSize(width: pan.width + delta.width, height: pan.height + delta.height))
    }

    /// Zooms so that whatever sits under `anchor` (a screen point) stays under it — the one rule
    /// that makes wheel and pinch zoom feel like a design tool rather than a slider.
    func zoomed(to scale: CGFloat, around anchor: CGPoint, canvas: CGSize, in viewport: CGSize) -> Viewport {
        let next = min(max(scale, Self.minZoom), Self.maxZoom)
        guard next != zoom else { return self }
        let target = canvasPoint(anchor, canvas: canvas, in: viewport)
        // Solve frame(of:in:).origin so that origin + target * next == anchor.
        let originX = anchor.x - target.x * next
        let originY = anchor.y - target.y * next
        return Viewport(
            zoom: next,
            pan: CGSize(
                width: originX - (viewport.width - canvas.width * next) / 2,
                height: originY - (viewport.height - canvas.height * next) / 2
            )
        )
    }

    func zoomed(by factor: CGFloat, around anchor: CGPoint, canvas: CGSize, in viewport: CGSize) -> Viewport {
        zoomed(to: zoom * factor, around: anchor, canvas: canvas, in: viewport)
    }

    /// The next stop up or down, so the buttons land on round numbers instead of drifting.
    func stepped(_ direction: Int, canvas: CGSize, in viewport: CGSize) -> Viewport {
        let centre = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let next = direction > 0
            ? (Self.stops.first { $0 > zoom * 1.001 } ?? Self.maxZoom)
            : (Self.stops.last { $0 < zoom * 0.999 } ?? Self.minZoom)
        return zoomed(to: next, around: centre, canvas: canvas, in: viewport)
    }

    /// Everything on screen with a margin, centred — ⇧1.
    static func fitting(_ content: CGRect, in viewport: CGSize, margin: CGFloat = 20) -> Viewport {
        guard content.width > 0, content.height > 0,
              viewport.width > margin * 2, viewport.height > margin * 2
        else { return Viewport() }
        let scale = min(
            (viewport.width - margin * 2) / content.width,
            (viewport.height - margin * 2) / content.height
        )
        return Viewport(zoom: min(max(scale, minZoom), maxZoom), pan: .zero)
    }

    /// One region filling the view — ⇧2 with a selection, and how ⇧1 fits a picture that is not
    /// itself the thing to look at.
    static func fitting(
        _ content: CGRect, of canvas: CGSize, in viewport: CGSize, margin: CGFloat = 20
    ) -> Viewport {
        guard content.width > 0, content.height > 0,
              viewport.width > margin * 2, viewport.height > margin * 2
        else { return Viewport() }
        let scale = min(
            max((viewport.width - margin * 2) / content.width, minZoom),
            max((viewport.height - margin * 2) / content.height, minZoom)
        )
        let zoom = min(max(scale, minZoom), maxZoom)
        // Put the region's centre on the viewport's centre.
        let canvasCentre = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        return Viewport(
            zoom: zoom,
            pan: CGSize(
                width: (canvasCentre.x - content.midX) * zoom,
                height: (canvasCentre.y - content.midY) * zoom
            )
        )
    }

    var label: String {
        let percent = zoom * 100
        return percent < 10
            ? String(format: "%.1f%%", percent)
            : "\(Int(percent.rounded()))%"
    }
}
