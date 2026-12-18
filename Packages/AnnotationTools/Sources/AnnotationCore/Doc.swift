import AnnotationTools
import CoreGraphics
import Foundation

/// The whole annotation, and the only thing worth saving.
///
/// A layer over a picture: the items in draw order, the size of the picture they are drawn in, and
/// the crop the export is taken through. Everything here is a value — a doc is copied, compared and
/// put on an undo stack cheaply, and nothing on it knows about a canvas, a zoom or a window.
///
/// **Geometry is in the source picture's pixels.** A host that shows the picture at some other size
/// is a transform, not a second unit system, which is what lets the same doc render identically in a
/// 240pt pane, a pop-out window, an export and an infinite canvas at 4×.
public struct Doc: Equatable, Sendable {
    /// Back to front. The last item is the one on top, and the one the layer list shows first.
    public var items: [Item] = [] {
        didSet {
            guard items != oldValue else { return }
            revision &+= 1
            if let settled = Self.settled(items, picture: bounds) {
                items = settled
            }
            cachedPlanes = PlaneIndex(items, picture: bounds)
        }
    }

    /// The picture's own size. Every point in every item is in these units.
    public var canvasSize: CGSize {
        didSet {
            guard canvasSize != oldValue else { return }
            revision &+= 1
            cachedPlanes = PlaneIndex(items, picture: bounds)
        }
    }

    /// What the export is taken through, in the same units. `nil` is the whole picture.
    public var crop: CGRect? {
        didSet { if crop != oldValue { revision &+= 1 } }
    }

    /// Bumped by every change. A render cache is keyed on it, so it has to move whenever anything
    /// the renderer reads moves — which is why the two stored properties above own their own
    /// `didSet` rather than trusting callers to bump it.
    public private(set) var revision: Int = 0

    /// Solved once per geometry change so hit-testing, hover, and rendering read planes in O(1).
    var cachedPlanes: PlaneIndex = .none

    public init(canvasSize: CGSize, items: [Item] = [], crop: CGRect? = nil) {
        let picture = CGRect(origin: .zero, size: canvasSize)
        let settled = Self.settled(items, picture: picture) ?? items
        self.canvasSize = canvasSize
        self.items = settled
        self.crop = crop
        self.cachedPlanes = PlaneIndex(settled, picture: picture)
    }

    public static func == (lhs: Doc, rhs: Doc) -> Bool {
        lhs.items == rhs.items && lhs.canvasSize == rhs.canvasSize
            && lhs.crop == rhs.crop && lhs.revision == rhs.revision
    }

    /// Content equality ignoring the derived revision counter.
    public func contentEquals(_ other: Doc) -> Bool {
        canvasSize == other.canvasSize && crop == other.crop && items == other.items
    }

    /// The invariants of `items`, or `nil` when they already hold: every plane has the camera of
    /// the picture it was placed on, and every plane that carries marks has its frame frozen.
    private static func settled(_ items: [Item], picture: CGRect) -> [Item]? {
        let unset = items.contains { $0.tool == .perspective && $0.cameraFrame == nil }
        let framed = unset
            ? items.map { item in
                guard item.tool == .perspective, item.cameraFrame == nil else { return item }
                var placed = item
                placed.cameraFrame = picture
                return placed
            }
            : items
        return PlaneSpace.freezingFrames(framed, picture: picture) ?? (unset ? framed : nil)
    }

    public var isEmpty: Bool { items.isEmpty && crop == nil }

    public var bounds: CGRect { CGRect(origin: .zero, size: canvasSize) }

    // MARK: Reading

    public func item(_ id: Item.ID) -> Item? { items.first { $0.id == id } }

    public func index(of id: Item.ID) -> Int? { items.firstIndex { $0.id == id } }

    /// The frontmost item under a point, which is the one a click means: the list is back to front,
    /// so the search runs the other way.
    public func hitTest(_ point: CGPoint, tolerance: CGFloat = Item.grabMargin) -> Item.ID? {
        hitTest(point, tolerance: tolerance) { _ in true }?.id
    }

    /// The frontmost item under a point that a test accepts — what "the text layer under the
    /// pointer" means, without every caller writing the back-to-front walk again.
    public func hitTest(
        _ point: CGPoint, tolerance: CGFloat = Item.grabMargin, where accept: (Item) -> Bool
    ) -> Item? {
        let index = planes
        return items.last { accept($0) && contains($0, point, tolerance: tolerance, planes: index) }
    }

