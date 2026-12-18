import AnnotationCore
import AnnotationTools
import AppKit
import CoreGraphics
import CoreImage
import SwiftUI

/// One item, painted onto a context. **The only place an item becomes ink.**
///
/// The live canvas and the exported PNG both come through here, which is what makes the picture on
/// screen and the picture in the file the same picture. A second implementation for the export —
/// the shape of most annotation tools, including this one until now — is two implementations that
/// agree on the day they are written and drift on every day after it.
///
/// **Coordinates.** The context is in document space: the source picture's own pixels, origin at
/// the top left, y growing downward. That is how a drag arrives, how a screenshot is indexed, and
/// how `Doc` stores everything. A caller drawing into a bitmap flips once at the top and never
/// again; a caller drawing into a `Canvas` is already there.
///
/// **Marks on a plane** are described by the same code, onto a `Surface` that turns every stroke
/// into its outline and every fill into a projected, flattened, clipped outline (ADR 0005).
public struct Painter: Sendable {
    /// The bitmaps pictures point at, keyed the way `Item.imageID` keys them.
    public var assets: [UUID: CGImage]
    /// The source picture's frame: what a perspective plane's grid is clipped to, and the camera a
    /// three-line plane is solved under.
    public var picture: CGRect
    /// The planes marks may lie on, solved once for the stack being drawn.
    public var planes: PlaneIndex

    public init(assets: [UUID: CGImage] = [:], picture: CGRect, planes: PlaneIndex = .none) {
        self.assets = assets
        self.picture = picture
        self.planes = planes
    }

