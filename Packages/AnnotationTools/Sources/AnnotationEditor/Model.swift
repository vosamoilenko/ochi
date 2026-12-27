import AnnotationCore
import AnnotationRender
import AnnotationTools
import AnnotationUI
import AppKit
import SwiftUI
import UniformTypeIdentifiers


// MARK: - Canvas state

@MainActor
@Observable
public final class CanvasModel {
    /// Everything about this editor that belongs to the program hosting it: the tools on offer, the
    /// colours, the keys it answers, and where a finished picture goes.
    public let profile: HostProfile
    /// Where the document and its pictures live between launches. `nil` is a host with nowhere to
    /// put a document — the editor works, ⌘S says so, and nothing is lost that was ever promised.
    private let storage: AnnotationStorage?
    /// Where the armed tool and its settings live. Usually the same object as `storage`; its own
    /// reference because it is its own protocol — settings are per host, documents are per picture.
    private let toolStates: ToolStateStore?

    var toolState: ToolState {
        didSet {
            if toolState.active != .perspective { dropPerspectiveDraft() }
            if toolState != oldValue { persistToolState() }
        }
    }

    public init(
        profile: HostProfile = HostProfile(),
        storage: AnnotationStorage? = nil,
        toolStates: ToolStateStore? = nil
    ) {
        self.profile = profile
        self.storage = storage
        self.toolStates = toolStates
        toolState = ToolState(active: .select, canvasSize: profile.canvasSize)
        doc = Doc(canvasSize: profile.canvasSize)
        baseline = Doc(canvasSize: profile.canvasSize)
        opened = Doc(canvasSize: profile.canvasSize)
        documentKey = profile.documentKey
        selectionSkin = profile.selectionSkin
    }

    // MARK: - The picture underneath

    /// The ground the drawing is drawn on: a screenshot, a photograph, a frame grab. `nil` is white
    /// paper, which is what a paint window has and what this editor always assumed.
    ///
    /// Not a layer. Every item in the doc is a mark *over* this, an effect filters *this*, and the
    /// export composes onto *this* — so it is neither in the undo stack nor in the saved document,
    /// and reopening a markup layer against a re-encoded picture is a rescale rather than a loss.
    public private(set) var backdrop: CGImage?

    /// The host naming the ground, and — because a picture has a size and an artboard is measured
    /// in the picture's own pixels — the artboard along with it.
    ///
    /// A function rather than a settable property because it is three writes that must agree: the
    /// bitmap, the artboard it is measured in, and the viewport that was fitted to the old one. A
    /// host that could set the first and forget the other two would draw a screenshot squeezed into
    /// 1200 × 900 and never learn why.
    ///
    /// It takes no checkpoint and does not make the document dirty. Naming the paper is not an edit
    /// of what is drawn on it, so the baseline's artboard moves with the draft's — a host that
    /// hands over a picture at open must not find the session already unsaved.
    public func setBackdrop(_ image: CGImage?, adoptingSize: Bool = true) {
        backdrop = image
        guard adoptingSize, let image else { return }
        let size = CGSize(width: image.width, height: image.height)
        guard size != doc.canvasSize, size.width >= 1, size.height >= 1 else { return }
        doc.canvasSize = size
        baseline.canvasSize = size
        opened.canvasSize = size
        toolState = toolState.rescaled(to: size)
        // Only once there is a window to fit into. Before the first layout the workspace's own
        // fit is still to come, and fitting against nothing would put the picture somewhere the
        // next frame has to move it back from.
        guard viewportSize.width > 0, viewportSize.height > 0 else { return }
        viewport = Viewport.fitting(CGRect(origin: .zero, size: size), in: viewportSize)
    }
    /// The pictures themselves, keyed by the id their items carry. Items are copied on every undo
    /// checkpoint, and a bitmap is not a thing to copy.
    ///
    /// `CGImage` rather than `NSImage` because that is what both the canvas and the export draw
    /// through: an `NSImage` is a recipe for a picture at some size, and a renderer wants the
    /// pixels.
    var images: [UUID: CGImage] = [:]
    /// The drawing itself. Everything the canvas shows, everything undo restores, and the only
    /// thing a host would ever save — kept in one value so those three can never disagree.
    public internal(set) var doc = Doc(canvasSize: CGSize(width: 1200, height: 900)) {
        didSet {
            reportChange()
            settleActivePlane()
        }
    }

    /// The document as it was opened, or as it was last saved. What dirtiness is measured against.
    ///
    /// Frozen between those two moments on purpose: moving it any other time would silently
    /// un-dirty a session somebody has drawn on, which is the one way a save-or-discard dialog can
    /// lie.
    private(set) var baseline: Doc {
        didSet { reportChange() }
    }

    /// The document as `open(_:)` or `openDocument()` last adopted it. Unlike `baseline` it does
    /// not move on a save, so a host that saves while the user draws can still go back to where
    /// the session started (`revertToOpened()`).
    private(set) var opened: Doc

    /// Which document the editor is holding — the one ⌘S writes and the one `open(_:)` moves.
    ///
    /// Model state rather than a constant on the profile, because a markup surface keys its layer
    /// by the picture beneath it and the user walks from picture to picture without the editor
    /// being rebuilt. Seeded from the profile, so a host with one document never thinks about it.
    public private(set) var documentKey: DocumentKey {
        didSet { reportChange() }
    }
    /// Unified pointer-gesture state machine: one source of truth for every in-flight drag.
    var gesture: ActiveGesture = .none
    /// How many of a freehand draft's points were drawn before ⇧ went down; the straight run starts
    /// at the last of them.
    var straightFrom: Int?