    /// Everything a marquee crosses. A band that touches a shape catches it — Figma's rule, and the
    /// forgiving one: a band that had to *contain* a shape would miss the long stroke it was drawn
    /// across.
    public func gathered(by band: CGRect) -> Set<Item.ID> {
        let index = planes
        return Set(items.filter { pictureOutline(of: $0, planes: index).intersects(band) }.map(\.id))
    }

    /// The number the next badge wears. Counted rather than stored, so deleting one and drawing
    /// another does not leave a gap that never closes.
    public var nextBadgeNumber: Int { items.filter { $0.tool == .badge }.count + 1 }

    /// The box around a set of items, or nothing if none of them are here.
    public func outline(of ids: Set<Item.ID>) -> CGRect? {
        let index = planes
        let boxes = items.filter { ids.contains($0.id) }.map { pictureOutline(of: $0, planes: index) }
        guard !boxes.isEmpty else { return nil }
        return boxes.reduce(CGRect.null) { $0.union($1) }
    }

    // MARK: Writing
    //
    // Each of these is a doc in and a doc out. A host applies one and hands the result to its undo
    // stack; nothing here decides what is undoable, because that is the host's question.

    public func inserting(_ item: Item) -> Doc {
        var next = self
        next.items.append(item)
        return next
    }

    /// Marks on a plane that goes are flattened onto the picture where they showed, rather than
    /// left in the numbers of a plane that is no longer there.
    public func removing(_ ids: Set<Item.ID>) -> Doc {
        let stranded = items.filter { item in
            item.plane.map { ids.contains($0) && !ids.contains(item.id) } ?? false
        }
        var next = detaching(Set(stranded.map(\.id)))
        next.items.removeAll { ids.contains($0.id) }
        return next
    }

    public func replacingItems(_ items: [Item]) -> Doc {
        var next = self
        next.items = items
        return next
    }

    public func applyingStyle(_ update: (inout ToolStyle) -> Void, to ids: Set<Item.ID>) -> Doc {
        var next = self
        for index in next.items.indices where ids.contains(next.items[index].id) {
            update(&next.items[index].style)
        }
        return next
    }

    public func updating(_ id: Item.ID, _ update: (inout Item) -> Void) -> Doc {
        guard let index = index(of: id) else { return self }
        var next = self
        update(&next.items[index])
        return next
    }

    /// `offset` is in picture pixels. A mark on a plane slides along the plane so its centre moves
    /// by `offset` on screen; one whose plane moves with it rides along and is not moved twice.
    public func moving(_ ids: Set<Item.ID>, by offset: CGSize) -> Doc {
        let index = planes
        var next = self
        next.items = items.map { item in
            guard ids.contains(item.id) else { return item }
            if let plane = item.plane, ids.contains(plane) { return item }
            guard case .plane(let p) = index.placement(of: item) else { return item.moved(by: offset) }
            let c = item.center
            guard let seen = p.image(of: c),
                  let target = p.local(of: CGPoint(x: seen.x + offset.width, y: seen.y + offset.height))
            else { return item }
            return item.moved(by: CGSize(width: target.x - c.x, height: target.y - c.y))
        }
        return next
    }

    /// Copies of everything named, laid on top in draw order. The copies come back so the host can
    /// hand them the selection — the next thing done happens to the copy, as in Figma.
    ///
    /// Marks copied together with their plane land on the copy of the plane.
    public func duplicating(_ ids: Set<Item.ID>, offsetBy offset: CGSize) -> (doc: Doc, copies: [Item]) {
        pasting(items.filter { ids.contains($0.id) }, offsetBy: offset)
    }

    /// Copies of `sources`, from this document or another, laid on top in their order and moved by
    /// `offset` on screen. Marks copied together with their plane land on the copy of the plane; a
    /// mark copied without it stays on the plane it names.
    public func pasting(_ sources: [Item], offsetBy offset: CGSize) -> (doc: Doc, copies: [Item]) {
        guard !sources.isEmpty else { return (self, []) }
        let fresh = sources.map { $0.duplicated() }
        let renamed = Dictionary(uniqueKeysWithValues: zip(sources.map(\.id), fresh.map(\.id)))
        let copies = fresh.map { copy in
            var copy = copy
            copy.plane = copy.plane.map { renamed[$0] ?? $0 }
            return copy
        }
        var next = self
        next.items.append(contentsOf: copies)
        next = next.moving(Set(copies.map(\.id)), by: offset)
        let moved = next.items.suffix(copies.count)
        return (next, Array(moved))
    }

    public func settingCrop(_ rect: CGRect?) -> Doc {
        var next = self
        next.crop = rect
        return next
    }

