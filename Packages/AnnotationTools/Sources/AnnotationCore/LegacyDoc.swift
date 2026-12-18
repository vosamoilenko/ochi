import AnnotationTools
import CoreGraphics
import Foundation

// MARK: - Reading the layer notch already wrote

/// A document written by the sibling clipboard app, read into this core's vocabulary.
///
/// The two models were always the same idea — a layer of items over a picture, in that picture's
/// own pixels — but notch's item is a ten-case enum with associated values and this core's is one
/// struct wearing a `ToolID`. Nothing on disk can be reinterpreted in place, so the old shape is
/// decoded as itself and then converted, once, on the way in.
///
/// **The conversion is a pure function of the bytes.** No store, no filesystem, no clock: a
/// migration you can run in a test against a fixture is a migration you can trust with the only
/// copy of somebody's drawing.
public enum LegacyDocument {
    /// What a legacy document comes back as: the drawing, and the assets it needs renamed.
    ///
    /// The rename map exists because the two apps name a picture's bytes differently. Notch stores
    /// whatever filename the paste happened to produce; this core derives the name from the item's
    /// own `imageID` (`AssetName`), so there is exactly one name for one picture and no second
    /// field to drift. An arbitrary legacy filename therefore cannot survive as-is — but the
    /// picture must, so each one is minted a fresh id here and the store is told which file to copy
    /// where during the one-time upgrade. Dropping the picture instead would be a silent deletion.
    public struct Migration: Equatable, Sendable {
        public var doc: Doc
        /// Legacy filename → the id its bytes must be stored under now. The store copies
        /// `old` to `AssetName.filename(for: new)`.
        public var assetRenames: [String: UUID]

        public init(doc: Doc, assetRenames: [String: UUID] = [:]) {
            self.doc = doc
            self.assetRenames = assetRenames
        }
    }

    /// One legacy `annotations/<blob>.json`, decoded and converted.
    public static func migrate(_ data: Data) throws -> Migration {
        try JSONDecoder().decode(LegacyDoc.self, from: data).converted()
    }
}

// MARK: - The old shape

/// Notch's `AnnotationDoc`, decoded as itself.
///
/// `revision` is read and thrown away. It is a cache key the *session* owns and bumps, and this
/// core derives its own from every mutation of `items`, `canvasSize` and `crop` — so a migrated doc
/// starting at zero is correct rather than lossy: nothing outside the process that produced a
/// revision ever compared it against another.
struct LegacyDoc: Decodable {
    var canvasSize: CGSize
    var crop: CGRect?
    var items: [LegacyItem]

    private enum CodingKeys: String, CodingKey {
        case canvasSize, crop, items
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        canvasSize = try box.decode(CGSize.self, forKey: .canvasSize)
        crop = try box.decodeIfPresent(CGRect.self, forKey: .crop)
        items = try box.decodeIfPresent([LegacyItem].self, forKey: .items) ?? []
    }
}

struct LegacyItem: Decodable {
    var id: UUID
    var kind: LegacyKind
    var style: LegacyStyle
}

/// Notch's `AnnotationImage`. Two rectangles in document pixels: `frame` is the aperture you see
/// and `imageRect` is where the whole bitmap sits behind it — which is the same non-destructive
/// crop this core spells as a window plus a normalised `imageCrop`.
struct LegacyImage: Decodable {
    var assetFilename: String
    var sourceSize: CGSize
    var frame: CGRect
    var imageRect: CGRect
}

/// Notch's `AnnotationKind`, and the reason this file is hand-written.
///
/// A Swift enum with associated values encodes as a single-key object naming the case, wrapping
/// either the labels the case declares or `_0` for an unlabelled payload — `{"rect": {"_0": …}}`,
/// `{"badge": {"number": 1, "center": …}}`. Redeclaring the enum here and letting the compiler
/// synthesise the decoder would be shorter, but it would also be a *guess* that the two
/// declarations stay in step; spelling the wire format out is the thing that can be checked against
/// a file somebody's app actually wrote.
enum LegacyKind: Decodable {
    case stroke(points: [CGPoint], marker: Bool)
    case path(points: [CGPoint], closed: Bool)
    case line(from: CGPoint, to: CGPoint, arrow: ArrowEnds)
    case rect(CGRect)
    case ellipse(CGRect)
    case text(String, origin: CGPoint)
    case blur(CGRect)
    case pixelate(CGRect)
    case badge(number: Int, center: CGPoint)
    case image(LegacyImage)