    /// The stacking order for a single layer, Figma's: fill, then stroke, then whatever the
    /// endpoints add — so a thick stroke sits over its own fill rather than under it, and rotation
    /// and layer opacity wrap the lot instead of being mixed into each colour.
    ///
    /// `opacity` multiplies the layer's own — what the eraser dims a mark with while a sweep is
    /// still in flight, and nothing else has any business setting.
    public func draw(_ item: Item, in cg: CGContext, opacity: Double = 1) {
        let surface: Surface
        switch planes.placement(of: item) {
        case .unavailable: return
        case .picture: surface = Surface(cg: cg, projection: nil)
        case .plane(let projection): surface = Surface(cg: cg, projection: projection.turned(item))
        }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setAlpha(item.style.opacity * opacity)
        if surface.projection == nil { turn(item, in: cg) }

        let style = item.style

        switch item.tool {
        case .rectangle, .ellipse, .polygon, .star:
            paintClosed(item, on: surface)
        case .path:
            if let shape = item.pathShape,
               let first = shape.nodes.first, let last = shape.nodes.last {
                paint(
                    ShapePath.bezier(shape), style: style,
                    openEnds: shape.isClosed ? nil : (first.point.cg, last.point.cg), on: surface
                )
            }
        case .pen, .marker:
            // Multiply is what makes a marker a highlighter: the ink darkens what is under it
            // instead of replacing it, so words stay readable through the stripe.
            if item.tool == .marker { cg.setBlendMode(.multiply) }
            // A tap with the pen is a dot, not nothing — otherwise the tool silently ignores the
            // shortest gesture a person can make with it. A one-point polyline has no length to
            // stroke, so the mark is filled rather than drawn.
            if item.points.count == 1 {
                dot(at: item.start, style: style, on: surface)
            } else if item.tool == .pen, item.points.count > 2, Painter.isInk(style) {
                ink(item, alpha: style.opacity * opacity, on: surface)
            } else {
                paint(polyline(item.points), style: style, openEnds: (item.start, item.end), on: surface)
            }
        case .line, .arrow, .connector:
            paint(segment(item), style: style, openEnds: (item.start, item.end), on: surface)
        case .text:
            surface.text(
                item.text, style: style.text, color: NSColor(cgColor: style.color.cg) ?? .black,
                in: item.textFrame
            )
        case .stickyNote:
            let note = item.stickyFrame
            let paper = Path(roundedRect: note, cornerRadius: 4).cgPath
            surface.fill(paper, color: style.color.cg.copy(alpha: 0.85) ?? style.color.cg, rule: .winding)
            surface.stroke(paper, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.25), width: 1)
            surface.text(item.text, style: style.text, color: .black, in: note.insetBy(dx: 8, dy: 8))
        case .badge:
            let circle = item.badgeFrame
            surface.fill(CGPath(ellipseIn: circle, transform: nil), color: style.color.cg, rule: .winding)
            var glyphs = style.text
            glyphs.alignment = .center
            glyphs.verticalAlignment = .middle
            surface.text(
                item.text.isEmpty ? "\(item.number)" : item.text, style: glyphs,
                color: Painter.label(on: style.color), in: circle
            )
        case .blur, .pixelate:
            // Never ink: arming one of these draws a rectangle wearing an effect, and the effect
            // has already been composed by the time the layer itself is reached.
            break
        case .image:
            drawPicture(item, on: surface)
        case .crop:
            surface.stroke(
                CGPath(rect: item.rect, transform: nil),
                color: CGColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1), width: 1, dash: [5, 4]
            )
        case .perspective:
            paintPerspective(item, in: cg)
        case .eraser, .select:
            break
        }
    }

    /// Black on a light disc, white on a dark one — Rec. 601 luma. A white number on yellow is the
    /// badge you cannot read, and the badge is the one mark whose whole job is to be read.
    public static func label(on color: ToolColor) -> NSColor {
        let luma = 0.299 * color.red + 0.587 * color.green + 0.114 * color.blue
        return luma > 0.6 ? NSColor(white: 0.05, alpha: 1) : NSColor(white: 1, alpha: 1)
    }

    /// Turns a context about a layer's centre, the way that layer is turned. Negative because the
    /// panel counts anticlockwise, the way Figma states rotation, and the canvas turns clockwise.
    private func turn(_ item: Item, in cg: CGContext) {
        guard item.rotation != 0 else { return }
        let centre = item.center
        cg.translateBy(x: centre.x, y: centre.y)
        cg.rotate(by: -item.rotation * .pi / 180)
        cg.translateBy(x: -centre.x, y: -centre.y)
    }

    // MARK: - Pictures

    /// The window clips; the picture is drawn at whatever size and offset the crop implies, so
    /// cropping never scales the photograph and scaling never re-crops it.
    private func drawPicture(_ item: Item, on surface: Surface) {
        let window = item.frame
        guard let key = item.imageID, let picture = assets[key] else {
            let box = CGPath(rect: window, transform: nil)
            surface.fill(box, color: CGColor(gray: 0.5, alpha: 0.2), rule: .winding)
            surface.stroke(box, color: CGColor(gray: 0.5, alpha: 1), width: 1)
            return
        }
        if let projection = surface.projection {
            return drawProjected(picture, item: item, through: projection, in: surface.cg)
        }
        let cg = surface.cg
        let source = ImageCrop.source(window: window, crop: item.imageCrop)
        cg.saveGState()
        cg.clip(to: window)
        // The context is in document space, y downward; `CGContext.draw` lays a raster out
        // bottom-up. The flip is about the destination's own box, so the picture lands the right
        // way up inside it without disturbing anything else on the context.
        cg.translateBy(x: 0, y: source.midY)
        cg.scaleBy(x: 1, y: -1)
        cg.translateBy(x: 0, y: -source.midY)
        cg.draw(picture, in: source)
        cg.restoreGState()
    }

    /// The part of the bitmap the window shows, warped onto the window's projected corners. A
    /// window reaching behind the plane's vanishing line cannot be warped, so it is not drawn.
    private func drawProjected(
        _ bitmap: CGImage, item: Item, through projection: PlaneProjection, in cg: CGContext
    ) {
        let w = item.frame
        let corners = [
            CGPoint(x: w.minX, y: w.minY), CGPoint(x: w.maxX, y: w.minY),
            CGPoint(x: w.maxX, y: w.maxY), CGPoint(x: w.minX, y: w.maxY)
        ].compactMap(projection.image)
        let size = CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height)
        let crop = item.imageCrop
        let shown = CGRect(
            x: crop.minX * size.width, y: crop.minY * size.height,
            width: crop.width * size.width, height: crop.height * size.height
        ).integral.intersection(size)
        guard corners.count == 4, let visible = bitmap.cropping(to: shown) else { return }
        // CoreImage is y-up, the document y-down: the corners go in mirrored and the result is
        // flipped back about its own box, as `drawPicture` does.
        let vector = { (p: CGPoint) in CIVector(x: p.x, y: -p.y) }
        let warped = CIImage(cgImage: visible).applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": vector(corners[0]), "inputTopRight": vector(corners[1]),
            "inputBottomRight": vector(corners[2]), "inputBottomLeft": vector(corners[3])
        ])
        let reach = picture.insetBy(dx: -picture.width, dy: -picture.height)
        let extent = warped.extent.intersection(
            CGRect(x: reach.minX, y: -reach.maxY, width: reach.width, height: reach.height)
        ).integral
        guard extent.width >= 1, extent.height >= 1,
              let image = Painter.imaging.createCGImage(warped, from: extent) else { return }
        let target = CGRect(x: extent.minX, y: -extent.maxY, width: extent.width, height: extent.height)
        cg.saveGState()
        cg.translateBy(x: 0, y: target.midY)
        cg.scaleBy(x: 1, y: -1)
        cg.translateBy(x: 0, y: -target.midY)
        cg.draw(image, in: target)
        cg.restoreGState()
    }

    private static let imaging = CIContext(options: [.useSoftwareRenderer: false])

    // MARK: - Parametric shapes

    /// The four closed primitives. Their outline is rebuilt from the numbers on every draw, which
    /// is what keeps a star a star: nothing is baked into a path the settings can no longer reach.
    private func paintClosed(_ item: Item, on surface: Surface) {
        let style = item.style
        let box = item.rect

        if style.fill.isEnabled {
            fill(Painter.outline(item.tool, in: box, style: style), style.fill, on: surface)
        }

        guard style.hasStroke, style.width > 0 else { return }

        // Per-side weights only reach a shape with sides to name, which is the rectangle.
        if let sides = style.sides, item.tool == .rectangle {
            paintSides(sides, item: item, on: surface)
            return
        }

        let stroked = ShapePath.alignedBox(
            box, alignment: style.strokeAlignment, weight: style.width
        )
        guard stroked.width > 0, stroked.height > 0 else { return }
        var aligned = style
        aligned.corners = ShapePath.alignedCorners(
            style.corners, alignment: style.strokeAlignment, weight: style.width
        )
        stroke(
            Painter.outline(item.tool, in: stroked, style: aligned),
            style: style, closed: true, on: surface
        )
    }

    /// The custom border: four segments with four weights, a weight of zero being a side with no
    /// border at all. Each side is drawn on the box its own weight aligns to, so "inside" still
    /// means inside however unevenly the four are set.
    private func paintSides(_ sides: SideWeights, item: Item, on surface: Surface) {
        let style = item.style

        func edge(_ weight: Double, _ from: (CGRect) -> CGPoint, _ to: (CGRect) -> CGPoint) {
            guard weight > 0 else { return }
            let box = ShapePath.alignedBox(
                item.rect, alignment: style.strokeAlignment, weight: weight
            )
            var path = Path()
            path.move(to: from(box))
            path.addLine(to: to(box))
            var weighted = style
            weighted.width = weight
            stroke(path, style: weighted, closed: true, on: surface)
        }

        edge(sides.top, { CGPoint(x: $0.minX, y: $0.minY) }, { CGPoint(x: $0.maxX, y: $0.minY) })
        edge(sides.right, { CGPoint(x: $0.maxX, y: $0.minY) }, { CGPoint(x: $0.maxX, y: $0.maxY) })
        edge(sides.bottom, { CGPoint(x: $0.minX, y: $0.maxY) }, { CGPoint(x: $0.maxX, y: $0.maxY) })
        edge(sides.left, { CGPoint(x: $0.minX, y: $0.minY) }, { CGPoint(x: $0.minX, y: $0.maxY) })
    }

    /// The outline a tool's numbers describe, before anything is done to it.
    public static func outline(_ tool: ToolID, in box: CGRect, style: ToolStyle) -> Path {
        switch tool {
        case .rectangle:
            ShapePath.rectangle(in: box, corners: style.corners, smoothing: style.cornerSmoothing)
        case .ellipse:
            ShapePath.ellipse(in: box, arc: style.arc)
        case .polygon:
            ShapePath.polygon(in: box, count: style.pointCount, radius: style.corners.uniform)
        case .star:
            ShapePath.star(
                in: box, count: style.pointCount,
                innerRatio: style.starRatio, radius: style.corners.uniform
            )
        default:
            Path(box)
        }
    }

    // MARK: - Strokes and endpoints

    /// An open or free path: its own stroke, then whatever its two ends are dressed with.
    /// `projection` lays it on a plane, in that plane's space.
    public func paint(
        _ path: Path,
        style: ToolStyle,
        openEnds: (start: CGPoint, end: CGPoint)?,
        in cg: CGContext,
        on projection: PlaneProjection? = nil
    ) {
        paint(path, style: style, openEnds: openEnds, on: Surface(cg: cg, projection: projection))
    }

    private func paint(
        _ path: Path,
        style: ToolStyle,
        openEnds: (start: CGPoint, end: CGPoint)?,
        on surface: Surface
    ) {
        if style.fill.isEnabled { fill(path, style.fill, on: surface) }
        guard style.hasStroke, style.width > 0 else { return }
        stroke(shaft(path, style: style, openEnds: openEnds), style: style,
               closed: openEnds == nil, on: surface)
        guard let ends = openEnds else { return }
        endpoint(style.endCap, at: ends.end, from: ends.start, style: style, on: surface)
        endpoint(style.startCap, at: ends.start, from: ends.end, style: style, on: surface)
    }

    /// The stroke minus whatever its arrowheads already cover. A head is filled over the tip, so a
    /// shaft that runs the whole way is a cap sticking out of the head's flanks — at three points
    /// wide nobody sees it, at thirty it is the lump that makes the arrow read as a bent blob.
    private func shaft(
        _ path: Path, style: ToolStyle, openEnds: (start: CGPoint, end: CGPoint)?
    ) -> Path {
        guard let ends = openEnds else { return path }
        let span = hypot(ends.end.x - ends.start.x, ends.end.y - ends.start.y)
        let head = ShapePath.shaftInset(style.endCap, weight: style.width, span: span)
        let tail = ShapePath.shaftInset(style.startCap, weight: style.width, span: span)
        guard head > 0 || tail > 0 else { return path }
        // Trim works in fractions of the path's own length, which is the drawn line rather than the
        // straight run between its ends: a scribble is longer than the gap it closes.
        let length = Painter.length(of: path)
        guard length > 0 else { return path }
        return path.trimmedPath(
            from: min(0.45, tail / length), to: max(0.55, 1 - head / length)
        )
    }

    /// A path's drawn length, curves flattened. Good enough to place a head on: the error is a
    /// fraction of a point over a segment that is already only a few points long.
    private static func length(of path: Path) -> CGFloat {
        var total: CGFloat = 0
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        func step(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }
        func flatten(_ points: [CGPoint]) -> CGFloat {
            var walked: CGFloat = 0
            var previous = points[0]
            for index in 1...12 {
                let point = Painter.bezier(points, at: CGFloat(index) / 12)
                walked += step(previous, point)
                previous = point
            }
            return walked
        }
        path.forEach { element in
            switch element {
            case let .move(to):
                current = to
                subpathStart = to
            case let .line(to):
                total += step(current, to)
                current = to
            case let .quadCurve(to, control):
                total += flatten([current, control, to])
                current = to
            case let .curve(to, control1, control2):
                total += flatten([current, control1, control2, to])
                current = to
            case .closeSubpath:
                total += step(current, subpathStart)
                current = subpathStart
            }
        }
        return total
    }

    /// De Casteljau for the two curve arities, so flattening does not need two loops.
    private static func bezier(_ points: [CGPoint], at t: CGFloat) -> CGPoint {
        var working = points
        while working.count > 1 {
            working = zip(working, working.dropFirst()).map { a, b in
                CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }
        }
        return working[0]
    }

    private func endpoint(
        _ cap: StrokeCap, at tip: CGPoint, from origin: CGPoint,
        style: ToolStyle, on surface: Surface
    ) {
        guard let head = ShapePath.endpoint(cap, at: tip, from: origin, weight: style.width) else {
            return
        }
        if ShapePath.isOpenEndpoint(cap) {
            surface.stroke(head.cgPath, color: style.color.cg, width: style.width, cap: .round, join: .round)
        } else {
            surface.fill(head.cgPath, color: style.color.cg, rule: .winding)
        }
    }

    // MARK: - Paint primitives

    private func fill(_ path: Path, _ paint: Paint, on surface: Surface) {
        // Even-odd, so a star's crossing arms leave a hole where they cross rather than a blob.
        surface.fill(
            path.cgPath,
            color: paint.color.cg.copy(alpha: paint.color.alpha * paint.opacity) ?? paint.color.cg,
            rule: .evenOdd
        )
    }

    /// Weight, join, miter threshold, dash and cap — one place, because every path in this file
    /// wants the same answer from the same settings.
    private func stroke(_ path: Path, style: ToolStyle, closed: Bool, on surface: Surface) {
        let join: CGLineJoin = switch style.join {
        case .miter: .miter
        case .bevel: .bevel
        case .round: .round
        }
        let cap: CGLineCap = style.dash.isDashed
            ? plainCap(style.dash.cap)
            : closed ? .butt : plainCap(style.endCap.isArrowhead ? style.startCap : style.endCap)
        surface.stroke(
            path.cgPath, color: style.color.cg, width: style.width, cap: cap, join: join,
            // Figma states the threshold as the angle below which a miter gives way to a bevel;
            // Core Graphics wants the length ratio that angle implies.
            miterLimit: 1 / max(0.0001, sin(style.miterAngle * .pi / 360)),
            dash: style.dash.isDashed ? [style.dash.dash, style.dash.gap] : []
        )
    }

    private func plainCap(_ cap: StrokeCap) -> CGLineCap {
        switch cap {
        case .round: .round
        case .square: .square
        default: .butt
        }
    }

    /// One mark the width of the pen, centred on where it was put down.
    private func dot(at point: CGPoint, style: ToolStyle, on surface: Surface) {
        guard style.hasStroke, style.width > 0 else { return }
        let disc = CGRect(
            x: point.x - style.width / 2, y: point.y - style.width / 2,
            width: style.width, height: style.width
        )
        surface.fill(CGPath(ellipseIn: disc, transform: nil), color: style.color.cg, rule: .winding)
    }

    /// A pen stroke as `Ink`. The runs overlap where they meet, so a see-through ink is drawn solid
    /// into a layer no larger than the stroke and the layer is what is see-through.
    private func ink(_ item: Item, alpha: Double, on surface: Surface) {
        let style = item.style
        let runs = Ink.runs(Ink.samples(item.points, width: style.width))
        let alpha = alpha * style.color.alpha
        let layered = alpha < 1
        let cg = surface.cg
        if layered {
            cg.saveGState()
            if surface.projection == nil {
                let reach = style.width * Ink.thickest
                cg.clip(to: item.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                    .insetBy(dx: -reach, dy: -reach))
            }
            cg.setAlpha(alpha)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        let color = style.color.cg.copy(alpha: 1) ?? style.color.cg
        for run in runs {
            let line = CGMutablePath()
            line.addLines(between: run.points)
            surface.stroke(line, color: color, width: run.width, cap: .round, join: .round)
        }
        if layered {
            cg.endTransparencyLayer()
            cg.restoreGState()
        }
    }

    /// Whether a pen stroke is the plain round line `Ink` draws. Dashes, arrowheads and square ends
    /// are a different mark and keep the even stroke.
    static func isInk(_ style: ToolStyle) -> Bool {
        style.hasStroke && style.width > 0 && !style.fill.isEnabled && !style.dash.isDashed
            && style.startCap == .round && style.endCap == .round
    }

    private func polyline(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        return path
    }

    private func segment(_ item: Item) -> Path {
        var path = Path()
        path.move(to: item.start)
        path.addLine(to: item.end)
        return path
    }
}

