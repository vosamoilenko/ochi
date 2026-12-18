import AnnotationCore
import AnnotationTools
import CoreGraphics
import Foundation

/// What a modal transform does to the selection: Blender's G, S and R.
public enum TransformMode: String, Sendable {
    case move
    case scale
    case rotate

    var title: String {
        switch self {
        case .move: "Move"
        case .scale: "Scale"
        case .rotate: "Rotate"
        }
    }
}

/// A transform in flight. It follows the pointer with no button held, from where the pointer was
/// when the key was pressed, until a click or ⏎ keeps it or ⎋ or a right click puts it back.
///
/// The items are rewritten on every pointer move from `before`, never from the last frame, so a
/// pointer that wanders and comes back lands exactly where it started — the same rule the resize
/// and turn drags follow.
struct ModalTransform: Equatable {
    var mode: TransformMode
    /// The screen axis the change is held to. `nil` is free.
    var axis: Snapping.Axis?
    /// Every item as it stood when the key was pressed: what ⎋ puts back and what the one undo
    /// step is recorded against.
    let before: [Item]
    let ids: Set<Item.ID>
    /// The middle of the selection as it stood: what scale and rotate work about.
    let pivot: CGPoint
    /// Where the pointer was when the key was pressed. `nil` until the first pointer report when
    /// the key was pressed with the pointer off the canvas.
    var from: CGPoint?
    var to: CGPoint?
    /// ⇧ is held: a turn snaps to `TransformMath.rotationStep`.
    var snapsAngle = false
    /// ⌘ is not held: a move snaps to centre lines.
    var snaps = true
    /// What the pointer readout says.
    var readout = ""
}

/// The transform maths, as pure functions of the items as they stood, the mode, the axis lock and
/// the two pointer positions.
enum TransformMath {
    /// What ⇧ snaps a turn to, in degrees.
    static let rotationStep: Double = 15

    /// One step of a transform, measured.
    enum Change: Equatable {
        case move(CGSize)
        case scale(x: CGFloat, y: CGFloat)
        /// Degrees as the screen turns: clockwise on a y-down canvas.
        case rotate(Double)
    }

    /// The box an item covers on screen: turned, and projected when it lies on a plane. `nil` while
    /// its plane does not solve.
    static func box(of item: Item, in picture: CGRect, planes: PlaneIndex = .none) -> CGRect? {
        switch planes.placement(of: item) {
        case .picture:
            return item.visualBounds(in: picture)
        case .unavailable:
            return nil
        case .plane(let projection):
            let corners = projection.polygon(item.turnedCorners(in: picture))
            guard !corners.isEmpty else { return nil }
            return corners.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        }
    }

    /// The box the items cover on screen.
    static func bounds(of items: [Item], in picture: CGRect, planes: PlaneIndex = .none) -> CGRect? {
        let boxes = items.compactMap { box(of: $0, in: picture, planes: planes) }
        guard let first = boxes.first else { return nil }
        return boxes.dropFirst().reduce(first) { $0.union($1) }
    }