    private enum CaseKey: String, CodingKey {
        case stroke, path, line, rect, ellipse, text, blur, pixelate, badge, image
    }

    private enum PayloadKey: String, CodingKey {
        case points, marker, closed, from, to, arrow, origin, number, center
        /// What the compiler calls the first unlabelled associated value.
        case first = "_0"
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CaseKey.self)
        guard let key = box.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: box.codingPath, debugDescription: "An item with no kind at all."
            ))
        }
        let payload = try box.nestedContainer(keyedBy: PayloadKey.self, forKey: key)
        switch key {
        case .stroke:
            self = .stroke(
                points: try payload.decode([CGPoint].self, forKey: .points),
                marker: try payload.decodeIfPresent(Bool.self, forKey: .marker) ?? false
            )
        case .path:
            self = .path(
                points: try payload.decode([CGPoint].self, forKey: .points),
                closed: try payload.decodeIfPresent(Bool.self, forKey: .closed) ?? false
            )
        case .line:
            self = .line(
                from: try payload.decode(CGPoint.self, forKey: .from),
                to: try payload.decode(CGPoint.self, forKey: .to),
                arrow: try payload.decodeIfPresent(ArrowEnds.self, forKey: .arrow) ?? .none
            )
        case .rect:
            self = .rect(try payload.decode(CGRect.self, forKey: .first))
        case .ellipse:
            self = .ellipse(try payload.decode(CGRect.self, forKey: .first))
        case .text:
            self = .text(
                try payload.decode(String.self, forKey: .first),
                origin: try payload.decode(CGPoint.self, forKey: .origin)
            )
        case .blur:
            self = .blur(try payload.decode(CGRect.self, forKey: .first))
        case .pixelate:
            self = .pixelate(try payload.decode(CGRect.self, forKey: .first))
        case .badge:
            self = .badge(
                number: try payload.decode(Int.self, forKey: .number),
                center: try payload.decode(CGPoint.self, forKey: .center)
            )
        case .image:
            self = .image(try payload.decode(LegacyImage.self, forKey: .first))
        }
    }
}

/// Notch's `AnnotationStyle`. Already lenient over there for `arrowEnds` and `redactionStrength`;
/// lenient here for all of it, because a document that fails to decode is a document that is gone.
struct LegacyStyle: Decodable {
    var color: ToolColor = .red
    var width: Double = 4
    var opacity: Double = 1
    var filled: Bool = false
    var fontSize: Double = 32
    var arrowEnds: ArrowEnds = .end
    var redactionStrength: Double = 1

    private enum CodingKeys: String, CodingKey {
        case color, width, opacity, filled, fontSize, arrowEnds, redactionStrength
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        color = try box.decodeIfPresent(ToolColor.self, forKey: .color) ?? .red
        width = try box.decodeIfPresent(Double.self, forKey: .width) ?? 4
        opacity = try box.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        filled = try box.decodeIfPresent(Bool.self, forKey: .filled) ?? false
        fontSize = try box.decodeIfPresent(Double.self, forKey: .fontSize) ?? 32
        arrowEnds = try box.decodeIfPresent(ArrowEnds.self, forKey: .arrowEnds) ?? .end
        redactionStrength = try box.decodeIfPresent(Double.self, forKey: .redactionStrength) ?? 1
    }
}

// MARK: - The conversion

extension LegacyDoc {
    /// The old layer as a `Doc`, plus the assets that need moving.
    ///
    /// **No coordinate conversion happens here, and none should.** Both models declare their
    /// geometry in the source picture's own pixels with the origin at the top left — notch's
    /// `AnnotationDoc` says so in as many words and this core's `Doc` repeats it — so a point that
    /// is not touched is a point that lands where it was drawn. The only numbers that move are the
    /// ones the two vocabularies genuinely spell differently: a rectangle becomes two corners, a
    /// text origin becomes a measured box, and a bitmap's two rectangles become a window and a
    /// normalised crop.
    func converted() -> LegacyDocument.Migration {
        /// One id per *filename*, not per item: two layers pointing at one picture are one
        /// picture, exactly as a duplicated image layer is in this core.
        var renames: [String: UUID] = [:]
        let items = items.map { item in
            converted(item, renaming: &renames)
        }
        return LegacyDocument.Migration(
            doc: Doc(canvasSize: canvasSize, items: items, crop: crop),
            assetRenames: renames
        )
    }