    var draft: Item?
    /// Items taken by ⌘C. Kept per editor, so a host that walks the editor from one picture to the
    /// next can paste marks copied on the last one.
    var clipboard: ItemClipboard?
    /// The system pasteboard's change count. A seam so tests do not depend on the real pasteboard.
    var pasteboardChangeCount: () -> Int = { NSPasteboard.general.changeCount }
    /// Everything currently gathered. A set, not one id: a marquee gathers as many as it crosses,
    /// and every action that reads the selection is written to take however many it finds.
    var selection: Set<Item.ID> = [] {
        didSet {
            // Gathering something else ends the ⌘D echo: the repeat-the-last-move trick only holds
            // while the very layers ⌘D made are still the ones in hand. Reselect them later and the
            // next duplicate lands in place again, rather than jumping by a move made long ago.
            if let echo = duplicateEcho, echo.ids != selection { duplicateEcho = nil }
        }
    }
    var status = "Ready"

    /// The items, as a door onto the doc. Every call site that reads or writes a list of items goes
    /// through here, so moving the document under them cost nothing.
    public var items: [Item] {
        get { doc.items }
        set { doc.items = newValue }
    }

    /// What the export is taken through. Read freely; write through `setCrop` so it lands on the
    /// undo stack — a crop that cannot be taken back is the one edit that looks like lost work.
    var crop: CGRect? { doc.crop }

    /// The pen's live path, still being placed anchor by anchor. It is not an item yet: nothing is
    /// on the canvas, nothing is in the undo stack, and Escape can throw it away.
    var pathDraft: PathShape?
    /// Where the pointer is while the pen is armed — the rubber band from the last anchor.
    var pathCursor: CGPoint?
    /// Which anchor of the path being edited is showing its handles.
    var pathFocus: Int?

    /// Points clicked toward the perspective plane being placed, two per line. Not an item until the
    /// third line, and with a plane open they are the start of its fourth.
    var perspectivePoints: [CGPoint] = []
    /// The three-line plane just placed, which the next line still joins.
    var perspectiveOpenID: Item.ID?
    /// Where the pointer is while Perspective is armed: the rubber band from a line's start point.
    var perspectiveCursor: CGPoint?
    var perspectiveHandleDrag: PerspectiveHandleDrag?

    /// The plane new marks are drawn on (ADR 0005 §6). View state: not in the document and not
    /// undone. Ends with ⎋, the inspector's toggle, or the plane going or no longer solving.
    var activePlane: Item.ID?
    /// The plane the pen's live path is being placed on, fixed when its first anchor lands.
    var pathPlane: Item.ID?

    /// The text layer being typed into, if any. Editing is a place you are, like the crop: while it
    /// is on, the layer is drawn by a real text view with a real caret instead of by the canvas, and
    /// every key belongs to the words rather than to the tools.
    var editingTextID: Item.ID?

    /// Whether a text layer has the caret. What a host with its own key routing asks before it
    /// offers the editor a keystroke: while words are being set, every key is the text's, and a
    /// host that intercepts `keyDown` ahead of the responder chain has to be able to stand down.
    public var isEnteringText: Bool { editingTextID != nil }

    /// The G / S / R transform following the pointer, if one is running.
    var modalTransform: ModalTransform?
    /// Where the pointer last was over the editor, in artboard units. What a G, S or R measures
    /// the pointer's travel from.
    var pointer: CGPoint?
    /// The centre lines a moving selection has snapped to, while it is moving.
    var snapGuides: [Snapping.Guide] = []

    /// The picture being cropped, if any. Crop is a mode you enter and leave, exactly as in Figma:
    /// while it is on, the grips move the window over the picture instead of scaling it.
    var cropTarget: Item.ID?

    /// How a gathered item is marked. Presentation only, like chrome hiding: the same selection
    /// wearing different handwriting. Starts as the host's, and the inspector may change it.
    var selectionSkin: SelectionSkin

    /// The colour every mark on a gathered item is painted in — the crop's frame included, since a
    /// crop is the same subject marked for a different verb. `nil` leaves each skin its own.
    var selectionTint: Color? { profile.selectionTint }

    /// Presentation only: `⌘\\` gives the picture the whole window. Never touches the drawing, the
    /// undo stack, or the armed tool.
    var isChromeHidden = false

    // MARK: The view onto the picture

    /// The artboard's own size. Every point in every item is in these units, so zooming changes
    /// what you see and never what is drawn.
    var canvasSize: CGSize { doc.canvasSize }
    var picture: CGRect { doc.bounds }
    /// Scale and offset. Presentation only, like `isChromeHidden`.
    var viewport = Viewport() {
        didSet {
            guard isOverlay, viewport != exactFit else { return }
            viewport = exactFit
        }
    }
    var isOverlay: Bool { profile.surface.isOverlay }
    /// The artboard edge to edge in the editor: the only viewport an overlay has.
    private var exactFit: Viewport {
        Viewport.fitting(CGRect(origin: .zero, size: canvasSize), in: viewportSize, margin: 0)
    }
    /// How much room the editor has for the picture — what "fit" and "zoom at the pointer" measure
    /// against. Written by the workspace's layout.
    var viewportSize: CGSize = .zero
    /// Space held: every drag is a pan while it is, exactly as in Figma.
    var isSpacePanning = false
    /// Set once, so the first frame arrives fitted rather than at whatever 100% happens to be.
    private var hasFitted = false

    var zoomLabel: String { viewport.label }

    func setViewportSize(_ size: CGSize) {
        guard size != viewportSize else { return }
        viewportSize = size
        if isOverlay {
            viewport = exactFit
        } else if !hasFitted, size.width > 0, size.height > 0 {
            hasFitted = true
            viewport = Viewport.fitting(CGRect(origin: .zero, size: canvasSize), in: size)
        }
    }

    func zoom(by factor: CGFloat, around anchor: CGPoint) {
        viewport = viewport.zoomed(by: factor, around: anchor, canvas: canvasSize, in: viewportSize)
        status = "Zoom \(viewport.label)"
    }

    func stepZoom(_ direction: Int) {
        viewport = viewport.stepped(direction, canvas: canvasSize, in: viewportSize)
        status = "Zoom \(viewport.label)"
    }

    func setZoom(_ scale: CGFloat) {
        let centre = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        viewport = viewport.zoomed(to: scale, around: centre, canvas: canvasSize, in: viewportSize)
        status = "Zoom \(viewport.label)"
    }