    static func pivot(of items: [Item], in picture: CGRect, planes: PlaneIndex = .none) -> CGPoint? {
        bounds(of: items, in: picture, planes: planes).map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    /// The change the pointer's travel from `from` to `to` asks for.
    ///
    /// - Move: the pointer's travel, with the other axis zeroed under a lock.
    /// - Scale: distance from the pivot now over distance then, on both axes or on the locked one.
    /// - Rotate: the change in the pointer's angle about the pivot. A lock does nothing to a turn.
    static func change(
        _ mode: TransformMode, axis: Snapping.Axis?, pivot: CGPoint,
        from: CGPoint, to: CGPoint, snapsAngle: Bool = false
    ) -> Change {
        switch mode {
        case .move:
            let dx = to.x - from.x
            let dy = to.y - from.y
            return .move(CGSize(width: axis == .y ? 0 : dx, height: axis == .x ? 0 : dy))
        case .scale:
            let start = hypot(from.x - pivot.x, from.y - pivot.y)
            let now = hypot(to.x - pivot.x, to.y - pivot.y)
            let factor = start > 0.0001 ? now / start : 1
            return .scale(x: axis == .y ? 1 : factor, y: axis == .x ? 1 : factor)
        case .rotate:
            let swept = angle(of: to, around: pivot) - angle(of: from, around: pivot)
            var degrees = ToolGeometry.normalizedRotation(swept)
            if snapsAngle { degrees = (degrees / rotationStep).rounded() * rotationStep }
            return .rotate(degrees)
        }
    }

    /// `items` with `change` applied to the ones named in `ids`, about `pivot`.
    ///
    /// A mark on a plane changes in the plane's space: a move slides its centre so it follows the
    /// pointer on screen, and a scale or a turn is about the pivot's point on the plane. A mark whose
    /// plane changes with it rides the plane and is not changed twice.
    static func applying(
        _ change: Change, to items: [Item], ids: Set<Item.ID>, pivot: CGPoint, planes: PlaneIndex = .none
    ) -> [Item] {
        items.map { item in
            guard ids.contains(item.id) else { return item }
            if let plane = item.plane, ids.contains(plane) { return item }
            var origin = pivot
            switch planes.placement(of: item) {
            case .picture: break
            case .unavailable: return item
            case .plane(let projection):
                if case .move(let offset) = change {
                    let c = item.center
                    guard let seen = projection.image(of: c),
                          let target = projection.local(of: CGPoint(x: seen.x + offset.width, y: seen.y + offset.height))
                    else { return item }
                    return item.moved(by: CGSize(width: target.x - c.x, height: target.y - c.y))
                }
                origin = projection.local(of: pivot) ?? item.center
            }
            switch change {
            case .move(let offset): return item.moved(by: offset)
            case .scale(let x, let y): return item.scaled(x: x, y: y, about: origin)
            case .rotate(let degrees): return item.rotated(byScreenDegrees: degrees, about: origin)
            }
        }
    }

    /// The whole step in one call: the items as they stood, the mode, the lock and the two
    /// pointer positions in; the items as they now stand out.
    static func transformed(
        _ items: [Item], ids: Set<Item.ID>, mode: TransformMode, axis: Snapping.Axis?,
        from: CGPoint, to: CGPoint, snapsAngle: Bool = false, in picture: CGRect
    ) -> [Item] {
        let planes = PlaneIndex(items, picture: picture)
        guard let pivot = pivot(of: items.filter { ids.contains($0.id) }, in: picture, planes: planes)
        else { return items }
        let step = change(mode, axis: axis, pivot: pivot, from: from, to: to, snapsAngle: snapsAngle)
        return applying(step, to: items, ids: ids, pivot: pivot, planes: planes)
    }

    /// The line beside the pointer, saying what is happening: "Move  X  Δ12, 0", "Scale  1.25×",
    /// "Rotate  30°". The angle is stated the way the panel states rotation — anticlockwise.
    static func readout(_ change: Change, axis: Snapping.Axis?) -> String {
        let lock = switch axis {
        case .x: "  X"
        case .y: "  Y"
        case nil: ""
        }
        switch change {
        case .move(let offset):
            return "Move\(lock)  Δ\(number(offset.width)), \(number(offset.height))"
        case .scale(let x, let y):
            let factor = axis == .y ? y : x
            return "Scale\(lock)  \(String(format: "%.2f", factor))×"
        case .rotate(let degrees):
            return "Rotate  \(number(-degrees))°"
        }
    }

    private static func number(_ value: CGFloat) -> String {
        let rounded = value.rounded()
        return rounded == 0 ? "0" : String(Int(rounded))
    }

    private static func angle(of point: CGPoint, around centre: CGPoint) -> Double {
        atan2(point.y - centre.y, point.x - centre.x) * 180 / .pi
    }
}

// MARK: - The model's side

extension CanvasModel {
    /// G, S or R with something gathered. With a transform already running the key switches it to
    /// the other mode, starting again from the items as they stood. `false` with nothing gathered,
    /// mid-draw, or in the middle of a crop or a path. A drawing tool in hand does not stop it: the
    /// shape it just drew is still gathered, and transforming it leaves the tool armed.
    @discardableResult
    func beginTransform(_ mode: TransformMode) -> Bool {
        if var running = modalTransform {
            running.mode = mode
            running.axis = nil
            modalTransform = running
            refreshTransform()
            return true
        }
        guard draft == nil, editingTextID == nil, cropTarget == nil, pathDraft == nil,
              perspectivePoints.isEmpty, perspectiveHandleDrag == nil,
              let pivot = TransformMath.pivot(of: selectedItems, in: picture, planes: doc.planes)
        else { return false }
        modalTransform = ModalTransform(
            mode: mode, before: items, ids: selection, pivot: pivot, from: pointer, to: pointer
        )
        refreshTransform()
        return true
    }

