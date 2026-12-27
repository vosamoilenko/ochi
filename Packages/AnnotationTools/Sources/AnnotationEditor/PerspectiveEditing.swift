import AnnotationCore
import AnnotationTools
import CoreGraphics
import Foundation

struct PerspectiveHandleDrag {
    let id: Item.ID
    let index: Int
    let before: [Item]
    let origin: CGPoint
    var pointer: CGPoint
}

extension CanvasModel {
    /// The three-line plane the next two clicks give its optional fourth line.
    var openPerspective: Item? {
        guard let id = perspectiveOpenID,
              let item = items.first(where: { $0.id == id }), item.perspectiveLines?.fourth == nil
        else { return nil }
        return item
    }

    var perspectiveHint: String? {
        if active == .perspective, perspectiveHandleDrag == nil {
            let next = nextPerspectivePoint
            guard perspectivePoints.isEmpty, let reason = selectedDegeneracy else { return next }
            return "\(reason) · \(next)"
        }
        let parts = [hiddenMarksWarning, selectedDegeneracy, drawingPlaneHint].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var drawingPlaneHint: String? {
        drawingPlane.map { "Drawing on \(planeName($0.id)) · Esc to draw flat" }
    }

    /// Marks on a plane that does not solve are neither drawn nor exported, so the hint says so for
    /// as long as it lasts, selected or not.
    private var hiddenMarksWarning: String? {
        let planes = doc.planes
        let hidden = items.filter { planes.placement(of: $0) == .unavailable }.count
        guard hidden > 0 else { return nil }
        let marks = hidden == 1 ? "1 mark is" : "\(hidden) marks are"
        return "\(marks) hidden: their plane does not solve, and export refuses it until it does"
    }

    /// The line the next click is part of, counted over the plane being placed.
    var perspectiveLineNumber: Int { (openPerspective == nil ? 0 : 3) + perspectivePoints.count / 2 + 1 }

    private var nextPerspectivePoint: String {
        let point = perspectivePoints.count.isMultiple(of: 2) ? "start point" : "end point"
        switch perspectiveLineNumber {
        case 1, 2: return "Line \(perspectiveLineNumber), \(point)"
        case 3: return "Line 3: other direction, \(point)"
        default: return "Line 4: other direction, \(point) · optional, Return finishes"
        }
    }

    private var selectedDegeneracy: String? {
        guard selection.count == 1,
              case .failure(let degeneracy)? = selectedItem?.perspectiveSolution(in: picture)
        else { return nil }
        return degeneracy.reason
    }

    /// One click, one point. Every second point ends a line; the third line makes the plane, and a
    /// fourth adds to it.
    func placePerspectivePoint(at point: CGPoint) {
        if let start = perspectivePoints.last, !perspectivePoints.count.isMultiple(of: 2),
           hypot(point.x - start.x, point.y - start.y) < Self.drawThreshold / viewport.zoom {
            return
        }
        if perspectivePoints.isEmpty, openPerspective == nil {
            perspectiveOpenID = nil
            selection.removeAll()
        }
        perspectivePoints.append(point)
        guard perspectivePoints.count.isMultiple(of: 2) else { return }

        if let open = openPerspective {
            let finished = open.with(points: open.points + perspectivePoints)
            dropPerspectiveDraft()
            replaceItems(items.map { $0.id == finished.id ? finished : $0 })
            selection = [finished.id]
            status = selectedDegeneracy ?? "Line 4 added"
        } else if perspectivePoints.count == 6 {
            let item = Item(tool: .perspective, style: style(for: .perspective), points: perspectivePoints)
            perspectivePoints = []
            commit(item)
            // The plane stays gathered: its fourth line and its warning are read off the selection.
            selection = [item.id]
            perspectiveOpenID = item.id
            status = selectedDegeneracy ?? "Perspective plane placed"
        }
    }

    /// ⏎: the three-line plane stays as it is.
    @discardableResult
    func finishPerspective() -> Bool {
        guard openPerspective != nil else { return false }
        dropPerspectiveDraft()
        status = "Perspective plane finished"
        return true
    }

    /// ⎋: points of an unfinished line go; a plane that already has three lines stays.
    @discardableResult
    func cancelPerspective() -> Bool {
        let hadPlane = openPerspective != nil
        guard hadPlane || !perspectivePoints.isEmpty else { return false }
        dropPerspectiveDraft()
        status = hadPlane ? "Perspective plane finished" : "Unfinished lines discarded"
        return true
    }

    func dropPerspectiveDraft() {
        perspectivePoints = []
        perspectiveOpenID = nil
    }

    func perspectiveHandle(at point: CGPoint, radius: CGFloat) -> Int? {
        guard selection.count == 1, let item = selectedItem, item.tool == .perspective else { return nil }
        let near = item.points.indices.map { ($0, hypot(item.points[$0].x - point.x, item.points[$0].y - point.y)) }
            .filter { $0.1 <= radius }
        return near.min { $0.1 < $1.1 }?.0
    }

    @discardableResult
    func beginPerspectiveHandleDrag(at point: CGPoint, radius: CGFloat) -> Bool {
        guard let item = selectedItem, let index = perspectiveHandle(at: point, radius: radius) else { return false }
        perspectiveHandleDrag = PerspectiveHandleDrag(
            id: item.id, index: index, before: items, origin: point, pointer: point
        )
        return true
    }

    func dragPerspectiveHandle(to point: CGPoint) {
        guard var drag = perspectiveHandleDrag else { return }
        drag.pointer = point
        perspectiveHandleDrag = drag
        let offset = CGSize(width: point.x - drag.origin.x, height: point.y - drag.origin.y)
        items = drag.before.map { item in
            guard item.id == drag.id else { return item }
            var moved = item
            moved.points[drag.index].x += offset.width
            moved.points[drag.index].y += offset.height
            return moved
        }
        status = selectedDegeneracy ?? "Perspective line moved"
    }

    /// Whether the handle moved. A press on a handle that never travelled is a click, so the
    /// items go back exactly as they were and the caller may place a point there instead.
    @discardableResult
    func endPerspectiveHandleDrag() -> Bool {
        guard let drag = perspectiveHandleDrag else { return false }
        perspectiveHandleDrag = nil
        guard Self.travel(of: [drag.origin, drag.pointer]) >= Self.drawThreshold / viewport.zoom else {
            items = drag.before
            return false
        }
        commitDrag(from: drag.before)
        return true
    }
}

private extension Item {
    func with(points: [CGPoint]) -> Item {
        var copy = self
        copy.points = points
        return copy
    }
}