    // MARK: Scale

    /// The same drawing against a different pixel size, or unchanged when the two already agree.
    ///
    /// A doc is stored in the source picture's own pixels, so a picture that has been re-encoded at
    /// another size leaves the drawing on the wrong grid. Each axis is scaled by its own ratio,
    /// which is right because the only way the two sizes differ at all is a re-encode that kept the
    /// aspect; stroke weight and type size follow the *smaller* axis, so a stroke stays a stroke
    /// rather than becoming an ellipse of ink.
    public func scaled(to size: CGSize) -> Doc {
        guard canvasSize.width > 0, canvasSize.height > 0, canvasSize != size else { return self }
        let sx = size.width / canvasSize.width
        let sy = size.height / canvasSize.height
        let ratio = min(sx, sy)
        var next = self
        next.canvasSize = size
        next.crop = crop.map { $0.applying(CGAffineTransform(scaleX: sx, y: sy)) }
        // Plane space is pixel-sized, so it is scaled like the picture and the frame takes the scale
        // back out: the marks keep their place on the plane.
        let unscale = CGAffineTransform(scaleX: 1 / sx, y: 1 / sy)
        next.items = items.map { item in
            var scaled = item
            scaled.points = item.points.map { CGPoint(x: $0.x * sx, y: $0.y * sy) }
            scaled.style = item.style.scaled(by: ratio)
            scaled.planeFrame = item.planeFrame.map { unscale.concatenating($0) }
            scaled.cameraFrame = item.cameraFrame.map { $0.applying(CGAffineTransform(scaleX: sx, y: sy)) }
            return scaled
        }
        return next
    }

    // MARK: The page crop

    /// The page crop baked in: what was framed becomes the whole picture.
    ///
    /// Until it is applied, a crop is only the extent the export is taken through — the drawing
    /// outside it is still there, and clearing the crop brings it back. Applying it moves the
    /// origin to the crop's corner and makes the crop the artboard, so what you see is the whole
    /// document and every later edit is measured from its corner.
    ///
    /// Nothing is thrown away that the drawing needs: items that fall outside simply sit outside
    /// the artboard, exactly as they would if you had drawn them there. A doc with no crop, or one
    /// with no area, is returned unchanged.
    public func applyingCrop() -> Doc {
        guard let crop = crop?.standardized, crop.width > 0, crop.height > 0 else { return self }
        var next = self
        let back = CGAffineTransform(translationX: crop.minX, y: crop.minY)
        next.items = items.map { item in
            var moved = item.moved(by: CGSize(width: -crop.minX, height: -crop.minY))
            moved.planeFrame = item.planeFrame.map { back.concatenating($0) }
            moved.cameraFrame = item.cameraFrame?.offsetBy(dx: -crop.minX, dy: -crop.minY)
            return moved
        }
        next.canvasSize = crop.size
        next.crop = nil
        return next
    }

    // MARK: Draw order

    /// A move through the draw order. `items` is back to front, so "front" is the last slot.
    public enum LayerMove: Equatable {
        case toFront
        case forward
        case backward
        case toBack
        case to(Int)
    }

    /// One item through the order. A move that lands where it started returns the same doc, so a
    /// host that only records changed docs never puts a no-op on its undo stack.
    public func reordering(_ id: Item.ID, _ move: LayerMove) -> Doc {
        guard let from = index(of: id) else { return self }
        let last = items.count - 1
        let to: Int = switch move {
        case .toFront: last
        case .forward: min(last, from + 1)
        case .backward: max(0, from - 1)
        case .toBack: 0
        case .to(let index): max(0, min(last, index))
        }
        guard to != from else { return self }
        var next = self
        let item = next.items.remove(at: from)
        next.items.insert(item, at: to)
        return next
    }
}

// MARK: - On disk

extension Doc: Codable {
    private enum CodingKeys: String, CodingKey {
        case items, canvasWidth, canvasHeight, crop
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            canvasSize: CGSize(
                width: try box.decode(Double.self, forKey: .canvasWidth),
                height: try box.decode(Double.self, forKey: .canvasHeight)
            ),
            items: try box.decode([Item].self, forKey: .items),
            crop: try box.decodeIfPresent(CGRect.self, forKey: .crop)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(items, forKey: .items)
        try box.encode(canvasSize.width, forKey: .canvasWidth)
        try box.encode(canvasSize.height, forKey: .canvasHeight)
        try box.encodeIfPresent(crop, forKey: .crop)
    }
}
