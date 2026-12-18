import AnnotationCore
import AnnotationTools
import AnnotationUI
import CoreGraphics
import Foundation

/// Every pointer-driven gesture in flight, owned by `CanvasModel` as a single source of truth.
///
/// Keeping active drags here instead of in SwiftUI `@State` guarantees that undo, redo, document
/// switches, and tool changes can never leave stale drag baselines or marquees behind, and lets
/// every drag flow be tested without a window.
enum ActiveGesture {
    case none
    case pan(baseline: CGSize)
    case draw(start: CGPoint)
    case marquee(start: CGPoint, rect: CGRect, base: Set<Item.ID>)
    case move(baseline: [Item], origin: CGPoint, duplicate: CanvasModel.DuplicateDrag?)
    case resize(ResizeDrag, baseline: [Item])
    case rotate(RotateDrag, baseline: [Item])
    case crop(CropDrag, baseline: [Item])
    case erase(swept: Set<Item.ID>)
    case path(PathDrag, baseline: [Item]?)
    case perspectiveHandle(PerspectiveHandleDrag)
}

struct ResizeDrag {
    let id: Item.ID
    let handle: ResizeHandle
    let box: CGRect
    let pad: CGFloat
    let center: CGPoint
    let rotation: Double
    let locksAspect: Bool
}

struct RotateDrag {
    let id: Item.ID
    let center: CGPoint
    let baseline: Double
    let startAngle: Double
}

struct CropDrag {
    let id: Item.ID
    let handle: ResizeHandle?
    let window: CGRect
    let source: CGRect
    let origin: CGPoint
    let center: CGPoint
    let rotation: Double
}

struct PathDrag {
    enum Target: Equatable {
        case draft
        case item(Item.ID)
    }

    enum Kind: Equatable {
        case handle(PathHandle)
        case anchor
    }

    var target: Target
    var index: Int
    var kind: Kind
    var pivot: CGPoint = .zero
    var rotation: Double = 0
    var plane: Item.ID?
    var closes = false
}

extension CanvasModel {
    static let freehandTools: Set<ToolID> = [.pen, .marker]
    static let placementTools: Set<ToolID> = [.text, .stickyNote, .badge]

    var isDragging: Bool {
        if case .none = gesture { return false }
        return true
    }

    var marqueeRect: CGRect? {
        if case .marquee(_, let rect, _) = gesture { return rect }
        return nil
    }

    var erasedIDs: Set<Item.ID> {
        if case .erase(let swept) = gesture { return swept }
        return []
    }

    var activePathDrag: PathDrag? {
        if case .path(let drag, _) = gesture { return drag }
        return nil
    }

    var uiScale: CGFloat { 1 / viewport.zoom }
    var grabTolerance: CGFloat { Item.grabMargin * uiScale }
    var pathGrabRadius: Double { PathTool.grabRadius * uiScale }
    var handleRadius: CGFloat { 9 * uiScale }

    /// Clears every transient drag, modal transform, snap guide, and unfinished perspective draft.
    func cancelTransientState() {
        gesture = .none
        draft = nil
        pathFocus = nil
        modalTransform = nil
        snapGuides = []
        dropPerspectiveDraft()
        perspectiveHandleDrag = nil
    }

    // MARK: - Pointer gestures