// MARK: - Where ink lands

/// A context, or a context seen through a plane. Flat, every call is the plain CoreGraphics call.
/// On a plane, a stroke becomes its outline (dashes, caps and joins included) and every fill is
/// projected point by point, so widths shrink with depth like everything else.
struct Surface {
    let cg: CGContext
    let projection: PlaneProjection?

    func fill(_ path: CGPath, color: CGColor, rule: CGPathFillRule) {
        cg.saveGState()
        cg.setFillColor(color)
        // Flattened against device pixels, so a zoomed-in canvas still gets smooth curves.
        let t = cg.ctm
        let zoom = max(sqrt(abs(t.a * t.d - t.b * t.c)), 1e-3)
        cg.addPath(projection?.project(path, tolerance: 0.2 / zoom) ?? path)
        cg.fillPath(using: rule)
        cg.restoreGState()
    }

    func stroke(
        _ path: CGPath, color: CGColor, width: CGFloat, cap: CGLineCap = .butt,
        join: CGLineJoin = .miter, miterLimit: CGFloat = 10, dash: [CGFloat] = []
    ) {
        if projection != nil {
            let dashed = dash.isEmpty ? path : path.copy(dashingWithPhase: 0, lengths: dash)
            let outline = dashed.copy(
                strokingWithWidth: width, lineCap: cap, lineJoin: join, miterLimit: miterLimit
            )
            return fill(outline, color: color, rule: .winding)
        }
        cg.saveGState()
        cg.setStrokeColor(color)
        cg.setLineWidth(width)
        cg.setLineJoin(join)
        cg.setMiterLimit(miterLimit)
        cg.setLineCap(cap)
        cg.setLineDash(phase: 0, lengths: dash)
        cg.addPath(path)
        cg.strokePath()
        cg.restoreGState()
    }