    private func converted(_ legacy: LegacyItem, renaming renames: inout [String: UUID]) -> Item {
        let tool = LegacyDoc.tool(for: legacy.kind)
        var item = Item(
            id: legacy.id,
            tool: tool,
            style: LegacyDoc.style(
                legacy.style, tool: tool, heads: LegacyDoc.heads(of: legacy.kind)
            ),
            points: []
        )

        switch legacy.kind {
        case .stroke(let points, _):
            item.points = points

        case .path(let points, let closed):
            // Notch's path is a polyline; this core's is three points per anchor — the handle in,
            // the anchor, the handle out. A corner node is one whose handles sit *on* its anchor,
            // which makes the cubic between two of them a straight line (see `PathItem`), so a
            // polyline expands into exactly the shape it already was. What is lost is only the
            // possibility of curvature the old file never had.
            item.points = points.flatMap { [$0, $0, $0] }
            item.isClosed = closed

        case .line(let from, let to, _):
            item.points = [from, to]

        case .rect(let rect), .ellipse(let rect), .blur(let rect), .pixelate(let rect):
            item.points = LegacyDoc.corners(of: rect)

        case .text(let string, let origin):
            item.text = string
            // The core's text layer is a box, not an origin plus a size. Auto-width is what notch's
            // unwrapped single run *was*, so the box is measured here and the layer keeps hugging
            // its words afterwards — a fixed box would freeze whatever this machine's fonts happen
            // to measure today.
            let size = TextLayout.measure(string, style: item.style.text, maxWidth: nil)
            item.points = [origin, CGPoint(x: origin.x + size.width, y: origin.y + size.height)]

        case .badge(let number, let center):
            item.number = number
            item.points = [center]

        case .image(let picture):
            let id = renames[picture.assetFilename] ?? UUID()
            renames[picture.assetFilename] = id
            item.imageID = id
            item.points = LegacyDoc.corners(of: picture.frame)
            // `imageRect` is where the whole bitmap sits on the artboard; `imageCrop` is which part
            // of it the window shows, in the source's own 0…1 units. `ImageCrop.crop` is the one
            // function that turns the first into the second, and it is the same one a crop drag
            // uses — so a migrated picture and a freshly cropped one mean the same thing.
            item.imageCrop = ImageCrop.crop(
                window: picture.frame.standardized, source: picture.imageRect.standardized
            )
            // A photograph is the one thing that is wrong when stretched, so it arrives locked.
            item.isAspectLocked = true
        }

        return item
    }

    /// Which tool drew this. Notch's own `AnnotationKind.tool` run against this core's catalogue —
    /// lossy in exactly the two places notch is lossy: a stroke is a pen unless it is a marker, and
    /// a line is an arrow when it carries a head.
    private static func tool(for kind: LegacyKind) -> ToolID {
        switch kind {
        case .stroke(_, let marker): marker ? .marker : .pen
        case .path: .path
        case .line(_, _, let arrow): arrow == .none ? .line : .arrow
        case .rect: .rectangle
        case .ellipse: .ellipse
        case .text: .text
        case .blur: .blur
        case .pixelate: .pixelate
        case .badge: .badge
        case .image: .image
        }
    }

    /// Which ends of a line carried a head. Read off the **kind**, which is what the old renderer
    /// drew from — the style's `arrowEnds` beside it is what the *toolbar* was set to draw next,
    /// and the two disagree the moment a two-headed arrow is drawn and the tool is then set back
    /// to one head. Taking the wrong one of the two silently un-drew a head somebody put there.
    private static func heads(of kind: LegacyKind) -> ArrowEnds {
        if case .line(_, _, let arrow) = kind { return arrow }
        return .none
    }