    func beginPointerDrag(at point: CGPoint, modifiers: ToolModifiers) {
        endTextEditing()
        switch active {
        case .select:
            if cropTarget != nil {
                if let crop = cropGrip(at: point) {
                    gesture = .crop(crop, baseline: items)
                    return
                }
                endCrop()
            }
            if beginPerspectiveHandleDrag(at: point, radius: handleRadius) {
                if let drag = perspectiveHandleDrag { gesture = .perspectiveHandle(drag) }
                return
            }
            if let grip = resizeGrip(at: point) {
                gesture = .resize(grip, baseline: items)
                return
            }
            if let turn = rotationGrip(at: point) {
                gesture = .rotate(turn, baseline: items)
                return
            }
            let hit = doc.hitTest(point, tolerance: grabTolerance)
            let additive = modifiers.contains(.shift)
            guard let hit else {
                if !additive { selection.removeAll() }
                gesture = .marquee(start: point, rect: CGRect(origin: point, size: .zero), base: selection)
                return
            }
            select(hit, additive: additive)
            let dup = modifiers.contains(.option) ? beginDuplicateDrag() : nil
            gesture = .move(baseline: items, origin: point, duplicate: dup)

        case .perspective:
            if beginPerspectiveHandleDrag(at: point, radius: handleRadius),
               let drag = perspectiveHandleDrag {
                gesture = .perspectiveHandle(drag)
            } else {
                gesture = .draw(start: point)
            }

        case .eraser:
            gesture = .erase(swept: [])
            sweepErase(at: point)

        case .path:
            beginPathGesture(at: point, modifiers: modifiers)

        case _ where Self.placementTools.contains(active):
            gesture = .draw(start: point)

        default:
            guard var fresh = newMark(at: point) else {
                gesture = .none
                return
            }
            if !Self.freehandTools.contains(active) { fresh.points = [fresh.start, fresh.start] }
            draft = fresh
            gesture = .draw(start: point)
        }
    }

    func updatePointerDrag(start: CGPoint, current: CGPoint, modifiers: ToolModifiers) {
        switch gesture {
        case .none, .pan:
            break
        case .perspectiveHandle:
            dragPerspectiveHandle(to: current)
        case .crop(let drag, let baseline):
            applyCropDrag(drag, baseline: baseline, to: current)
        case .resize(let drag, let baseline):
            applyResizeDrag(drag, baseline: baseline, to: current, modifiers: modifiers)
        case .rotate(let drag, let baseline):
            applyRotateDrag(drag, baseline: baseline, to: current, modifiers: modifiers)
        case .marquee(let origin, _, let base):
            let rect = ToolGeometry.rectangle(from: ToolPoint(origin), to: ToolPoint(current)).cg
            gesture = .marquee(start: origin, rect: rect, base: base)
            selection = base.union(doc.gathered(by: rect))
        case .move(let baseline, let origin, _):
            guard !selection.isEmpty else { return }
            let destination = modifiers.contains(.shift)
                ? ToolGeometry.axisLocked(from: ToolPoint(origin), to: ToolPoint(current)).cg
                : current
            let raw = CGSize(width: destination.x - origin.x, height: destination.y - origin.y)
            let axes: Set<Snapping.Axis> = modifiers.contains(.shift)
                ? Set([raw.width != 0 ? .x : nil, raw.height != 0 ? .y : nil].compactMap { $0 })
                : [.x, .y]
            let offset = snappedOffset(
                raw, moving: selection, in: baseline, axes: axes, snaps: !modifiers.contains(.command)
            )
            items = doc.replacingItems(baseline).moving(selection, by: offset).items
        case .erase:
            sweepErase(at: current)
        case .path(let drag, _):
            applyPathDrag(drag, to: current, modifiers: modifiers)
        case .draw(let origin):
            if active == .perspective {
                perspectiveCursor = current
            } else if Self.freehandTools.contains(active) {
                if let currentDraft = draft, let point = drawingPoint(current, on: currentDraft.plane) {
                    if modifiers.contains(.shift) {
                        // ⇧ rules a straight run from where the hand was when it went down, at the
                        // angles the line tools snap to. What was drawn before it stays.
                        let kept = straightFrom ?? currentDraft.points.count
                        straightFrom = kept
                        let anchor = currentDraft.points[kept - 1]
                        let end = ToolGeometry.snappedTo45(from: ToolPoint(anchor), to: ToolPoint(point)).cg
                        draft?.points = Array(currentDraft.points.prefix(kept)) + [end]
                    } else {
                        straightFrom = nil
                        draft?.points.append(point)
                    }
                }
            } else if !Self.placementTools.contains(active) {
                if let points = draftCorners(from: origin, to: current, modifiers: modifiers) {
                    draft?.points = points
                }
            }
        }
    }

