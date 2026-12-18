import AnnotationTools
import CoreGraphics
import Foundation

// MARK: - Bridging between the package's pure types and CoreGraphics/SwiftUI

public extension ToolPoint {
    init(_ point: CGPoint) { self.init(x: point.x, y: point.y) }
    var cg: CGPoint { CGPoint(x: x, y: y) }
}

public extension ToolRect {
    var cg: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

public extension ToolColor {
    /// The colour a context paints with. Always sRGB, because the bitmap the export composes into
    /// is sRGB: leaving the space to the device would make a red drawn on one display a different
    /// red in the PNG.
    var cg: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

// MARK: - Drawn items

/// One annotation on the canvas. Geometry is a point list so moves stay a pure map.
///
/// A parametric shape keeps its box and its numbers, never a baked outline: a star stays a star with
/// a point count you can still change, exactly as it does in Figma, and the outline is rebuilt from
/// those numbers every frame.
public struct Item: Identifiable, Equatable, Codable, Sendable {
    public var id = UUID()
    public var tool: ToolID
    public var style: ToolStyle
    public var points: [CGPoint]
    public var text: String = ""
    public var number: Int = 1
    /// Degrees, −180…180. Positive reads anticlockwise in the panel, the way Figma states it.
    public var rotation: Double = 0
    /// Pen paths only: whether the last anchor runs back into the first.
    public var isClosed: Bool = false
    /// Whether width and height move together. A photograph is the one thing that is *wrong* when
    /// stretched, so a picture arrives locked; everything else is a drawing and starts free.
    public var isAspectLocked: Bool = false
    /// Pictures only: which bitmap in the model's store this item shows. An `Item` stays a value
    /// type, and the undo stack stays a list of cheap copies rather than of bitmaps.
    public var imageID: UUID?
    /// Pictures only: which part of that bitmap fills the frame, in the source's own 0…1 units.
    /// The whole of it, until it is cropped.
    public var imageCrop: CGRect = ImageCrop.full
    /// The perspective plane this mark lies on. When set, every length on the item — points, box,
    /// rotation, stroke width, type size — is in that plane's space (ADR 0005), not picture pixels.
    public var plane: UUID?
    /// Perspective planes only: plane space → plane (u, v), frozen once marks lie on the plane so
    /// they stay glued to it when its lines move. `nil` until then (`Doc` freezes it).
    public var planeFrame: CGAffineTransform?
    /// Perspective planes only: the picture frame the plane's camera was set up in when it was
    /// placed, in picture pixels. Its centre is the principal point and its width is what the field
    /// of view spans. A crop or a rescale maps it like the plane's points, so the plane solves the
    /// same way afterwards. `nil` until the item is in a document (`Doc` writes it).
    public var cameraFrame: CGRect?

    /// Written out rather than left to the compiler: a synthesised memberwise initialiser is
    /// internal, and a host in another module has to be able to make an item.
    public init(
        id: UUID = UUID(),
        tool: ToolID,
        style: ToolStyle,
        points: [CGPoint],
        text: String = "",
        number: Int = 1,
        rotation: Double = 0,
        isClosed: Bool = false,
        isAspectLocked: Bool = false,
        imageID: UUID? = nil,
        imageCrop: CGRect = ImageCrop.full,
        plane: UUID? = nil,
        planeFrame: CGAffineTransform? = nil,
        cameraFrame: CGRect? = nil
    ) {
        self.id = id
        self.tool = tool
        self.style = style
        self.points = points
        self.text = text
        self.number = number
        self.rotation = rotation
        self.isClosed = isClosed
        self.isAspectLocked = isAspectLocked
        self.imageID = imageID
        self.imageCrop = imageCrop
        self.plane = plane
        self.planeFrame = planeFrame
        self.cameraFrame = cameraFrame
    }

    /// Hand-written so that a field added tomorrow does not cost somebody the drawing they made
    /// today.
    ///
    /// Swift makes a decode key optional only when the property's *type* is optional, so `text`,
    /// `number`, `rotation` and the three flags below would all be **required** despite having
    /// defaults — and the moment a seventh is added, every document already on disk fails to decode
    /// as a whole. `FileAnnotationStorage.load` reads with `try?`, so that failure would arrive as
    /// "there is no document" rather than as an error, which is the worst shape a data loss can
    /// take.
    ///
    /// What stays required is what has no honest stand-in: an item with no `tool` is not an item,
    /// and one with no `points` is nowhere. The encoder stays synthesised, so it writes every key.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        tool = try box.decode(ToolID.self, forKey: .tool)
        points = try box.decode([CGPoint].self, forKey: .points)
        style = try box.decodeIfPresent(ToolStyle.self, forKey: .style) ?? .preset(for: tool)
        text = try box.decodeIfPresent(String.self, forKey: .text) ?? ""
        number = try box.decodeIfPresent(Int.self, forKey: .number) ?? 1
        rotation = try box.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        isClosed = try box.decodeIfPresent(Bool.self, forKey: .isClosed) ?? false
        isAspectLocked = try box.decodeIfPresent(Bool.self, forKey: .isAspectLocked) ?? false
        imageID = try box.decodeIfPresent(UUID.self, forKey: .imageID)
        imageCrop = try box.decodeIfPresent(CGRect.self, forKey: .imageCrop) ?? ImageCrop.full
        plane = try box.decodeIfPresent(UUID.self, forKey: .plane)
        planeFrame = try box.decodeIfPresent(CGAffineTransform.self, forKey: .planeFrame)
        cameraFrame = try box.decodeIfPresent(CGRect.self, forKey: .cameraFrame)
    }

