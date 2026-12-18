import AnnotationCore
import AnnotationTools
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Flattens a drawing onto the picture it was drawn on. A pure function of (doc, picture, assets),
/// on no actor, touching no cache and no store.
///
/// **One ordered walk, back to front.** A redaction filters whatever has been composed *beneath*
/// it, at its own place in the stack — which is what lets an arrow be drawn over a blur, or hidden
/// under one, and what makes two blurs over the same words compound instead of coming out exactly
/// as soft as one.
///
/// **Coordinates.** The bitmap is bottom-left, as CoreGraphics bitmaps are; the document is
/// top-left, as a screenshot and every drag on the canvas are. The flip is per painted item rather
/// than once around the whole loop, because a redaction composites in the bitmap's own space and
/// has to see an identity transform.
public enum AnnotationRenderer {
    public enum RenderError: Error, Equatable {
        case noContext
        case noImage
        /// A picture that is part of the drawing must never disappear silently from an export.
        case missingAsset(UUID)
        /// Marks lie on a plane that does not solve, so they cannot be placed. A redaction among
        /// them would leave its words readable, so the export refuses rather than drop them.
        case unsolvedPlane(UUID)
        case encodeFailed
    }

    // MARK: - The whole drawing

    /// The drawing over `background`, cropped to the doc's output rect.
    ///
    /// The crop is the **output extent**, applied last: items are drawn against the full canvas and
    /// the result is cropped, so an arrow that starts outside the crop still points correctly into
    /// it rather than being clipped to a stub at the edge.
    ///
    /// `background` is the source picture. A doc with none — a drawing made on a blank artboard —
    /// composes onto `paper` instead.
    public static func render(
        _ doc: Doc,
        into background: CGImage? = nil,
        assets: [UUID: CGImage] = [:],
        paper: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    ) throws -> CGImage {
        let size = background.map { CGSize(width: $0.width, height: $0.height) } ?? doc.canvasSize
        // A doc restored against a re-encoded picture is scaled to it rather than refused: a layer
        // drawn at the wrong scale is recoverable, a layer that renders nothing is not.
        let scaled = doc.scaled(to: size)
        // Refused here, at the export, and not in `compose`: the canvas's effect previews walk the
        // same stack mid-drag and must keep every other redaction while a plane is degenerate.
        let planes = scaled.planes
        if let stranded = scaled.items.first(where: { planes.placement(of: $0) == .unavailable }),
           let plane = stranded.plane {
            throw RenderError.unsolvedPlane(plane)
        }
        // Paper is what shows where there is no picture. A source picture that carries its own
        // transparency — a window screenshot's rounded corners and its shadow — keeps it, because
        // filling white underneath would hand back a picture the host never had.
        let flattened = try compose(
            scaled.items, size: size, background: background, assets: assets,
            paper: background == nil ? paper : nil
        )
        return crop(flattened, to: scaled)
    }

    /// The item stack composed onto a bitmap. The export's own body, and — through `record` — what
    /// the canvas asks for when it needs to know what an effect will look like: the preview on
    /// screen is then not a second guess at the redaction but the redaction itself.
    public static func compose(
        _ items: [Item],
        size: CGSize,
        background: CGImage? = nil,
        assets: [UUID: CGImage] = [:],
        paper: CGColor? = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        record: ((Item.ID, CGImage, CGRect) -> Void)? = nil
    ) throws -> CGImage {
        let canvas = CGRect(origin: .zero, size: size)
        guard canvas.width >= 1, canvas.height >= 1, let context = bitmap(size) else {
            throw RenderError.noContext
        }
        if let paper {
            context.setFillColor(paper)
            context.fill(canvas)
        }
        if let background { context.draw(background, in: canvas) }

        let painter = Painter(assets: assets, picture: canvas, planes: PlaneIndex(items, picture: canvas))
        for item in items {
            if let key = item.imageID, item.tool == .image, assets[key] == nil {
                throw RenderError.missingAsset(key)
            }
            if item.style.effect != .none {
                // What the redaction filters is the picture as it stands, paint included — one
                // `makeImage()` per redaction, in the context's own sRGB space, so repeating it
                // neither converts nor drifts. This is also what makes two redactions compound.
                if let composed = context.makeImage() {
                    redact(
                        item, window: Painter.effectWindow(item, planes: painter.planes),
                        source: composed, in: context, canvas: canvas, record: record
                    )
                }
            }
            context.saveGState()
            context.translateBy(x: 0, y: canvas.height)
            context.scaleBy(x: 1, y: -1)
            painter.draw(item, in: context)
            context.restoreGState()
        }

        guard let image = context.makeImage() else { throw RenderError.noImage }
        return image
    }