    /// X or Y while a transform runs: holds it to that axis, or frees it when that axis was the
    /// one already held.
    @discardableResult
    func toggleTransformAxis(_ axis: Snapping.Axis) -> Bool {
        guard var running = modalTransform else { return false }
        running.axis = running.axis == axis ? nil : axis
        modalTransform = running
        refreshTransform()
        return true
    }

    /// Where the pointer is, in artboard units, and which modifiers are down. Kept whether or not
    /// a transform runs, because the next G measures from here.
    func movePointer(to point: CGPoint, modifiers: ToolModifiers) {
        pointer = point
        guard var running = modalTransform else { return }
        if running.from == nil { running.from = point }
        running.to = point
        modalTransform = running
        setTransformModifiers(modifiers)
    }

    /// ⇧ or ⌘ pressed or let go without the pointer moving.
    func setTransformModifiers(_ modifiers: ToolModifiers) {
        guard var running = modalTransform else { return }
        running.snapsAngle = modifiers.contains(.shift)
        running.snaps = !modifiers.contains(.command)
        modalTransform = running
        refreshTransform()
    }

    /// A click or ⏎: what the transform did stays, as one undo step. A transform that changed
    /// nothing leaves no step.
    @discardableResult
    func confirmTransform() -> Bool {
        guard let running = modalTransform else { return false }
        modalTransform = nil
        snapGuides = []
        commitDrag(from: running.before)
        status = running.readout
        return true
    }

    /// ⎋ or a right click: every item goes back to exactly where it stood, with no undo step.
    @discardableResult
    func cancelTransform() -> Bool {
        guard let running = modalTransform else { return false }
        modalTransform = nil
        snapGuides = []
        items = running.before
        status = "\(running.mode.title) cancelled"
        return true
    }

    /// The items as the transform now has them. A move also snaps the selection's centre lines to
    /// the artboard's and the other items', only along the locked axis when there is one.
    private func refreshTransform() {
        guard var running = modalTransform else { return }
        let from = running.from ?? running.pivot
        var change = TransformMath.change(
            running.mode, axis: running.axis, pivot: running.pivot,
            from: from, to: running.to ?? from, snapsAngle: running.snapsAngle
        )
        snapGuides = []
        if case .move(let offset) = change {
            change = .move(snappedOffset(
                offset, moving: running.ids, in: running.before,
                axes: running.axis.map { [$0] } ?? [.x, .y], snaps: running.snaps
            ))
        }
        items = TransformMath.applying(
            change, to: running.before, ids: running.ids, pivot: running.pivot,
            planes: PlaneIndex(running.before, picture: picture)
        )
        running.readout = TransformMath.readout(change, axis: running.axis)
        modalTransform = running
        status = running.readout
    }
}