    public var start: CGPoint { points.first ?? .zero }
    public var end: CGPoint { points.last ?? .zero }

    public var rect: CGRect { ToolGeometry.rectangle(from: ToolPoint(start), to: ToolPoint(end)).cg }

    public var center: CGPoint {
        let box = frame
        return CGPoint(x: box.midX, y: box.midY)
    }

    /// The box the settings panel reads and writes. For a two-point shape it *is* the shape; for a
    /// freehand mark it is the box its points happen to occupy.
    public var frame: CGRect {
        get {
            // A text layer's box is its words. Everything else's box is its points.
            if tool == .text { return textFrame }
            guard points.count > 2 else { return rect }
            return unrotatedBounds
        }
        set {
            if tool == .text { return setTextFrame(newValue) }
            let old = frame
            // Every point rides the box it was measured in — including the two ends of a line or an
            // arrow. Snapping those to the box's corners instead would rewrite which way the shape
            // runs: an arrow drawn to the top-right would come back pointing bottom-right every
            // time anything touched its frame.
            //
            // A flat box has no scale on that axis, so the points keep their place along it: a
            // vertical line stays vertical rather than collapsing onto one corner.
            let scaleX = old.width > 0 ? newValue.width / old.width : 0
            let scaleY = old.height > 0 ? newValue.height / old.height : 0
            points = points.map {
                CGPoint(
                    x: old.width > 0 ? newValue.minX + ($0.x - old.minX) * scaleX : newValue.midX,
                    y: old.height > 0 ? newValue.minY + ($0.y - old.minY) * scaleY : newValue.midY
                )
            }
        }
    }

    /// What a text layer occupies, measured rather than guessed.
    ///
    /// The points say where the words start and how wide the layer has been pulled; the layout says
    /// how much room the glyphs need. Auto-width hugs one line, auto-height wraps into a set width,
    /// and a fixed layer is whatever box it was given — Figma's three, and the reason the dashed box
    /// sits on the words instead of somewhere near them.
    public var textFrame: CGRect {
        let box = points.count > 1 ? rect : CGRect(origin: start, size: .zero)
        switch style.text.resizing {
        case .autoWidth:
            let size = TextLayout.measure(text, style: style.text, maxWidth: nil)
            return CGRect(origin: box.origin, size: size)
        case .autoHeight:
            let width = max(box.width, 8)
            let height = TextLayout.measure(text, style: style.text, maxWidth: width).height
            return CGRect(origin: box.origin, size: CGSize(width: width, height: height))
        case .fixed:
            return CGRect(
                origin: box.origin,
                size: CGSize(width: max(box.width, 8), height: max(box.height, 8))
            )
        }
    }

    /// Pulling a text layer's box is how it stops hugging, exactly as in Figma: pull the side of an
    /// auto-width layer and the width is fixed with the height still following; pull the bottom of
    /// that and the box is fixed outright.
    private mutating func setTextFrame(_ box: CGRect) {
        let old = textFrame
        if abs(box.height - old.height) > 0.5 {
            style.text.resizing = .fixed
        } else if abs(box.width - old.width) > 0.5, style.text.resizing == .autoWidth {
            style.text.resizing = .autoHeight
        }
        points = [
            CGPoint(x: box.minX, y: box.minY),
            CGPoint(x: box.maxX, y: box.maxY)
        ]
    }

    /// The note's paper. A sticky is a fixed card whose size follows its type size, so its box is
    /// known without measuring the words on it.
    public var stickyFrame: CGRect {
        CGRect(
            origin: start,
            size: CGSize(
                width: max(160, style.fontSize * 7),
                height: max(110, style.fontSize * 5)
            )
        )
    }

    /// The badge's disc, which is centred on the point it was placed at rather than starting there.
    public var badgeFrame: CGRect {
        let radius = max(style.fontSize, 4)
        return CGRect(
            x: start.x - radius, y: start.y - radius, width: radius * 2, height: radius * 2
        )
    }