    func pan(by delta: CGSize) {
        viewport = viewport.panned(by: delta)
    }

    /// A point in the editor's own units, in artboard units — what a drop landing on the workspace
    /// has to be told before it can be laid down where it was let go.
    func artboardPoint(_ point: CGPoint) -> CGPoint {
        viewport.canvasPoint(point, canvas: canvasSize, in: viewportSize)
    }

    /// The middle of what the viewport is showing. Where a pasted picture goes, because "the middle
    /// of the picture" is somewhere else entirely once you have panned away from it.
    var visibleCenter: CGPoint {
        CGPoint(
            x: canvasSize.width / 2 - viewport.pan.width / viewport.zoom,
            y: canvasSize.height / 2 - viewport.pan.height / viewport.zoom
        )
    }

    /// ⇧1 — the whole artboard, centred.
    func zoomToFit() {
        viewport = Viewport.fitting(CGRect(origin: .zero, size: canvasSize), in: viewportSize)
        status = "Zoom to fit · \(viewport.label)"
    }

    /// ⇧2 — what is gathered, filling the view. With nothing gathered it is ⇧1.
    func zoomToSelection() {
        guard let union = doc.outline(of: selection), !union.isNull else { return zoomToFit() }
        viewport = Viewport.fitting(union.insetBy(dx: -8, dy: -8), of: canvasSize, in: viewportSize)
        status = "Zoom to selection · \(viewport.label)"
    }

    private var history = History<Doc>()

    /// The tools this host offers, in its own order. The catalog is the vocabulary; this is the
    /// menu, and they are not the same list.
    var tools: [ToolDescriptor] { profile.descriptors }
    var active: ToolID { toolState.active }
    var activeDescriptor: ToolDescriptor { ToolCatalog.descriptor(for: active)! }
    var activeStyle: ToolStyle { style(for: active) }

    /// A tool's settings: what it was last set to, or what the host says a fresh one looks like on
    /// a picture this size. Every read goes through here so the profile's defaults are the ones a
    /// first stroke actually gets, rather than a preset the host never chose.
    func style(for tool: ToolID) -> ToolStyle {
        toolState.styles[tool] ?? profile.freshStyle(tool, canvasSize)
    }

    var visibleItems: [Item] { draft.map { items + [$0] } ?? items }

    func arm(_ tool: ToolID) {
        if tool != .path { finishPath() }
        gesture = .none
        draft = nil
        cropTarget = nil
        // And it leaves the words, for the same reason.
        endTextEditing()
        // A plane in hand when a drawing tool is armed is the plane the tool draws on.
        if Self.drawsOnPlanes(tool), selection.count == 1, let plane = selectedItem, plane.tool == .perspective,
           doc.projection(onPlane: plane.id) != nil {
            activePlane = plane.id
        }
        toolState.arm(tool)
        // The pen keeps the selection: reaching for it with a path selected is how you get to that
        // path's anchors, the way ⏎ enters a vector in Figma.
        if tool != .select, !(tool == .path && selectedItem?.tool == .path) { selection.removeAll() }
        pathFocus = nil
        status = "\(activeDescriptor.name) armed"
    }

    // MARK: The pen

    /// Turns the live draft into an item. A path with one anchor draws nothing, so it is dropped.
    @discardableResult
    func finishPath() -> Bool {
        guard let draft = pathDraft else { return false }
        let plane = pathPlane
        pathDraft = nil
        pathCursor = nil
        pathPlane = nil
        guard draft.isDrawable else {
            status = "Path discarded"
            return false
        }
        var item = newMark(.path, at: draft.nodes[0].point.cg, on: plane)
        item.pathShape = draft
        commit(item)
        status = draft.isClosed
            ? "Closed path · \(draft.nodes.count) anchors"
            : "Path · \(draft.nodes.count) anchors"
        return true
    }

    /// ⌫ on an anchor while the pen is in a path: the anchor goes, the path stays. The last two
    /// anchors are the path, so removing one of those is deleting the path itself.
    func removeFocusedAnchor() -> Bool {
        guard active == .path, let focus = pathFocus else { return false }
        if var draft = pathDraft {
            guard draft.nodes.indices.contains(focus) else { return false }
            draft = PathTool.removingNode(draft, at: focus)
            pathDraft = draft.isEmpty ? nil : draft
            pathFocus = nil
            return true
        }
        guard let item = selectedItem, item.tool == .path, let shape = item.pathShape,
              shape.nodes.indices.contains(focus) else { return false }
        guard shape.nodes.count > 2 else { return false }
        applyTransform { $0.pathShape = PathTool.removingNode(shape, at: focus) }
        pathFocus = nil
        status = "Anchor removed"
        return true
    }

    func cancelPath() {
        guard pathDraft != nil else { return }
        pathDraft = nil
        pathCursor = nil
        pathPlane = nil
        status = "Path discarded"
    }


    /// The two subjects of the inspector. A selected item takes every setting over — its edit is a
    /// committed change and therefore one undo entry; with nothing selected the same rows write the
    /// armed tool's remembered style, which is not an edit of the drawing at all.
    ///
    /// While a text layer is being typed into, the visit already holds its checkpoint
    /// (`beginTextEditing`), so a colour or size picked mid-sentence joins that one undo step. A
    /// second checkpoint would also be the one `endTextEditing` drops for an empty layer, leaving
    /// the placement's checkpoint behind.
    func applyStyle(_ update: (inout ToolStyle) -> Void) {
        guard !selection.isEmpty else {
            var value = activeStyle
            update(&value)
            toolState.setStyle(value, for: active)
            return
        }
        if editingTextID == nil { checkpoint() }
        for index in items.indices where selection.contains(items[index].id) {
            update(&items[index].style)
        }
    }

    /// A line weight, set on whatever `applyStyle` is pointing at. A weight of nothing is no stroke,
    /// and sides drawn at a preset keep that preset at the new weight.
    func setWeight(_ weight: Double) {
        applyStyle {
            let preset = $0.sides?.preset(weight: $0.width)
            $0.width = weight
            $0.hasStroke = weight > 0
            if let preset { $0.sides = SideWeights.preset(preset, weight: weight) }
        }
    }