    func text(_ text: String, style: TextStyle, color: NSColor, in box: CGRect) {
        guard projection != nil else {
            return TextLayout.draw(text, style: style, color: color, in: box, cg: cg)
        }
        fill(TextLayout.outline(text, style: style, in: box), color: color.cgColor, rule: .winding)
    }
}

// MARK: - Perspective planes

public extension Painter {
    static let perspectiveWarning = ToolColor(red: 1, green: 0.23, blue: 0.19)

    static func perspectiveTints(_ color: ToolColor) -> (first: ToolColor, second: ToolColor) {
        let ns = NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
        var (h, sat, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        ns.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        let turned = NSColor(
            hue: (h + 0.5).truncatingRemainder(dividingBy: 1), saturation: sat, brightness: b, alpha: 1
        ).usingColorSpace(.sRGB) ?? ns
        return (
            color,
            ToolColor(
                red: turned.redComponent, green: turned.greenComponent,
                blue: turned.blueComponent, alpha: color.alpha
            )
        )
    }
}

extension Painter {
    private struct Line {
        var from: CGPoint
        var to: CGPoint
    }

    fileprivate func paintPerspective(_ item: Item, in cg: CGContext) {
        guard item.style.hasStroke, let lines = item.perspectiveLines else { return }
        let width = item.style.width
        let clip = picture
        let segments = lines.segments.map { Line(from: $0.start, to: $0.end) }
        guard case .success(let plane) = item.perspectiveSolution(in: picture) else {
            let warning = Painter.perspectiveWarning
            halo(segments, width: width, in: cg)
            strokeLines(segments, color: warning, width: width, dash: [width * 2, width * 1.5], in: cg)
            return
        }
        let tints = Painter.perspectiveTints(item.style.color)
        let color = item.style.color

        if let horizon = Perspective.horizon(plane, clip: clip) {
            strokeLines(
                [Line(from: horizon.0, to: horizon.1)], color: color.faded(0.9),
                width: width * 0.6, dash: [width * 6, width * 3], in: cg
            )
        }
        let grid = Perspective.gridLines(
            plane, cellsInside: PerspectiveGrid.clamped(item.style.gridCells),
            extend: PerspectiveGrid.extraCells, clip: clip
        ).map { Line(from: $0.0, to: $0.1) }
        strokeLines(grid, color: color.faded(0.5), width: width * 0.35, in: cg)

        for (index, segment) in lines.segments.enumerated() {
            let first = PerspectiveLines.direction(ofSegment: index) == .first
            let vanishing = first ? plane.firstVanishingPoint : plane.secondVanishingPoint
            guard let run = Perspective.extended(segment, toward: vanishing, clip: clip) else { continue }
            strokeLines(
                [Line(from: run.0, to: run.1)], color: (first ? tints.first : tints.second).faded(0.8),
                width: width * 0.5, dash: [width * 3, width * 2], in: cg
            )
        }

        let corners = plane.corners
        let quad = corners.indices.map { Line(from: corners[$0], to: corners[($0 + 1) % corners.count]) }
        halo(quad, width: width * 0.7, in: cg)
        strokeLines(quad, color: color.faded(0.95), width: width * 0.7, in: cg)

        halo(segments, width: width, in: cg)
        strokeLines(Array(segments[0..<2]), color: tints.first, width: width, in: cg)
        strokeLines(Array(segments[2...]), color: tints.second, width: width, in: cg)
    }

    private func halo(_ lines: [Line], width: Double, in cg: CGContext) {
        strokeLines(
            lines, color: ToolColor(red: 0, green: 0, blue: 0, alpha: 0.45),
            width: width + max(1, width * 0.8), in: cg
        )
    }

    private func strokeLines(
        _ lines: [Line], color: ToolColor, width: Double, dash: [CGFloat] = [], in cg: CGContext
    ) {
        guard width > 0, !lines.isEmpty else { return }
        cg.saveGState()
        cg.setStrokeColor(color.cg)
        cg.setLineWidth(width)
        cg.setLineCap(dash.isEmpty ? .round : .butt)
        cg.setLineDash(phase: 0, lengths: dash)
        for line in lines {
            cg.move(to: line.from)
            cg.addLine(to: line.to)
        }
        cg.strokePath()
        cg.restoreGState()
    }
}

private extension ToolColor {
    func faded(_ alpha: Double) -> ToolColor {
        ToolColor(red: red, green: green, blue: blue, alpha: self.alpha * alpha)
    }
}