    /// The point list's own box, with no allowance for the pen — what "W" and "H" mean.
    private var unrotatedBounds: CGRect {
        // A Bézier path is bounded by its curve, not by the control points that steer it: handles
        // reach outside the ink, and W/H must state the ink.
        if tool == .path, let shape = pathShape, shape.isDrawable {
            return ShapePath.bezier(shape).boundingRect
        }
        guard let first = points.first else { return .zero }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }

    /// What the shape *looks* like it occupies: its geometry plus the half of the pen that falls
    /// outside the path. This is the dashed box, so the box sits on the shape rather than around it.
    /// A placed item — text, sticky, badge — has no box of its own, so its type size stands in.
    /// `picture` is the frame a perspective plane is solved in; every other item ignores it.
    public func outline(in picture: CGRect) -> CGRect {
        // The three placed things know their own box exactly — the words, the card, the disc — so
        // none of them is ever wrapped in a square guessed from the type size.
        switch tool {
        case .text: return textFrame
        case .stickyNote: return stickyFrame
        case .badge: return badgeFrame
        case .perspective:
            return (perspectivePlane(in: picture)?.corners ?? []).reduce(unrotatedBounds) {
                $0.union(CGRect(origin: $1, size: .zero))
            }.insetBy(dx: -style.width / 2, dy: -style.width / 2)
        default: break
        }
        guard points.count > 1 else {
            let pad = max(style.fontSize, 8)
            return unrotatedBounds.insetBy(dx: -pad, dy: -pad)
        }
        // How far the pen falls outside the geometry is the alignment's whole job: an inside stroke
        // adds nothing, a centred one adds half of itself, an outside one all of it.
        let overhang: Double = switch style.strokeAlignment {
        case .inside: 0
        case .center: style.width / 2
        case .outside: style.width
        }
        let pad = style.hasStroke ? overhang : 0
        return unrotatedBounds.insetBy(dx: -pad, dy: -pad)
    }

    /// How much wider than the ink a pointer may land and still count, in artboard units at 100%.
    /// A 1pt line needs more than 1pt of pointer accuracy to catch.
    public static let grabMargin: CGFloat = 6

    /// What you can grab. Slightly larger than what you see. Stroke weight is not part of W and H —
    /// Figma keeps it out too.
    public func bounds(tolerance: CGFloat = Item.grabMargin, in picture: CGRect) -> CGRect {
        outline(in: picture).insetBy(dx: -tolerance, dy: -tolerance)
    }

    /// The same layer again, with its own identity. Every field travels except the id — a picture's
    /// copy points at the same bitmap in the store, because a duplicate of a photograph is not a
    /// second photograph.
    public func duplicated(offsetBy offset: CGSize = .zero) -> Item {
        var copy = Item(
            tool: tool,
            style: style,
            points: points,
            text: text,
            number: number,
            rotation: rotation,
            isClosed: isClosed,
            isAspectLocked: isAspectLocked,
            imageID: imageID,
            imageCrop: imageCrop,
            plane: plane,
            planeFrame: planeFrame,
            cameraFrame: cameraFrame
        )
        copy.points = points.map { CGPoint(x: $0.x + offset.width, y: $0.y + offset.height) }
        return copy
    }

    /// Editing points moves the box, and the box's centre is the pivot the drawing turns about — so
    /// on a rotated layer an anchor nobody touched would slide the moment its neighbour moved. Slide
    /// the points back by the part of that pivot move the rotation does not carry, and everything
    /// but the anchor under the pointer stays exactly where it was on screen.
    public mutating func pinPivot(_ pivot: CGPoint) {
        guard rotation != 0 else { return }
        let moved = center
        // The drawing turns by −rotation; the offset is what that turn does to the pivot's move.
        let turned = ToolGeometry.rotated(
            ToolPoint(moved), around: ToolPoint(pivot), degrees: -rotation
        ).cg
        let offset = CGSize(width: turned.x - moved.x, height: turned.y - moved.y)
        guard offset != .zero else { return }
        points = points.map { CGPoint(x: $0.x + offset.width, y: $0.y + offset.height) }
    }

    public func moved(by offset: CGSize) -> Item {
        var copy = self
        copy.points = points.map { CGPoint(x: $0.x + offset.width, y: $0.y + offset.height) }
        return copy
    }

    /// Hit testing in the shape's own frame: a rotated shape is grabbed where it *looks*, which
    /// means turning the pointer back by the rotation before asking the unturned box.
    /// The tolerance is in artboard units, so a host showing the picture at some other scale hands
    /// in its own — a fixed margin here would be a huge catch area zoomed out and none at all
    /// zoomed in.
    public func contains(_ point: CGPoint, tolerance: CGFloat = Item.grabMargin, in picture: CGRect) -> Bool {
        if tool == .perspective { return perspectiveContains(point, tolerance: tolerance, in: picture) }
        let local = ToolGeometry.rotated(
            ToolPoint(point), around: ToolPoint(center), degrees: rotation
        ).cg
        return bounds(tolerance: tolerance, in: picture).contains(local)
    }
}