    /// Bytes in, annotated PNG out. PNG rather than the source's own format because the layer is
    /// anti-aliased vector work over what is usually a screenshot, and re-encoding that as JPEG
    /// would put ringing around every arrow the user drew.
    public static func renderPNG(
        _ doc: Doc,
        into background: CGImage? = nil,
        assets: [UUID: CGImage] = [:],
        paper: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    ) throws -> Data {
        try png(render(doc, into: background, assets: assets, paper: paper))
    }

    public static func png(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        ) else { throw RenderError.encodeFailed }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.encodeFailed }
        return output as Data
    }

    // MARK: - Effects

    /// One layer's effect, applied to what is beneath it and clipped to the layer's own outline.
    ///
    /// The window is the shape, turned the way the shape is turned — a blur on a rotated star is
    /// star-shaped and turned. The *filter* runs on the axis-aligned box behind it, which is what
    /// keeps a pixelate's blocks square to the picture rather than to whichever layer happens to
    /// sit over them.
    private static func redact(
        _ item: Item, window shape: Path, source: CGImage, in context: CGContext, canvas: CGRect,
        record: ((Item.ID, CGImage, CGRect) -> Void)? = nil
    ) {
        let window = shape.cgPath
        // Document space is top-left; the bitmap is bottom-left.
        var flip = CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -canvas.height)
        guard let flipped = window.copy(using: &flip) else { return }
        let region = flipped.boundingBoxOfPath.intersection(canvas).integral
        guard region.width >= 1, region.height >= 1,
              let filtered = Redaction.filtered(
                  source,
                  effect: item.style.effect,
                  strength: item.style.effectStrength,
                  region: region,
                  canvasExtent: min(canvas.width, canvas.height)
              )
        else { return }
        context.saveGState()
        context.setAlpha(item.style.opacity)
        context.addPath(flipped)
        context.clip()
        context.draw(filtered, in: region)
        context.restoreGState()
        // Handed back in document coordinates, because a caller drawing this on a canvas is in
        // document space and should not have to know which way up the bitmap was.
        record?(item.id, filtered, CGRect(
            x: region.minX, y: canvas.height - region.maxY,
            width: region.width, height: region.height
        ))
    }

    // MARK: - Cropping

    /// The output extent, applied to the flattened result rather than to the source, so the crop
    /// stays a lens on the drawing and widening it later costs nothing.
    ///
    /// **No flip here.** A `CGContext` is bottom-left, but a `CGImage` is a top-down raster and
    /// `cropping(to:)` indexes it from the top left — the same origin the doc uses. Flipping this
    /// rect crops the mirror of what the user asked for, which only shows on an off-centre crop.
    private static func crop(_ image: CGImage, to doc: Doc) -> CGImage {
        guard let crop = doc.crop else { return image }
        let canvas = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let rect = crop.standardized.intersection(canvas).integral
        guard rect.width >= 1, rect.height >= 1, let cropped = image.cropping(to: rect) else {
            return image
        }
        return cropped
    }

    // MARK: - Bitmaps

    /// The context everything composes into: sRGB with an alpha channel, at one pixel per document
    /// unit. Callers wanting a retina export scale the doc, not this.
    public static func bitmap(_ size: CGSize) -> CGContext? {
        CGContext(
            data: nil,
            width: Int(size.width.rounded()),
            height: Int(size.height.rounded()),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}

public extension Painter {
    /// The shape an effect looks through, turned the way its layer is turned.
    ///
    /// A layer with no outline of its own — a placed thing, a picture — looks through its box,
    /// which is the only window it has. A layer on a plane looks through that shape projected,
    /// and through nothing while its plane does not solve.
    static func effectWindow(_ item: Item, planes: PlaneIndex = .none) -> Path {
        let shape: Path = switch item.tool {
        case .rectangle, .ellipse, .polygon, .star:
            outline(item.tool, in: item.rect, style: item.style)
        case .path:
            item.pathShape.map { ShapePath.bezier($0) } ?? Path(item.rect)
        default:
            Path(item.frame)
        }
        switch planes.placement(of: item) {
        case .unavailable: return Path()
        case .plane(let projection): return Path(projection.turned(item).project(shape.cgPath))
        case .picture: break
        }
        guard item.rotation != 0 else { return shape }
        let centre = item.center
        return shape.applying(
            CGAffineTransform(translationX: centre.x, y: centre.y)
                .rotated(by: -item.rotation * .pi / 180)
                .translatedBy(x: -centre.x, y: -centre.y)
        )
    }
}