    static let brushWeights: ClosedRange<Double> = 1...400

    /// The armed drawing tool's weight, moved for the next mark. Anything gathered is let go first,
    /// because the weight is being set for the mark after it. Declined with Select in hand or a tool
    /// that has no line, so the keystroke falls through.
    @discardableResult
    func resizeBrush(_ next: (Double) -> Double) -> Bool {
        guard active != .select, activeDescriptor.capabilities.contains(.strokeWidth),
              editingTextID == nil, modalTransform == nil else { return false }
        selection.removeAll()
        let weight = next(activeStyle.width)
        setWeight(min(max(weight, Self.brushWeights.lowerBound), Self.brushWeights.upperBound))
        lightBrush()
        return true
    }

    /// Where the pointer is on the canvas, for the ring that shows the armed tool's weight.
    var brushPointer: CGPoint?
    /// True for a moment after the weight was moved: the ring glows, and shows for tools that
    /// otherwise draw without one.
    private(set) var isBrushLit = false
    private var brushDimming: Task<Void, Never>?

    private func lightBrush() {
        isBrushLit = true
        brushDimming?.cancel()
        brushDimming = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.isBrushLit = false
        }
    }

    /// Geometry edits from the panel. Only ever an item's: an armed tool has no place on the canvas
    /// to be at, which is why the transform rows disappear when nothing is selected.
    func applyTransform(_ update: (inout Item) -> Void) {
        guard let id = primarySelection, let index = items.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        update(&items[index])
    }

    func toggleChrome() {
        isChromeHidden.toggle()
        status = isChromeHidden ? "Controls hidden (⌘\\)" : "Controls shown"
    }

    // MARK: - Copy and paste

    /// What ⌘C took: the items, the bitmaps their pictures point at, and the system pasteboard's
    /// change count at that moment.
    ///
    /// Held in memory rather than written to `NSPasteboard`: a clipboard-manager host records
    /// every pasteboard write as a new clip, and nothing outside this editor can read items. The
    /// change count decides which of the two clipboards ⌘V means — whichever was written last.
    struct ItemClipboard {
        var items: [Item]
        var images: [UUID: CGImage]
        var changeCount: Int
        /// How many times this copy has been pasted, which is how far the next paste steps out.
        var pastes = 0
    }

    /// ⌘C. Nothing gathered, or words being typed, leaves the key to the host and the text view.
    @discardableResult
    func copySelection() -> Bool {
        guard !selection.isEmpty, editingTextID == nil else { return false }
        let copied = selectedItems
        let pictures = Set(copied.compactMap(\.imageID))
        clipboard = ItemClipboard(
            items: copied,
            images: images.filter { pictures.contains($0.key) },
            changeCount: pasteboardChangeCount()
        )
        status = "Copied \(copied.count) item\(copied.count == 1 ? "" : "s")"
        return true
    }

    /// ⌘V with items on the editor's clipboard: copies laid on top, selected, as one undo step.
    /// `false` when there is nothing copied or the system pasteboard has been written since.
    @discardableResult
    func pasteItems() -> Bool {
        guard var held = clipboard, !held.items.isEmpty, editingTextID == nil,
              held.changeCount == pasteboardChangeCount() else { return false }
        held.pastes += 1
        clipboard = held
        let offset = Self.pasteOffset(
            of: held.items, into: doc, pastes: held.pastes, step: Self.pasteStep / viewport.zoom
        )
        if active != .select { arm(.select) }
        cropTarget = nil
        checkpoint()
        images.merge(held.images) { current, _ in current }
        let (next, copies) = doc.pasting(held.items, offsetBy: offset)
        doc = next
        selection = Set(copies.map(\.id))
        status = "Pasted \(copies.count) item\(copies.count == 1 ? "" : "s")"
        return true
    }

    /// How far one paste steps out, in screen points, so the copy is visible at any zoom.
    static let pasteStep: CGFloat = 10

    /// Where the `pastes`-th paste lands. With a copied item still where it was copied, each paste
    /// steps one `step` further along the diagonal so it does not hide under the original; with the
    /// originals gone or moved, the first paste lands in place, as in frwd-2.
    static func pasteOffset(of copied: [Item], into doc: Doc, pastes: Int, step: CGFloat) -> CGSize {
        let originalsInPlace = copied.contains { source in
            doc.items.contains { $0.id == source.id && $0.points == source.points }
        }
        let steps = CGFloat(originalsInPlace ? pastes : pastes - 1)
        return CGSize(width: steps * step, height: steps * step)
    }

    /// ⌘V. Items copied in the editor when they are the newest thing copied, otherwise a picture
    /// off the pasteboard. `false` when there is neither, so the key goes back to the host.
    @discardableResult
    func paste() -> Bool {
        if pasteItems() { return true }
        guard let image = ImageSource.fromPasteboard() else {
            status = "Nothing on the clipboard to paste"
            return false
        }
        insertImage(image)
        return true
    }

    /// ⌘A. Everything on the canvas, with Select in hand.
    @discardableResult
    func selectAll() -> Bool {
        guard !items.isEmpty, editingTextID == nil else { return false }
        if active != .select { arm(.select) }
        cropTarget = nil
        selection = Set(items.map(\.id))
        status = "\(items.count) item\(items.count == 1 ? "" : "s") selected"
        return true
    }

    // MARK: - Pictures

    /// A pasted or dropped picture: laid down at its natural size — shrunk to fit when the artboard
    /// is smaller — centred on whatever the viewport is showing, and handed straight to Select.
    public func insertImage(_ image: NSImage, at point: CGPoint? = nil) {
        let natural = image.size.width > 0 && image.size.height > 0
            ? image.size
            : CGSize(width: 320, height: 240)
        let limit = CGSize(width: canvasSize.width * 0.8, height: canvasSize.height * 0.8)
        let scale = min(1, min(limit.width / natural.width, limit.height / natural.height))
        let size = CGSize(width: natural.width * scale, height: natural.height * scale)
        let centre = point ?? visibleCenter
        let origin = CGPoint(x: centre.x - size.width / 2, y: centre.y - size.height / 2)

        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            status = "That picture could not be read"
            return
        }
        let key = UUID()
        images[key] = bitmap
        var item = Item(
            tool: .image,
            style: profile.freshStyle(.image, canvasSize),
            points: [origin, CGPoint(x: origin.x + size.width, y: origin.y + size.height)]
        )
        item.imageID = key
        item.isAspectLocked = true
        toolState.arm(.select)
        commit(item)
        status = "Image placed · \(Int(natural.width))×\(Int(natural.height)) — double-click to crop"
    }

    /// The picture's frame and window as the crop was entered, so it can be put back.
    private var cropEntry: (frame: CGRect, window: CGRect)?

    /// Entering the crop, the way ⏎ enters a vector: the picture stays selected, and the grips stop
    /// scaling it and start moving the window over it.
    func beginCrop(_ id: Item.ID) {
        guard let item = items.first(where: { $0.id == id }), item.tool == .image else { return }
        toolState.arm(.select)
        selection = [id]
        cropTarget = id
        cropEntry = (item.frame, item.imageCrop)
        status = "Cropping — drag the edges, drag the picture to reframe, ⎋ when done"
    }

    /// Leaving it. Nothing to commit: every frame of the crop was already a committed edit.
    @discardableResult
    func endCrop() -> Bool {
        guard cropTarget != nil else { return false }
        cropTarget = nil
        cropEntry = nil
        status = "Crop applied"
        return true
    }

    /// Leaving it the other way: the picture goes back to the frame and the window it wore on the
    /// way in.
    ///
    /// Putting it back is an edit like any other, because every drag on the way here was one too —
    /// so ⌘Z after a cancel steps back *into* the crop rather than pretending the visit never
    /// happened, which is the honest reading of an undo stack made of frames.
    @discardableResult
    func cancelCrop() -> Bool {
        guard let id = cropTarget, let entry = cropEntry else { return false }
        cropTarget = nil
        cropEntry = nil
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].frame != entry.frame || items[index].imageCrop != entry.window
        else {
            status = "Crop cancelled"
            return true
        }
        checkpoint()
        items[index].frame = entry.frame
        items[index].imageCrop = entry.window
        status = "Crop cancelled"
        return true
    }

    // MARK: Typing

    /// Entering a text layer, the way double-clicking one does in Figma: the caret appears in the
    /// words rather than in a panel field.
    ///
    /// A layer that has just been placed already put its checkpoint on the stack, so it does not
    /// take another — one ⌘Z should undo "there is a text layer here", not the last keystroke.
    func beginTextEditing(_ id: Item.ID, checkpointFirst: Bool = true) {
        guard let item = items.first(where: { $0.id == id }), item.tool == .text else { return }
        if checkpointFirst { checkpoint() }
        toolState.arm(.select)
        selection = [id]
        cropTarget = nil
        editingTextID = id
        status = "Typing — ⎋ when done"
    }

    /// Leaving it. A layer nobody typed into is not a layer: an empty one is taken back off the
    /// canvas along with the checkpoint that put it there, so the undo stack has no ghost in it.
    @discardableResult
    func endTextEditing() -> Bool {
        guard let id = editingTextID else { return false }
        editingTextID = nil
        if let item = items.first(where: { $0.id == id }), item.text.isEmpty {
            items.removeAll { $0.id == id }
            selection.remove(id)
            dropLastCheckpoint()
            status = "Empty text discarded"
        } else {
            status = "Text set"
        }
        return true
    }

    /// The words, as they are typed. No checkpoint per keystroke: the whole visit to the layer is
    /// one undo, which is what `beginTextEditing` put on the stack.
    func setText(_ text: String, for id: Item.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].text != text else { return }
        items[index].text = text
    }

    /// Takes back the last checkpoint. Only for an edit that undid itself — a placed layer that was
    /// removed again — where leaving the checkpoint would make one ⌘Z do nothing at all.
    private func dropLastCheckpoint() {
        history.forgetLastRecord()
    }

    // MARK: Mutation with undo

    private func checkpoint() {
        history.record(doc)
    }

    /// A drawn item lands unselected: selecting is the Select tool's job, and a drawing tool stays
    /// in hand for the next shape until ⎋ or V. A single-use tool hands Select back with its item
    /// gathered, because placing text or a note is followed by typing into it, not by placing another.
    func commit(_ item: Item) {
        checkpoint()
        items.append(item)
        if activeDescriptor.capabilities.contains(.singleUse) { toolState.arm(.select) }
        selection = active == .select ? [item.id] : []
    }

    /// How far, in screen points, the pointer has to travel from the press before a drawing tool
    /// draws anything. A click is not a shape.
    static let drawThreshold: CGFloat = 4

    /// A dragged-out shape, kept only when the pointer travelled at least `drawThreshold` screen
    /// points from the press. A mark on a plane is measured where it shows.
    @discardableResult
    func commitDrawn(_ item: Item) -> Bool {
        let shown = item.plane.flatMap(doc.projection(onPlane:)).map { p in item.points.compactMap(p.image) }
        guard Self.travel(of: shown ?? item.points) >= Self.drawThreshold / viewport.zoom else { return false }
        commit(item)
        return true
    }

    /// The furthest any point lies from the first.
    static func travel(of points: [CGPoint]) -> CGFloat {
        guard let first = points.first else { return 0 }
        return points.reduce(0) { max($0, hypot($1.x - first.x, $1.y - first.y)) }
    }

    func replaceItems(_ next: [Item]) {
        guard next != items else { return }
        checkpoint()
        items = next
    }

    func mutateSelected(_ update: (inout Item) -> Void) {
        guard let id = primarySelection, let index = items.firstIndex(where: { $0.id == id }) else { return }
        update(&items[index])
    }

    /// Everything gathered, in draw order — the order the layer list and every batch edit read.
    var selectedItems: [Item] { items.filter { selection.contains($0.id) } }

    /// The one the settings panel speaks for. With several gathered the panel still needs a subject
    /// to read numbers from, and the frontmost is the one the user grabbed last.
    var primarySelection: Item.ID? { selectedItems.last?.id }

    var selectedItem: Item? { selectedItems.last }

    /// The item a click at `point` would grab, for the hover outline. Only while Select is in hand
    /// and nothing is being dragged, typed into or cropped, and never one already gathered: that
    /// one wears the selection already.
    func hoverTarget(at point: CGPoint, tolerance: CGFloat, isDragging: Bool) -> Item.ID? {
        guard active == .select, !isDragging, !isSpacePanning, editingTextID == nil,
              cropTarget == nil, modalTransform == nil, let id = doc.hitTest(point, tolerance: tolerance),
              !selection.contains(id) else { return nil }
        return id
    }

    /// Selecting one thing, or adding it to what is already gathered (⇧-click).
    func select(_ id: Item.ID?, additive: Bool = false) {
        guard let id else {
            if !additive { selection.removeAll() }
            return
        }
        if additive {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if !selection.contains(id) {
            selection = [id]
        }
    }

    /// What ⌘D last laid down, and where it stood when it did. Duplicating the same layers again
    /// after moving them repeats that move — ⌘D, drag, ⌘D, ⌘D lays out an evenly spaced row, which
    /// is the whole point of Figma's duplicate.
    private var duplicateEcho: (ids: Set<Item.ID>, origin: CGPoint)?

    /// A copy of everything gathered, laid on top in draw order and handed the selection, so the
    /// next thing you do happens to the copy rather than to the original — Figma exactly.
    ///
    /// `offset` nil means "repeat the last duplicate's move": the first ⌘D lands in place, and each
    /// one after a drag lands the same distance further along.
    @discardableResult
    func duplicateSelection(offset: CGSize? = nil, recordCheckpoint: Bool = true) -> [Item.ID] {
        let sources = selectedItems
        guard !sources.isEmpty else { return [] }
        let step = offset ?? echoedOffset(for: sources)
        if recordCheckpoint { checkpoint() }
        endTextEditing()
        cropTarget = nil
        let (next, copies) = doc.duplicating(Set(sources.map(\.id)), offsetBy: step)
        doc = next
        selection = Set(copies.map(\.id))
        duplicateEcho = (selection, origin(of: selection))
        status = "Duplicated \(copies.count) item\(copies.count == 1 ? "" : "s")"
        return copies.map(\.id)
    }

    /// How far the last duplicate has been moved since it was made. Zero unless these are exactly
    /// the layers ⌘D produced last time, so a duplicate of anything else starts in place again.
    private func echoedOffset(for sources: [Item]) -> CGSize {
        guard let echo = duplicateEcho, echo.ids == Set(sources.map(\.id)) else { return .zero }
        let now = origin(of: echo.ids)
        return CGSize(width: now.x - echo.origin.x, height: now.y - echo.origin.y)
    }

    /// Where the items show on screen, so the echo repeats a picture offset for marks on a plane too.
    private func origin(of ids: Set<Item.ID>) -> CGPoint {
        doc.outline(of: ids).map(\.origin) ?? .zero
    }

    /// An arrow key: what is gathered moves by `offset`, as one undo step per press. `false` with
    /// nothing gathered, so the arrow stays the host's.
    @discardableResult
    func nudgeSelection(by offset: CGSize) -> Bool {
        guard !selection.isEmpty, editingTextID == nil else { return false }
        checkpoint()
        doc = doc.moving(selection, by: offset)
        status = "Moved \(Int(offset.width)), \(Int(offset.height))"
        return true
    }

    /// The press of an ⌥-drag: a copy of everything gathered is laid in place and takes the
    /// selection, so the drag moves the copy and leaves the original. No checkpoint yet; the
    /// release makes the whole gesture one undo step.
    struct DuplicateDrag {
        let before: [Item]
        let originals: Set<Item.ID>
    }

    func beginDuplicateDrag() -> DuplicateDrag? {
        guard !selection.isEmpty, editingTextID == nil else { return nil }
        let drag = DuplicateDrag(before: items, originals: selection)
        duplicateSelection(offset: .zero, recordCheckpoint: false)
        return drag
    }

    /// The release of an ⌥-drag. A copy that never left the original is taken back with no undo
    /// step, the way an ⌥-click in Figma duplicates nothing; otherwise the copy stays as one step.
    func endDuplicateDrag(_ drag: DuplicateDrag) {
        let sources = drag.before.filter { drag.originals.contains($0.id) }.map(\.points)
        guard sources != selectedItems.map(\.points) else {
            items = drag.before
            selection = drag.originals
            status = "Nothing duplicated"
            return
        }
        commitDrag(from: drag.before)
    }

    /// The release of a drag that wrote `items` frame by frame: the drawing as it now stands,
    /// recorded against `baseline` as one undo step.
    func commitDrag(from baseline: [Item]) {
        let moved = items
        items = baseline
        replaceItems(moved)
    }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        checkpoint()
        let count = selection.count
        doc = doc.removing(selection)
        selection.removeAll()
        cropTarget = nil
        status = "Deleted \(count) item\(count == 1 ? "" : "s")"
    }

    func undo() {
        guard let previous = history.undo(from: doc) else { return }
        restore(previous)
        status = "Undo"
    }

    func redo() {
        guard let next = history.redo(from: doc) else { return }
        restore(next)
        status = "Redo"
    }

    /// Stepping the document back or forward. What was gathered is kept if it is still there to
    /// gather — undoing a move should leave the shape in hand, not drop it — and anything naming a
    /// layer that has just gone goes with it.
    private func restore(_ next: Doc) {
        doc = next
        let living = Set(next.items.map(\.id))
        selection.formIntersection(living)
        if let target = cropTarget, !living.contains(target) { cropTarget = nil }
        if let editing = editingTextID, !living.contains(editing) { editingTextID = nil }
        cancelTransientState()
    }

    /// The page crop, as one committed edit. `nil` clears it.
    func setCrop(_ rect: CGRect?) {
        guard rect != doc.crop else { return }
        checkpoint()
        doc.crop = rect
        status = rect == nil ? "Crop cleared" : "Crop set"
    }

    /// The page crop baked in: what was framed becomes the picture. One committed edit, and the
    /// viewport is refitted because the artboard the last fit was measured against is gone.
    ///
    /// The remembered widths move with it. A crop makes the picture smaller, and this editor's one
    /// rule about lengths is that a remembered one is relative to the picture it was set on — so a
    /// pen set fat stays fat *for this picture*, rather than becoming a slab on a quarter of it.
    func applyCrop() {
        guard doc.crop != nil else { return }
        checkpoint()
        doc = doc.applyingCrop()
        toolState = toolState.rescaled(to: doc.canvasSize)
        viewport = Viewport.fitting(CGRect(origin: .zero, size: canvasSize), in: viewportSize)
        status = "Cropped to \(Int(canvasSize.width)) × \(Int(canvasSize.height))"
    }

    public var canUndo: Bool { history.canUndo }
    public var canRedo: Bool { history.canRedo }

    /// Whether there is work here that the store does not have.
    ///
    /// The document compared with the baseline, in content — **not** `Doc`'s own `==`, which counts
    /// `revision`. The revision is derived: it moves when an item is written even if the write puts
    /// the item back where it was, so a drag out and back, or an edit and its undo, would leave a
    /// session that says it is unsaved while holding exactly what was opened.
    ///
    /// It used to be `!doc.isEmpty`, which is the right answer for a scratch pad and the wrong one
    /// for anything offering save and cancel: it called a freshly opened five-item layer dirty and
    /// a document emptied since it was saved clean.
    public var isDirty: Bool { !doc.contentEquals(baseline) }

    /// Whether the drawing differs from what was opened (even after autosave moved `baseline`).
    var hasChangesSinceOpen: Bool { !doc.contentEquals(opened) }

    /// Back to what was opened or last saved, throwing away everything since.
    ///
    /// One committed edit, so ⌘Z brings the work back. `cancelCrop`'s argument, for the whole
    /// document: every edit on the way here was on the stack, and a discard that quietly emptied
    /// the stack too would be the one action in the editor with no way back.
    @discardableResult
    public func discard() -> Bool {
        guard isDirty else { return false }
        checkpoint()
        restore(baseline)
        status = "Reverted to the last saved state"
        return true
    }

    /// Back to the document as it was opened, throwing away every edit since, saved or not.
    ///
    /// `discard()` goes back to the last save, which is the opened document only while nothing has
    /// been saved. A host that saves as the user draws needs this one for its discard button. One
    /// committed edit, so ⌘Z brings the work back. The result differs from the last save, so the
    /// session is dirty until the host saves it.
    @discardableResult
    public func revertToOpened() -> Bool {
        guard !doc.contentEquals(opened) else { return false }
        checkpoint()
        restore(opened)
        status = "Reverted to the document as it was opened"
        return true
    }

    /// What the host was last told. Held so the report is fired on the answer changing rather than
    /// on the document being written: a freehand stroke writes the doc once per pointer sample and
    /// turns a clean session dirty exactly once.
    private var reported: EditorChange?

    private func reportChange() {
        let next = EditorChange(documentKey: documentKey, isDirty: isDirty)
        guard next != reported else { return }
        reported = next
        profile.report(next)
    }

    /// ⌘E. The drawing, flattened to a PNG and handed to the host — the same walk, the same painter
    /// and the same redactions the canvas has been showing all along.
    ///
    /// PNG rather than the source's own format because the drawing is anti-aliased vector work over
    /// a picture, and re-encoding that as JPEG puts ringing around every arrow.
    ///
    /// Where the bytes go is the host's business, not the editor's: a demo runs a save panel, a
    /// markup surface writes back to the clip it was opened from.
    public func export() {
        do {
            status = try profile.deliver(
                AnnotationRenderer.renderPNG(
                    doc, into: backdrop, assets: images,
                    paper: isOverlay ? .clear : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
                )
            )
        } catch {
            status = "Could not export: \(error)"
        }
    }

    // MARK: - The document on disk

    /// ⌘S. The layer and its pictures, written where the next launch will look for them.
    ///
    /// The *document*, not the export: a saved layer is still every item, still editable, still
    /// undoable. The PNG is what you send someone; this is what you come back to.
    /// Written to `documentKey`, which is where the editor is: a host that has walked to another
    /// picture has moved the key, and a save that went on writing the one the profile named would
    /// put this layer's marks on the last picture's blob.
    ///
    /// A save that lands is the new baseline, so the session comes out of it clean.
    public func saveDocument() {
        guard let storage else {
            status = "Nowhere to save: Application Support is unavailable"
            return
        }
        let doc = doc
        let staged = stagedAssets(of: doc)
        let key = documentKey
        Task { [weak self] in
            do {
                try await storage.save(doc, assets: staged, for: key)
                await MainActor.run {
                    guard let self else { return }
                    // Only if the editor is still on the same document: a save that finished after
                    // the host walked away must not tell the next picture it has been saved.
                    if self.documentKey == key { self.baseline = doc }
                    self.status = doc.isEmpty
                        ? "Nothing to save — the document was removed"
                        : "Saved \(doc.items.count) item\(doc.items.count == 1 ? "" : "s")"
                }
            } catch {
                await MainActor.run { self?.status = "Could not save: \(error)" }
            }
        }
    }

    /// Whether the settings have been read, and whether any document has been opened. Both are
    /// once-per-editor questions — see `restoreOnce()`.
    private var hasRestoredToolState = false
    private var hasOpenedDocument = false

    /// The settings and the saved document, read **once per editor**.
    ///
    /// The view calls this when it appears, and a host whose view can appear more than once — a
    /// pane rebuilt as the shelf moves under it — must not have the drawing replaced by what is on
    /// disk every time it comes back. A host that handed over a picture and called `open(_:)` has
    /// already done the seed itself, which is the deliberate version of this, so the document half
    /// stands down entirely.
    public func restoreOnce() {
        if !hasRestoredToolState {
            hasRestoredToolState = true
            restoreToolState()
        }
        guard !hasOpenedDocument else { return }
        openDocument()
    }

    /// The saved document, back on the canvas — at launch, and on ⌘O.
    ///
    /// Reopening the document already in hand, and throwing away whatever has been drawn since,
    /// which is what ⌘O has always meant here. A key with nothing under it is not opened at all:
    /// at launch there is usually nothing yet, and emptying the canvas to say so would be a worse
    /// answer than leaving it alone.
    func openDocument() {
        hasOpenedDocument = true
        Task { [weak self] in
            guard let self, let fetched = await fetch(documentKey) else { return }
            adopt(fetched.doc, assets: fetched.assets)
        }
    }

    /// A stored document and the pictures it names, or `nil` when there is nothing under that key.
    private func fetch(_ key: DocumentKey) async -> (doc: Doc, assets: [UUID: Data])? {
        guard let storage, let loaded = (try? await storage.load(key)) ?? nil else { return nil }
        var assets: [UUID: Data] = [:]
        for id in loaded.assetIDs {
            if let bytes = try? await storage.assetData(AssetName.filename(for: id), for: key) {
                assets[id] = bytes
            }
        }
        return (loaded, assets)
    }

    /// Another document, on the same canvas. What a host walking from one picture to the next
    /// calls — notch keys a layer by the blob filename of the focused clip, and the user walks the
    /// shelf while the editor stays open.
    ///
    /// **Unsaved work is the host's to lose, and never the editor's.** A dirty document refuses the
    /// move and returns `false`, leaving everything exactly where it was; the host then saves, or
    /// asks, or calls again saying to discard. Save-first was the other candidate and it is worse:
    /// it writes a document nobody said to write, and a markup surface's whole point is that
    /// cancelling leaves the screenshot as it was found.
    ///
    /// A key with nothing stored under it opens empty rather than failing. An un-annotated picture
    /// is a picture with no marks on it yet, which is a blank layer, not an error.
    ///
    /// The pictures are fetched before anything is shown: a doc placed on the canvas whose images
    /// have not arrived yet would draw a frame of grey boxes, and one of those frames is enough to
    /// look like the pictures were lost.
    @discardableResult
    public func open(_ key: DocumentKey, discardingChanges: Bool = false) async -> Bool {
        guard discardingChanges || !isDirty else {
            status = "Unsaved changes — save or discard before opening another document"
            return false
        }
        let fetched = await fetch(key)
        hasOpenedDocument = true
        documentKey = key
        adopt(fetched?.doc ?? Doc(canvasSize: canvasSize), assets: fetched?.assets ?? [:])
        return true
    }

    /// The remembered settings, rescaled to the picture in front of us. Read once, at launch: a
    /// style set during this session is already the one in hand.
    func restoreToolState() {
        guard let toolStates else { return }
        Task { [weak self] in
            guard let saved = try? await toolStates.loadToolState() ?? nil else { return }
            await MainActor.run {
                guard let self else { return }
                // Assigning through `toolState` would write straight back to disk; harmless, but
                // the read is not an edit, so it does not pretend to be one.
                self.isRestoringToolState = true
                self.toolState = saved.rescaled(to: self.canvasSize)
                self.isRestoringToolState = false
            }
        }
    }

    /// A loaded document adopted whole: the drawing, the pictures it points at, a fresh undo stack
    /// — what was on the stack belonged to a document that is no longer open — and a fresh
    /// baseline, because what was just opened is by definition what has not been changed yet.
    private func adopt(_ loaded: Doc, assets: [UUID: Data]) {
        images = assets.compactMapValues(Self.bitmap(from:))
        // A layer saved against a picture that has since been re-encoded is scaled to the picture
        // in front of us rather than refused — the renderer's own rule, applied here too so the
        // canvas and the export do not disagree about which of the two sizes the marks are in.
        let ground = backdrop.map { CGSize(width: $0.width, height: $0.height) }
        let loaded = ground.map { loaded.scaled(to: $0) } ?? loaded
        doc = loaded
        baseline = loaded
        opened = loaded
        history = History<Doc>()
        selection.removeAll()
        cropTarget = nil
        editingTextID = nil
        cancelTransientState()
        toolState = toolState.rescaled(to: loaded.canvasSize)
        status = "Opened \(loaded.items.count) item\(loaded.items.count == 1 ? "" : "s")"
    }

    /// The pictures a save has to write, as PNG. Only the ones the document still names — an image
    /// deleted and undone away is not part of the drawing being saved.
    private func stagedAssets(of doc: Doc) -> [String: Data] {
        doc.assetIDs.reduce(into: [:]) { staged, id in
            guard let bitmap = images[id], let data = try? AnnotationRenderer.png(bitmap) else {
                return
            }
            staged[AssetName.filename(for: id)] = data
        }
    }

    private static func bitmap(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// True while a load is writing `toolState`, so the read does not echo straight back to disk.
    private var isRestoringToolState = false

    private func persistToolState() {
        guard let toolStates, !isRestoringToolState else { return }
        let state = toolState
        Task { try? await toolStates.saveToolState(state) }
    }

    // MARK: Z-order

    /// Every reorder is one committed edit, and a move that lands where it started is not an edit at
    /// all — `Doc.reordering` returns the same doc, and `replaceItems` drops an identical list, so
    /// the undo stack stays a list of things that actually moved.
    ///
    /// Re-stacking is defined for one layer at a time; several at once has no single answer, so the
    /// footer buttons do nothing until exactly one thing is gathered.
    func reorder(_ move: Doc.LayerMove, of id: Item.ID? = nil) {
        guard let id = id ?? (selection.count == 1 ? selection.first : nil) else { return }
        replaceItems(doc.reordering(id, move).items)
    }

    var nextBadgeNumber: Int { doc.nextBadgeNumber }
}