    /// The two points this core stores a box as: the corner it starts at and the corner it ends at.
    /// `Item.rect` normalises them back through `ToolGeometry.rectangle`, so a rectangle written
    /// with a negative width comes back standardised rather than inside out.
    private static func corners(of rect: CGRect) -> [CGPoint] {
        let box = rect.standardized
        return [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY)]
    }

    /// Notch's seven flat settings, in this core's richer vocabulary.
    ///
    /// Started from the tool's own preset rather than from a bare `ToolStyle()`, so everything the
    /// old model had no opinion about — join, alignment, corner radii — arrives as what a freshly
    /// armed tool of that kind would have, and then only what the file actually recorded is written
    /// over the top.
    private static func style(_ legacy: LegacyStyle, tool: ToolID, heads: ArrowEnds) -> ToolStyle {
        var style = ToolStyle.preset(for: tool)
        style.color = legacy.color

        // The old renderer set a round cap and a round join on every path it drew, once, at the top
        // of `draw`. That is a property of the ink rather than of the item, so it is restored here
        // instead of being left to each preset.
        style.join = .round

        switch tool {
        case .blur, .pixelate:
            // A redaction paints nothing of its own: the old renderer skipped straight past it and
            // composited filtered pixels instead. Its recorded width and opacity were the toolbar's
            // shared numbers, never ink, and carrying them across would draw a border and a
            // transparency the file never had. A half-opaque blur is a blur you can read through.
            style.hasStroke = false
            style.width = 0
            style.opacity = 1
            style.effect = tool == .blur ? .blur : .pixelate
            // Both apps mean the same thing by this number — a multiple of the picture-relative
            // default, over the same `max(4, extent × 0.012)` sigma and `max(6, extent × 0.020)`
            // block. Notch's ADR 0041 is where this core's phase 2 took the definition from, so
            // there is nothing to convert and a redaction comes back exactly as strong as it was
            // drawn.
            style.effectStrength = legacy.redactionStrength

        case .image:
            // A picture paints itself. The preset already says so — no pen, no standoff — and the
            // toolbar's shared width was never drawn around one.
            style.opacity = legacy.opacity

        case .badge:
            style.opacity = legacy.opacity
            style.width = legacy.width
            // The disc, not the digits, is what registers against the picture — so it is the disc
            // that is preserved. Notch drew a circle of `fontSize × 0.9` and this core draws one of
            // `fontSize`, which makes the type size 0.9× on the way in. The number inside comes out
            // a tenth smaller within an identically placed circle.
            style.text.size = legacy.fontSize * LegacyDoc.badgeRadiusRatio

        default:
            style.opacity = legacy.opacity
            style.width = legacy.width
            style.text.size = legacy.fontSize
            // The old renderer stroked a shape straight through `addRect`/`addEllipse`, which is a
            // centred stroke. The rectangle and ellipse presets here start inside, so the alignment
            // has to be stated or every migrated box would shrink by half its own weight.
            style.strokeAlignment = .center
            style.startCap = .round
            style.endCap = .round
        }

        // `filled` only ever painted an interior on the three kinds that have one. Enabling it on a
        // pen stroke would fill the loop a scribble happens to close, which is not what the flag
        // said on the day it was written.
        if LegacyDoc.hasInterior(tool) {
            style.fill = Paint(color: legacy.color, opacity: 1, isEnabled: legacy.filled)
        }

        // Which ends carry a head lives in two places over there — on the kind, which records what
        // was drawn, and on the style, which records what the tool was set to draw next. The kind
        // is the one that made the picture, so `tool` has already decided between a line and an
        // arrow and the style follows it. `arrowEnds` is this core's projection over the two caps,
        // so writing through it cannot leave the caps disagreeing with the row above them.
        if tool == .arrow {
            style.arrowEnds = heads == .both ? .both : .end
            // `arrowEnds` clears the start cap on its way past, and the old renderer drew a round
            // one there. A cap that is not an arrowhead does not change what the row reads back as,
            // so putting it back is free.
            if style.startCap == .none { style.startCap = .round }
        } else if tool == .line {
            style.arrowEnds = .none
            style.startCap = .round
            style.endCap = .round
        }

        return style
    }

    /// A badge circle's radius as a multiple of its number's point size — notch's
    /// `AnnotationStyle.badgeRadiusRatio`, kept here because it is the one number the conversion
    /// needs from a file it cannot import.
    private static let badgeRadiusRatio: Double = 0.9

    /// Which kinds notch's `filled` flag actually painted an interior on.
    private static func hasInterior(_ tool: ToolID) -> Bool {
        tool == .rectangle || tool == .ellipse || tool == .path
    }
}