    func endPointerDrag(start: CGPoint, current: CGPoint, modifiers: ToolModifiers) {
        let finished = gesture
        gesture = .none
        snapGuides = []

        switch finished {
        case .none, .pan:
            break
        case .perspectiveHandle:
            let moved = endPerspectiveHandleDrag()
            if active == .perspective, !moved { placePerspectivePoint(at: start) }
        case .marquee:
            let count = selection.count
            status = count == 0 ? "Nothing selected" : "\(count) item\(count == 1 ? "" : "s") selected"
        case .move(let baseline, _, let duplicate):
            if let duplicate {
                endDuplicateDrag(duplicate)
            } else {
                commitDrag(from: baseline)
            }
        case .resize(_, let baseline), .rotate(_, let baseline), .crop(_, let baseline):
            commitDrag(from: baseline)
        case .erase(let swept):
            guard !swept.isEmpty else { return }
            replaceItems(doc.removing(swept).items)
            status = "Erased \(swept.count) item\(swept.count == 1 ? "" : "s")"
        case .path(let drag, let baseline):
            switch drag.target {
            case .draft:
                if drag.closes { finishPath() }
            case .item:
                if let baseline {
                    commitDrag(from: baseline)
                    status = "Path edited"
                }
            }
        case .draw(let origin):
            straightFrom = nil
            finishDrawGesture(start: origin, current: current, modifiers: modifiers)
        }
    }

    private func finishDrawGesture(start: CGPoint, current: CGPoint, modifiers: ToolModifiers) {
        switch active {
        case .perspective:
            placePerspectivePoint(at: start)
        case .crop:
            let rect = ToolGeometry.rectangle(from: ToolPoint(start), to: ToolPoint(current)).cg
            draft = nil
            if rect.width > 8, rect.height > 8 {
                setCrop(rect)
                status = "Cropped to \(Int(rect.width))×\(Int(rect.height))"
            }
            arm(.select)
        case _ where Self.placementTools.contains(active):
            if active == .text,
               let words = doc.hitTest(current, tolerance: grabTolerance, where: { $0.tool == .text }) {
                beginTextEditing(words.id)
                return
            }
            guard var item = newMark(at: current) else { return }
            item.number = nextBadgeNumber
            item.text = active == .stickyNote ? "Sticky note" : ""
            if active == .text {
                let size = TextLayout.measure(item.text, style: item.style.text, maxWidth: nil)
                item.points = [item.start, CGPoint(x: item.start.x + size.width, y: item.start.y + size.height)]
            }
            commit(item)
            if active == .text || item.tool == .text {
                beginTextEditing(item.id, checkpointFirst: false)
            } else {
                status = "Placed \(activeDescriptor.name)"
            }
        default:
            guard var built = draft else { return }
            if !Self.freehandTools.contains(active),
               let points = draftCorners(from: start, to: current, modifiers: modifiers) {
                built.points = points
            }
            draft = nil
            commitDrawn(built)
        }
    }

    // MARK: - Double-click entry

    func enterItem(at point: CGPoint) {
        guard active == .select else { return }
        if let words = doc.hitTest(point, tolerance: grabTolerance, where: { $0.tool == .text }) {
            beginTextEditing(words.id)
            return
        }
        if cropTarget == nil,
           let picture = doc.hitTest(point, tolerance: grabTolerance, where: { $0.tool == .image }) {
            beginCrop(picture.id)
            return
        }
        guard pathDraft == nil,
              let item = doc.hitTest(point, tolerance: grabTolerance, where: { $0.tool == .path })
        else { return }
        selection = [item.id]
        arm(.path)
        pathFocus = itemLocalPoint(point, of: item).flatMap { spot in
            item.pathShape.flatMap {
                PathTool.node(in: $0, at: ToolPoint(spot), radius: pathGrab(on: shownPlane(of: item), at: spot))
            }
        }
        status = "Editing path · drag anchors and handles, ⎋ to leave"
    }

    // MARK: - Geometry helpers

    private func draftCorners(from start: CGPoint, to current: CGPoint, modifiers: ToolModifiers) -> [CGPoint]? {
        guard let currentDraft = draft,
              let from = drawingPoint(start, on: currentDraft.plane),
              let to = drawingPoint(current, on: currentDraft.plane) else { return nil }
        return constrainedCorners(from: from, to: to, modifiers: modifiers)
    }

