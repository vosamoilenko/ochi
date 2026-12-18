import AnnotationCore
import AnnotationRender
import AnnotationTools
import CoreGraphics
import SwiftUI

/// The canvas's side of the painter: a `GraphicsContext` handed to `AnnotationRender`.
///
/// **There is no second renderer here any more.** Every mark is drawn by `Painter`, the same value
/// the exported PNG is composed with, and every effect is the filtered bitmap the export produced
/// for that layer. What is on screen is therefore what is in the file — not a careful imitation of
/// it that drifts the first time either side is touched.
struct ItemRenderer {
    /// The bitmaps pictures point at, keyed the way the model keys them.
    var assets: [UUID: CGImage] = [:]
    /// Each effect layer's filtered pixels, worked out by `EffectCache` before the frame.
    var effects: [Item.ID: EffectCache.Preview] = [:]

    /// What the eraser has swept over but not yet taken. Drawn faint rather than removed: a sweep is
    /// one edit, and until the button comes up the marks under it are still there to be kept.
    var fading: Set<Item.ID> = []
    var picture: CGRect
    /// The planes marks may lie on, solved once per frame.
    var planes: PlaneIndex = .none

    /// How much of a mark is left showing while the eraser is over it.
    static let fadedOpacity: Double = 0.3

    private var painter: Painter { Painter(assets: assets, picture: picture, planes: planes) }

    /// A whole stack, in order.
    func draw(_ items: [Item], in context: inout GraphicsContext) {
        for item in items {
            if item.style.effect != .none { paintEffect(item, in: &context) }
            draw(item, in: &context)
        }
    }

    /// One item, at whatever the eraser has left of it.
    func draw(_ item: Item, in context: inout GraphicsContext) {
        let opacity = fading.contains(item.id) ? Self.fadedOpacity : 1
        let painter = painter
        context.withCGContext { cg in painter.draw(item, in: cg, opacity: opacity) }
    }

    /// A path being drawn but not yet placed — the pen's draft, which is not an item and so has no
    /// entry in the effect pass.
    func paint(
        _ path: Path, style: ToolStyle, openEnds: (start: CGPoint, end: CGPoint)?,
        on projection: PlaneProjection? = nil, in context: inout GraphicsContext
    ) {
        let painter = painter
        context.withCGContext { cg in
            painter.paint(path, style: style, openEnds: openEnds, in: cg, on: projection)
        }
    }

    /// The layer's effect: the picture beneath it, already filtered, shown through the layer's own
    /// outline. A layer whose preview has not been computed yet simply shows nothing — one frame of
    /// clear glass beats one frame of a different-looking blur.
    private func paintEffect(_ item: Item, in context: inout GraphicsContext) {
        guard let preview = effects[item.id] else { return }
        var layer = context
        layer.clip(to: Painter.effectWindow(item, planes: planes))
        layer.withCGContext { cg in
            // The alpha is set on the context itself rather than on the `GraphicsContext` around
            // it: a raw CG draw is not the SwiftUI layer's drawing and does not inherit its
            // opacity.
            cg.setAlpha(item.style.opacity)
            // The bitmap is top-down and the canvas is y-downward: flip about the region's own
            // middle so the filtered pixels land back exactly where they were taken from.
            cg.translateBy(x: 0, y: preview.region.midY)
            cg.scaleBy(x: 1, y: -1)
            cg.translateBy(x: 0, y: -preview.region.midY)
            cg.draw(preview.image, in: preview.region)
        }
    }
}
