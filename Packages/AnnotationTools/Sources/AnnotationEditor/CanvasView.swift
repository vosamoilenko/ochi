import AnnotationCore
import AnnotationRender
import AnnotationTools
import AnnotationUI
import AppKit
import SwiftUI

struct CanvasView: View {
    @Bindable var model: CanvasModel

    @State private var hovered: Item.ID?
    @State private var hoverCursor: NSCursor?
    @State private var effects = EffectCache()
    @State private var swallowsDrag = false
    @State private var panBaseline: CGSize?

    private var zoom: CGFloat { model.viewport.zoom }
    private var ui: CGFloat { model.uiScale }

    var body: some View {
        let previews = effects.previews(
            for: model.visibleItems, size: model.canvasSize, assets: model.images,
            background: model.backdrop
        )
        return Canvas { context, _ in
            context.scaleBy(x: zoom, y: zoom)
            let size = model.canvasSize
            drawGround(in: &context, size: size)
            if let crop = model.crop {
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.18)))
                var kept = context
                kept.clip(to: Path(crop))
                drawGround(in: &kept, size: size)
                context.stroke(
                    Path(crop), with: .color((model.selectionTint ?? model.selectionSkin.tint)),
                    style: StrokeStyle(lineWidth: 1.5 * ui, dash: [5 * ui, 4 * ui])
                )
            }
            let planes = visiblePlanes
            renderer(effects: previews, planes: planes).draw(
                model.visibleItems.filter { $0.id != model.editingTextID }, in: &context
            )
            drawSelection(in: &context, planes: planes)
            drawHover(in: &context, planes: planes)
            drawTransformGuides(in: &context)
            drawPen(in: &context, planes: planes)
            drawPerspective(in: &context)
            drawCrop(in: &context)
            drawBrush(in: &context)
            if let band = model.marqueeRect {
                let tint = model.selectionTint ?? model.selectionSkin.tint
                context.fill(Path(band), with: .color(tint.opacity(0.10)))
                context.stroke(Path(band), with: .color(tint.opacity(0.8)), lineWidth: ui)
            }
        }
        .frame(width: model.canvasSize.width * zoom, height: model.canvasSize.height * zoom)
        .background(model.backdrop == nil && !model.isOverlay ? Color.white : Color.clear)
        .overlay(alignment: .topLeading) { typing }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard !handlePan(value) else { return }
                    let start = canvas(value.startLocation)
                    let current = canvas(value.location)
                    model.brushPointer = current
                    if model.modalTransform != nil {
                        model.confirmTransform()
                        swallowsDrag = true
                        return
                    }
                    guard !swallowsDrag else { return }
                    if !model.isDragging {
                        hovered = nil
                        model.beginPointerDrag(at: start, modifiers: modifiers)
                    }
                    model.updatePointerDrag(start: start, current: current, modifiers: modifiers)
                }
                .onEnded { value in
                    guard !handlePan(value, ended: true) else { return }
                    if swallowsDrag {
                        swallowsDrag = false
                        return
                    }
                    model.endPointerDrag(
                        start: canvas(value.startLocation),
                        current: canvas(value.location),
                        modifiers: modifiers
                    )
                }
        )
        .simultaneousGesture(
            SpatialTapGesture(count: 2).onEnded { value in
                model.enterItem(at: canvas(value.location))
            }
        )
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                let spot = canvas(point)
                model.brushPointer = spot
                if model.active == .path { model.pathCursor = spot }
                if model.active == .perspective { model.perspectiveCursor = spot }
                updateCursor(at: spot)
                hovered = model.hoverTarget(
                    at: spot, tolerance: model.grabTolerance, isDragging: model.isDragging
                )
            case .ended:
                model.pathCursor = nil
                model.perspectiveCursor = nil
                model.brushPointer = nil
                hovered = nil
                setCursor(.arrow)
            }
        }
    }

    // MARK: - Ground, Selection, Hover

    private var visiblePlanes: PlaneIndex {
        model.draft == nil ? model.doc.planes : PlaneIndex(model.visibleItems, picture: model.picture)
    }

    private func renderer(effects: [Item.ID: EffectCache.Preview], planes: PlaneIndex) -> ItemRenderer {
        ItemRenderer(
            assets: model.images, effects: effects, fading: model.erasedIDs,
            picture: model.picture, planes: planes
        )
    }

    /// The armed tool's weight as a ring at the pointer: always for the freehand tools, and for a
    /// moment after the weight was moved for every tool that has one, when it also glows.
    private func drawBrush(in context: inout GraphicsContext) {
        guard let pointer = model.brushPointer, model.editingTextID == nil, model.active != .select,
              model.activeDescriptor.capabilities.contains(.strokeWidth),
              model.isBrushLit || CanvasModel.freehandTools.contains(model.active) else { return }
        let width = max(model.activeStyle.width, 2 * ui)
        let ring = Path(ellipseIn: CGRect(
            x: pointer.x - width / 2, y: pointer.y - width / 2, width: width, height: width
        ))
        if model.isBrushLit {
            var glow = context
            glow.addFilter(.shadow(color: .white.opacity(0.9), radius: 5 * ui))
            glow.addFilter(.shadow(color: .white.opacity(0.6), radius: 12 * ui))
            glow.stroke(ring, with: .color(.white), lineWidth: 1.6 * ui)
        }
        // A dark ring under the white one keeps it legible on a light screen.
        context.stroke(ring, with: .color(.black.opacity(0.4)), lineWidth: 2.4 * ui)
        context.stroke(ring, with: .color(.white.opacity(model.isBrushLit ? 1 : 0.85)), lineWidth: 1.2 * ui)
    }

    private func drawGround(in context: inout GraphicsContext, size: CGSize) {
        let paper = CGRect(origin: .zero, size: size)
        guard let backdrop = model.backdrop else {
            if !model.isOverlay { context.fill(Path(paper), with: .color(.white)) }
            return
        }
        context.draw(Image(decorative: backdrop, scale: 1), in: paper)
    }

    private func withRotation(of item: Item, in context: inout GraphicsContext, _ draw: (inout GraphicsContext) -> Void) {
        var frame = context
        if item.rotation != 0 {
            let c = item.center
            frame.translateBy(x: c.x, y: c.y)
            frame.rotate(by: .degrees(-item.rotation))
            frame.translateBy(x: -c.x, y: -c.y)
        }
        draw(&frame)
    }

    private func drawSelection(in context: inout GraphicsContext, planes: PlaneIndex) {
        for selected in model.selectedItems
        where selected.id != model.cropTarget && selected.id != model.editingTextID {
            let showsHandles = model.selection.count == 1 && selected.tool != .perspective
            switch planes.placement(of: selected) {
            case .plane(let projection):
                model.selectionSkin.paint(
                    corners: model.doc.pictureCorners(of: selected, planes: planes),
                    grips: showsHandles ? Self.grips(of: selected, on: projection, in: model.picture) : [],
                    in: &context, ui: ui, tint: model.selectionTint
                )
            case .picture:
                withRotation(of: selected, in: &context) { frame in
                    model.selectionSkin.paint(
                        selected.outline(in: model.picture), in: &frame, ui: ui,
                        showsHandles: showsHandles, tint: model.selectionTint
                    )
                }
            case .unavailable:
                break
            }
        }
    }

    private func drawHover(in context: inout GraphicsContext, planes: PlaneIndex) {
        guard let id = hovered, !model.selection.contains(id), model.active == .select,
              let item = model.items.first(where: { $0.id == id }) else { return }
        if item.plane != nil, planes.placement(of: item) != .picture {
            model.selectionSkin.paintHover(
                corners: model.doc.pictureCorners(of: item, planes: planes),
                in: &context, ui: ui, tint: model.selectionTint
            )
            return
        }
        withRotation(of: item, in: &context) { frame in
            model.selectionSkin.paintHover(
                item.outline(in: model.picture), in: &frame, ui: ui, tint: model.selectionTint
            )
        }
    }

    private func drawTransformGuides(in context: inout GraphicsContext) {
        let size = model.canvasSize
        if let running = model.modalTransform, let axis = running.axis, running.mode != .rotate {
            var line = Path()
            switch axis {
            case .x:
                line.move(to: CGPoint(x: -size.width, y: running.pivot.y))
                line.addLine(to: CGPoint(x: size.width * 2, y: running.pivot.y))
            case .y:
                line.move(to: CGPoint(x: running.pivot.x, y: -size.height))
                line.addLine(to: CGPoint(x: running.pivot.x, y: size.height * 2))
            }
            let tint: Color = axis == .x
                ? Color(red: 1, green: 0.27, blue: 0.33)
                : Color(red: 0.45, green: 0.85, blue: 0.2)
            context.stroke(line, with: .color(tint.opacity(0.9)), lineWidth: ui)
        }
        guard !model.snapGuides.isEmpty else { return }
        var guides = Path()
        for guide in model.snapGuides {
            switch guide.axis {
            case .x:
                guides.move(to: CGPoint(x: guide.at, y: guide.from))
                guides.addLine(to: CGPoint(x: guide.at, y: guide.to))
            case .y:
                guides.move(to: CGPoint(x: guide.from, y: guide.at))
                guides.addLine(to: CGPoint(x: guide.to, y: guide.at))
            }
        }
        context.stroke(guides, with: .color(Color(red: 1, green: 0.2, blue: 0.55)), lineWidth: ui)
    }

    static func grips(of item: Item, on projection: PlaneProjection, in picture: CGRect) -> [CGPoint] {
        let pivot = ToolPoint(item.center)
        let points = ResizeHandle.points(of: item.outline(in: picture)).map {
            projection.image(of: ToolGeometry.rotated(ToolPoint($0), around: pivot, degrees: -item.rotation).cg)
        }
        let shown = points.compactMap { $0 }
        return shown.count == points.count ? shown : []
    }

    // MARK: - Inline Text

    @ViewBuilder
    private var typing: some View {
        if let id = model.editingTextID, let item = model.items.first(where: { $0.id == id }) {
            let (box, scale, isProjected) = typingBox(of: item)
            let effZoom = zoom * scale
            let type = item.style.text
            InlineTextEditor(
                text: Binding(
                    get: { model.items.first { $0.id == id }?.text ?? "" },
                    set: { model.setText($0, for: id) }
                ),
                style: type,
                color: item.style.color.swiftUI,
                zoom: effZoom,
                wrapWidth: type.resizing == .autoWidth ? nil : box.width * effZoom,
                onEnd: { model.endTextEditing() }
            )
            .frame(width: max(box.width * effZoom + 2, 8), height: max(box.height * effZoom, 8))
            .rotationEffect(isProjected ? .zero : .degrees(-item.rotation))
            .offset(x: box.minX * effZoom, y: box.minY * effZoom)
        }
    }

    private func typingBox(of item: Item) -> (box: CGRect, scale: CGFloat, isProjected: Bool) {
        let box = item.frame
        guard case .plane(let projection) = model.doc.placement(of: item),
              let centre = projection.image(of: item.center) else { return (box, 1, false) }
        let scale = projection.scale(at: item.center)
        guard scale.isFinite, scale > 0 else { return (box, 1, false) }
        return (
            CGRect(
                x: centre.x / scale - box.width / 2, y: centre.y / scale - box.height / 2,
                width: box.width, height: box.height
            ),
            scale,
            true
        )
    }

    // MARK: - Image Crop Overlay

    private func drawCrop(in context: inout GraphicsContext) {
        guard let id = model.cropTarget,
              let item = model.items.first(where: { $0.id == id }),
              let key = item.imageID, let picture = model.images[key] else { return }
        let window = item.frame
        let source = ImageCrop.source(window: window, crop: item.imageCrop)
        let tint = model.selectionTint ?? model.selectionSkin.tint

        withRotation(of: item, in: &context) { ctx in
            var ring = Path(source)
            ring.addRect(window)
            var ghost = ctx
            ghost.clip(to: ring, style: FillStyle(eoFill: true))
            ghost.opacity = 0.32
            ghost.draw(Image(decorative: picture, scale: 1), in: source)
            ghost.fill(Path(source), with: .color(.black.opacity(0.35)))

            ctx.stroke(Path(source), with: .color(tint.opacity(0.5)), style: StrokeStyle(lineWidth: ui, dash: [3 * ui, 3 * ui]))
            ctx.stroke(Path(window), with: .color(tint), lineWidth: 1.5 * ui)

            var thirds = Path()
            for step in 1...2 {
                let x = window.minX + window.width * CGFloat(step) / 3
                let y = window.minY + window.height * CGFloat(step) / 3
                thirds.move(to: CGPoint(x: x, y: window.minY))
                thirds.addLine(to: CGPoint(x: x, y: window.maxY))
                thirds.move(to: CGPoint(x: window.minX, y: y))
                thirds.addLine(to: CGPoint(x: window.maxX, y: y))
            }
            ctx.stroke(thirds, with: .color(tint.opacity(0.45)), lineWidth: ui)

            let arm = min(18 * ui, min(window.width, window.height) / 3)
            var brackets = Path()
            for corner in ResizeHandle.points(of: window, cornersOnly: true) {
                let dx: CGFloat = corner.x == window.minX ? arm : -arm
                let dy: CGFloat = corner.y == window.minY ? arm : -arm
                brackets.move(to: CGPoint(x: corner.x + dx, y: corner.y))
                brackets.addLine(to: corner)
                brackets.addLine(to: CGPoint(x: corner.x, y: corner.y + dy))
            }
            ctx.stroke(brackets, with: .color(tint), style: StrokeStyle(lineWidth: 4 * ui, lineCap: .square, lineJoin: .miter))
            for edge in ResizeHandle.allCases where !edge.isCorner {
                let grip = edge.point(in: window)
                let horizontal = edge.unit.x == 0.5
                let length = min(20 * ui, (horizontal ? window.width : window.height) / 2)
                let bar = CGRect(
                    x: grip.x - (horizontal ? length : 4 * ui) / 2,
                    y: grip.y - (horizontal ? 4 * ui : length) / 2,
                    width: horizontal ? length : 4 * ui,
                    height: horizontal ? 4 * ui : length
                )
                ctx.fill(Path(bar), with: .color(tint))
            }
        }
    }

    // MARK: - Perspective Overlay

    private func drawPerspective(in context: inout GraphicsContext) {
        if let (id, _) = model.drawingPlane, let item = model.doc.item(id), !item.style.hasStroke,
           let plane = item.perspectivePlane(in: model.picture) {
            var grid = Path()
            for (from, to) in Perspective.gridLines(
                plane, cellsInside: PerspectiveGrid.clamped(item.style.gridCells),
                extend: PerspectiveGrid.extraCells, clip: model.picture
            ) {
                grid.move(to: from)
                grid.addLine(to: to)
            }
            grid.addLines(plane.corners)
            grid.closeSubpath()
            context.stroke(grid, with: .color(item.style.color.swiftUI.opacity(0.35)), lineWidth: ui)
        }

        if model.active == .perspective {
            let style = model.activeStyle
            let tints = Painter.perspectiveTints(style.color)
            let width = max(style.width, 1.5 * ui)
            let first = model.perspectiveLineNumber - model.perspectivePoints.count / 2 - 1
            let points = model.perspectivePoints
            let ends = points.count.isMultiple(of: 2) ? points : points + (model.perspectiveCursor.map { [$0] } ?? [])
            for start in stride(from: 0, to: ends.count - 1, by: 2) {
                var line = Path()
                line.move(to: ends[start])
                line.addLine(to: ends[start + 1])
                let tint = PerspectiveLines.direction(ofSegment: first + start / 2) == .first ? tints.first : tints.second
                context.stroke(line, with: .color(.black.opacity(0.45)), style: StrokeStyle(
                    lineWidth: width + max(ui, width * 0.8), lineCap: .round
                ))
                context.stroke(line, with: .color(tint.swiftUI), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            for (index, point) in points.enumerated() {
                let tint = PerspectiveLines.direction(ofSegment: first + index / 2) == .first ? tints.first : tints.second
                drawHandleDot(at: point, stroke: tint.swiftUI, in: &context)
            }
        }

        guard model.selection.count == 1, let item = model.selectedItem, item.tool == .perspective else { return }
        let tints = Painter.perspectiveTints(item.style.color)
        for (index, point) in item.points.enumerated() {
            let tint = PerspectiveLines.direction(ofSegment: index / 2) == .first ? tints.first : tints.second
            drawHandleDot(at: point, stroke: tint.swiftUI, in: &context)
        }
    }

    private func drawHandleDot(at point: CGPoint, stroke: Color, in context: inout GraphicsContext) {
        let mark = dot(at: point, radius: 4.5 * ui)
        context.fill(mark, with: .color(.white))
        context.stroke(mark, with: .color(stroke), lineWidth: 2 * ui)
    }

    // MARK: - Pen Overlay

    private func drawPen(in context: inout GraphicsContext, planes: PlaneIndex) {
        guard model.active == .path else { return }
        let accent = Token.Palette.annotateAccent

        if let draft = model.pathDraft, let first = draft.nodes.first {
            let plane = model.pathPlane
            let projection = plane.flatMap { planes.projection(onPlane: $0) }
            var preview = model.newMark(.path, at: first.point.cg, on: plane).style
            preview.fill.isEnabled = draft.isClosed && preview.fill.isEnabled
            renderer(effects: [:], planes: planes).paint(ShapePath.bezier(draft), style: preview, openEnds: nil, on: projection, in: &context)

            let cursor = model.pathCursor.flatMap { model.drawingPoint($0, on: plane) }
            if !draft.isClosed, let last = draft.nodes.last, let cursor, model.activePathDrag == nil {
                let aim = modifiers.contains(.shift)
                    ? ToolGeometry.snappedTo45(from: last.point, to: ToolPoint(cursor)).cg
                    : cursor
                if let projection {
                    if let from = projection.image(of: last.point.cg), let to = projection.image(of: aim) {
                        var band = Path()
                        band.move(to: from)
                        band.addLine(to: to)
                        context.stroke(band, with: .color(accent.opacity(0.65)), style: StrokeStyle(lineWidth: ui, dash: [4 * ui, 3 * ui]))
                    }
                } else {
                    context.stroke(
                        ShapePath.bezierPreview(from: last, to: aim),
                        with: .color(accent.opacity(0.65)),
                        style: StrokeStyle(lineWidth: ui, dash: [4 * ui, 3 * ui])
                    )
                }
            }
            let closable = cursor.map {
                PathTool.closes(draft, at: ToolPoint($0), radius: model.pathGrab(on: plane, at: $0))
            } ?? false
            let activeIndex = model.activePathDrag?.index ?? draft.nodes.indices.last
            drawNodes(
                projection.map { Self.shown(draft, through: $0) } ?? draft,
                exposed: activeIndex.map { [$0] } ?? [], closable: closable, in: &context
            )
            return
        }

        guard let item = model.editablePath, let shape = item.pathShape else { return }
        if case .plane(let projection) = planes.placement(of: item) {
            drawNodes(
                Self.shown(shape, through: projection.turned(item)),
                exposed: model.exposedHandles(of: shape), closable: false, in: &context
            )
        } else {
            withRotation(of: item, in: &context) { frame in
                drawNodes(shape, exposed: model.exposedHandles(of: shape), closable: false, in: &frame)
            }
        }
    }

    static func shown(_ shape: PathShape, through projection: PlaneProjection) -> PathShape {
        let map = { (p: ToolPoint) in projection.image(of: p.cg).map(ToolPoint.init) ?? p }
        return PathShape(
            nodes: shape.nodes.map { PathNode(point: map($0.point), inHandle: map($0.inHandle), outHandle: map($0.outHandle)) },
            isClosed: shape.isClosed
        )
    }

    private func drawNodes(_ shape: PathShape, exposed: Set<Int>, closable: Bool, in context: inout GraphicsContext) {
        let accent = Token.Palette.annotateAccent
        for index in shape.nodes.indices {
            let node = shape.nodes[index]
            if exposed.contains(index), !node.isCorner {
                for handle in [node.inHandle.cg, node.outHandle.cg] {
                    var stem = Path()
                    stem.move(to: node.point.cg)
                    stem.addLine(to: handle)
                    context.stroke(stem, with: .color(accent.opacity(0.7)), lineWidth: ui)
                    context.fill(dot(at: handle, radius: 3.5 * ui), with: .color(accent))
                }
            }
            let isFirst = index == 0 && closable
            let size: CGFloat = (isFirst ? 5 : 3.5) * ui
            let mark = node.isCorner
                ? Path(CGRect(x: node.point.x - size, y: node.point.y - size, width: size * 2, height: size * 2))
                : dot(at: node.point.cg, radius: size)
            context.fill(mark, with: .color(isFirst ? accent : .white))
            context.stroke(mark, with: .color(accent), lineWidth: 1.5 * ui)
        }
    }

    private func dot(at point: CGPoint, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
    }

    // MARK: - Pointer & Pan Helpers

    private var modifiers: ToolModifiers { ToolModifiers(NSEvent.modifierFlags) }

    private func canvas(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x / zoom, y: point.y / zoom)
    }

    private func handlePan(_ value: DragGesture.Value, ended: Bool = false) -> Bool {
        if ended {
            guard panBaseline != nil else { return false }
            panBaseline = nil
            return true
        }
        guard model.isSpacePanning || panBaseline != nil else { return false }
        let baseline = panBaseline ?? model.viewport.pan
        panBaseline = baseline
        model.viewport.pan = CGSize(
            width: baseline.width + value.translation.width,
            height: baseline.height + value.translation.height
        )
        return true
    }

    private func updateCursor(at point: CGPoint) {
        guard !model.isDragging else { return }
        let turns = model.active == .select && model.rotationGrip(at: point) != nil
        setCursor(turns ? Cursors.rotate : .arrow)
    }

    private func setCursor(_ cursor: NSCursor) {
        guard cursor !== hoverCursor else { return }
        hoverCursor = cursor
        cursor.set()
    }
}