    private func constrainedCorners(from start: CGPoint, to current: CGPoint, modifiers: ToolModifiers) -> [CGPoint] {
        let isLinear = [ToolID.line, .arrow, .connector].contains(active)
        let end: CGPoint
        if modifiers.contains(.shift) {
            if isLinear {
                end = ToolGeometry.snappedTo45(from: ToolPoint(start), to: ToolPoint(current)).cg
            } else {
                let square = ToolGeometry.squared(from: ToolPoint(start), to: ToolPoint(current)).cg
                end = CGPoint(
                    x: current.x < start.x ? square.minX : square.maxX,
                    y: current.y < start.y ? square.minY : square.maxY
                )
            }
        } else {
            end = current
        }
        guard modifiers.contains(.option), !isLinear else { return [start, end] }
        let box = ToolGeometry.centered(from: ToolPoint(start), to: ToolPoint(end)).cg
        return [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY)]
    }

    private func itemSpace(_ point: CGPoint, of item: Item) -> (point: CGPoint, unit: CGFloat)? {
        switch doc.placement(of: item) {
        case .picture: return (point, 1)
        case .unavailable: return nil
        case .plane(let projection):
            guard let local = projection.local(of: point) else { return nil }
            let scale = projection.scale(at: local)
            return scale.isFinite && scale > 0 ? (local, 1 / scale) : nil
        }
    }

    func shownPlane(of item: Item) -> Item.ID? {
        if case .plane = doc.placement(of: item) { return item.plane }
        return nil
    }

    func pathGrab(on plane: Item.ID?, at point: CGPoint) -> Double {
        guard let plane, let projection = doc.projection(onPlane: plane) else { return pathGrabRadius }
        let scale = projection.scale(at: point)
        return scale.isFinite && scale > 0 ? pathGrabRadius / scale : pathGrabRadius
    }

    private func itemLocalPoint(_ point: CGPoint, of item: Item) -> CGPoint? {
        localPoint(point, pivot: item.center, rotation: item.rotation, plane: shownPlane(of: item))
    }

    private func localPoint(_ point: CGPoint, pivot: CGPoint, rotation: Double, plane: Item.ID?) -> CGPoint? {
        guard let spot = drawingPoint(point, on: plane) else { return nil }
        guard rotation != 0 else { return spot }
        return ToolGeometry.rotated(ToolPoint(spot), around: ToolPoint(pivot), degrees: rotation).cg
    }

    // MARK: - Resize, rotate, crop, erase

    private func resizeGrip(at point: CGPoint) -> ResizeDrag? {
        guard selection.count == 1, let item = selectedItem,
              item.points.count > 1, item.tool != .perspective,
              let (spot, unit) = itemSpace(point, of: item) else { return nil }
        let box = item.outline(in: picture)
        let local = ToolGeometry.rotated(ToolPoint(spot), around: ToolPoint(item.center), degrees: item.rotation).cg
        guard let handle = ResizeHandle.nearest(to: local, in: box, within: 9 * uiScale * unit) else { return nil }
        return ResizeDrag(
            id: item.id, handle: handle, box: box,
            pad: (box.width - item.frame.width) / 2,
            center: item.center, rotation: item.rotation, locksAspect: item.isAspectLocked
        )
    }

    private func applyResizeDrag(_ drag: ResizeDrag, baseline: [Item], to point: CGPoint, modifiers: ToolModifiers) {
        guard let source = baseline.first(where: { $0.id == drag.id }),
              let (spot, _) = itemSpace(point, of: source) else { return }
        let local = ToolGeometry.rotated(ToolPoint(spot), around: ToolPoint(drag.center), degrees: drag.rotation).cg
        let box = drag.handle.resizing(
            drag.box, to: local,
            uniform: drag.locksAspect != modifiers.contains(.shift),
            fromCenter: modifiers.contains(.option)
        )
        var next = source
        next.frame = CGRect(
            x: box.minX + drag.pad, y: box.minY + drag.pad,
            width: max(1, box.width - 2 * drag.pad), height: max(1, box.height - 2 * drag.pad)
        )
        if drag.rotation != 0 {
            let turned = ToolGeometry.rotated(ToolPoint(next.center), around: ToolPoint(drag.center), degrees: -drag.rotation).cg
            next = next.moved(by: CGSize(width: turned.x - next.center.x, height: turned.y - next.center.y))
        }
        items = baseline.map { $0.id == drag.id ? next : $0 }
        status = "\(Int(next.frame.width.rounded())) × \(Int(next.frame.height.rounded()))"
    }

    func rotationGrip(at point: CGPoint) -> RotateDrag? {
        guard selection.count == 1, let item = selectedItem,
              item.points.count > 1, item.tool != .perspective,
              let (spot, unit) = itemSpace(point, of: item) else { return nil }
        let box = item.outline(in: picture)
        let local = ToolGeometry.rotated(ToolPoint(spot), around: ToolPoint(item.center), degrees: item.rotation).cg
        guard !box.insetBy(dx: -12 * uiScale * unit, dy: -12 * uiScale * unit).contains(local) else { return nil }
        let nearCorner = ResizeHandle.points(of: box, cornersOnly: true).contains {
            hypot($0.x - local.x, $0.y - local.y) <= 40 * uiScale * unit
        }
        guard nearCorner else { return nil }
        return RotateDrag(
            id: item.id, center: item.center, baseline: item.rotation,
            startAngle: atan2(spot.y - item.center.y, spot.x - item.center.x) * 180 / .pi
        )
    }

    private func applyRotateDrag(_ drag: RotateDrag, baseline: [Item], to point: CGPoint, modifiers: ToolModifiers) {
        guard let source = baseline.first(where: { $0.id == drag.id }),
              let (spot, _) = itemSpace(point, of: source) else { return }
        let swept = atan2(spot.y - drag.center.y, spot.x - drag.center.x) * 180 / .pi - drag.startAngle
        var degrees = drag.baseline - swept
        if modifiers.contains(.shift) { degrees = (degrees / 15).rounded() * 15 }
        var next = source
        next.rotation = ToolGeometry.normalizedRotation(degrees)
        items = baseline.map { $0.id == drag.id ? next : $0 }
        status = "\(Int(next.rotation.rounded()))°"
    }

    private func cropGrip(at point: CGPoint) -> CropDrag? {
        guard let id = cropTarget, let item = items.first(where: { $0.id == id }) else { return nil }
        let window = item.frame
        let source = ImageCrop.source(window: window, crop: item.imageCrop)
        let local = ToolGeometry.rotated(ToolPoint(point), around: ToolPoint(item.center), degrees: item.rotation).cg
        let make = { (handle: ResizeHandle?) in
            CropDrag(
                id: item.id, handle: handle, window: window, source: source,
                origin: local, center: item.center, rotation: item.rotation
            )
        }
        if let handle = ResizeHandle.nearest(to: local, in: window, within: 10 * uiScale) { return make(handle) }
        return source.contains(local) ? make(nil) : nil
    }

    private func applyCropDrag(_ drag: CropDrag, baseline: [Item], to point: CGPoint) {
        guard let source = baseline.first(where: { $0.id == drag.id }) else { return }
        let local = ToolGeometry.rotated(ToolPoint(point), around: ToolPoint(drag.center), degrees: drag.rotation).cg
        var next = source
        if let handle = drag.handle {
            let window = ImageCrop.clamped(window: handle.resizing(drag.window, to: local), to: drag.source)
            next.frame = window
            next.imageCrop = ImageCrop.crop(window: window, source: drag.source)
            if drag.rotation != 0 {
                let turned = ToolGeometry.rotated(ToolPoint(next.center), around: ToolPoint(drag.center), degrees: -drag.rotation).cg
                next = next.moved(by: CGSize(width: turned.x - next.center.x, height: turned.y - next.center.y))
            }
            status = "Crop \(Int(window.width.rounded())) × \(Int(window.height.rounded()))"
        } else {
            let slid = ImageCrop.slid(
                source: drag.source,
                by: CGSize(width: local.x - drag.origin.x, height: local.y - drag.origin.y),
                in: drag.window
            )
            next.imageCrop = ImageCrop.crop(window: drag.window, source: slid)
            status = "Reframing"
        }
        items = baseline.map { $0.id == drag.id ? next : $0 }
    }

    private func sweepErase(at point: CGPoint) {
        let planes = doc.planes
        let hit = items.filter { doc.contains($0, point, tolerance: grabTolerance, planes: planes) }.map(\.id)
        guard !hit.isEmpty, case .erase(var swept) = gesture else { return }
        swept.formUnion(hit)
        gesture = .erase(swept: swept)
    }

    // MARK: - Bezier path gestures

    var editablePath: Item? {
        guard pathDraft == nil, let item = selectedItem, item.tool == .path else { return nil }
        return item
    }

    func exposedHandles(of shape: PathShape) -> Set<Int> {
        guard let focus = pathFocus, shape.nodes.indices.contains(focus) else { return [] }
        return [focus]
    }

    private func beginPathGesture(at point: CGPoint, modifiers: ToolModifiers) {
        if let item = editablePath, let shape = item.pathShape, let spot = itemLocalPoint(point, of: item) {
            let target = ToolPoint(spot)
            let grab = pathGrab(on: shownPlane(of: item), at: spot)
            if let hit = PathTool.handle(in: shape, at: target, exposed: exposedHandles(of: shape), radius: grab) {
                gesture = .path(PathDrag(
                    target: .item(item.id), index: hit.index, kind: .handle(hit.side),
                    pivot: item.center, rotation: item.rotation, plane: shownPlane(of: item)
                ), baseline: items)
                return
            }
            if let index = PathTool.node(in: shape, at: target, radius: grab) {
                pathFocus = index
                if modifiers.contains(.option) {
                    applyTransform { $0.pathShape = PathTool.togglingSmooth(shape, at: index) }
                    status = shape.nodes[index].isCorner ? "Anchor smoothed" : "Anchor cornered"
                    return
                }
                gesture = .path(PathDrag(
                    target: .item(item.id), index: index,
                    kind: modifiers.contains(.command) ? .handle(.out) : .anchor,
                    pivot: item.center, rotation: item.rotation, plane: shownPlane(of: item)
                ), baseline: items)
                return
            }
        }

        let plane = pathDraft == nil ? drawingPlane?.id : pathPlane
        guard let spot = drawingPoint(point, on: plane) else { return }
        let target = ToolPoint(spot)
        let grab = pathGrab(on: plane, at: spot)
        guard let draft = pathDraft else {
            selection.removeAll()
            pathFocus = nil
            pathPlane = plane
            pathDraft = PathShape(nodes: [PathNode(corner: target)])
            gesture = .path(PathDrag(target: .draft, index: 0, kind: .handle(.out), plane: plane), baseline: nil)
            status = "Path · click to add anchors, drag to curve"
            return
        }
        if PathTool.closes(draft, at: target, radius: grab) {
            pathDraft = PathTool.closing(draft)
            gesture = .path(PathDrag(target: .draft, index: 0, kind: .handle(.out), plane: plane, closes: true), baseline: nil)
            return
        }
        if PathTool.ends(draft, at: target, radius: grab) {
            finishPath()
            return
        }
        let next = PathTool.appending(draft, at: target, snapped: modifiers.contains(.shift))
        pathDraft = next
        gesture = .path(PathDrag(target: .draft, index: next.nodes.count - 1, kind: .handle(.out), plane: plane), baseline: nil)
        status = "Path · \(next.nodes.count) anchors · ⏎ to finish, click first to close"
    }

    private func applyPathDrag(_ drag: PathDrag, to point: CGPoint, modifiers: ToolModifiers) {
        let mirrored = !modifiers.contains(.option)
        guard let spot = localPoint(point, pivot: drag.pivot, rotation: drag.rotation, plane: drag.plane) else { return }
        let target = ToolPoint(spot)
        func edited(_ shape: PathShape) -> PathShape {
            switch drag.kind {
            case .handle(let side):
                PathTool.draggingHandle(shape, of: drag.index, side: side, to: target, mirrored: mirrored)
            case .anchor:
                PathTool.movingNode(shape, at: drag.index, to: target)
            }
        }
        switch drag.target {
        case .draft:
            if let draft = pathDraft { pathDraft = edited(draft) }
        case .item(let id):
            guard let index = items.firstIndex(where: { $0.id == id }),
                  let shape = items[index].pathShape else { return }
            var item = items[index]
            let pivot = item.center
            item.pathShape = edited(shape)
            item.pinPivot(pivot)
            items[index] = item
        }
    }
}
