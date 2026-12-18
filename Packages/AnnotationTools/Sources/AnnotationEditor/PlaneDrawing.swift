import AnnotationCore
import AnnotationTools
import CoreGraphics
import Foundation

/// Drawing on a perspective plane (ADR 0005 §6): which plane new marks land on, and the pointer in
/// that plane's space.
extension CanvasModel {
    /// The tools whose marks can lie on a plane: everything that draws, nothing that selects,
    /// erases, crops or places a plane.
    static func drawsOnPlanes(_ tool: ToolID) -> Bool {
        Doc.attachable(tool) && tool != .image
    }

    /// The active plane and its projection, while it solves.
    var drawingPlane: (id: Item.ID, projection: PlaneProjection)? {
        guard let id = activePlane, let projection = doc.projection(onPlane: id) else { return nil }
        return (id, projection)
    }

    /// The inspector's "Draw on plane" switch.
    func setActivePlane(_ id: Item.ID?) {
        guard let id else {
            leaveActivePlane()
            return
        }
        guard doc.item(id)?.tool == .perspective, doc.projection(onPlane: id) != nil else { return }
        activePlane = id
        status = "Drawing on \(planeName(id)) · Esc to draw flat"
    }

    /// Leaves the active plane. A path being placed on it is finished there first.
    @discardableResult
    func leaveActivePlane() -> Bool {
        guard activePlane != nil else { return false }
        finishPath()
        activePlane = nil
        status = "Drawing flat"
        return true
    }

    /// A plane that has gone, or no longer solves, is no longer drawn on. A handle drag may pass
    /// through a position that does not solve, so it is judged when the drag ends.
    func settleActivePlane() {
        guard let id = activePlane, perspectiveHandleDrag == nil,
              doc.item(id)?.tool != .perspective || doc.projection(onPlane: id) == nil else { return }
        activePlane = nil
    }

    /// A picture point in the space marks on `plane` are stored in; the point itself for none.
    /// `nil` on or past the plane's vanishing line, where no point of the plane shows.
    func drawingPoint(_ point: CGPoint, on plane: Item.ID?) -> CGPoint? {
        guard let plane else { return point }
        return doc.planePoint(point, onPlane: plane)
    }

    /// A fresh mark of `tool` pressed at the picture point `point`, on `plane` (the active one by
    /// default): its one point in that plane's space, and its tool's lengths divided by the plane's
    /// scale there, so it shows the size the toolbar says where it is drawn. `nil` past the
    /// vanishing line.
    func newMark(at point: CGPoint, tool: ToolID? = nil) -> Item? {
        let tool = tool ?? active
        let plane = Self.drawsOnPlanes(tool) ? drawingPlane?.id : nil
        guard let local = drawingPoint(point, on: plane) else { return nil }
        return newMark(tool, at: local, on: plane)
    }

    /// The same, from a point already in `plane`'s space. Blur and Pixelate are not kinds of layer:
    /// each lays down a rectangle wearing its effect, as Figma's blur is a setting on a shape.
    func newMark(_ tool: ToolID, at local: CGPoint, on plane: Item.ID?) -> Item {
        let kind: ToolID = [.blur, .pixelate].contains(tool) ? .rectangle : tool
        var style = style(for: tool)
        if let plane, let projection = doc.projection(onPlane: plane) {
            let scale = projection.scale(at: local)
            if scale.isFinite, scale > 0 { style = style.scaled(by: 1 / scale) }
        }
        return Item(tool: kind, style: style, points: [local], plane: plane)
    }

    // MARK: Putting marks on a plane and taking them off

    /// The plane "Put on plane" lays the selection on: the one being drawn on, else the frontmost
    /// plane whose quad shows under the middle of the selection.
    var planeForSelection: Item.ID? {
        let marks = Set(selectedItems.filter { Doc.attachable($0.tool) }.map(\.id))
        guard !marks.isEmpty else { return nil }
        if let id = drawingPlane?.id { return id }
        guard let box = doc.outline(of: marks), !box.isNull else { return nil }
        let centre = CGPoint(x: box.midX, y: box.midY)
        return items.last { $0.tool == .perspective && $0.perspectivePlane(in: picture)?.contains(centre) == true }?.id
    }

    /// The selected marks, laid on `planeForSelection` where they show, as one undo step.
    @discardableResult
    func putSelectionOnPlane() -> Bool {
        guard let plane = planeForSelection else { return false }
        let next = doc.attaching(selection, to: plane)
        guard next.items != items else { return false }
        replaceItems(next.items)
        status = "Put on \(planeName(plane))"
        return true
    }

    /// The selected marks, flattened onto the picture where they show, as one undo step.
    @discardableResult
    func takeSelectionOffPlane() -> Bool {
        let next = doc.detaching(selection)
        guard next.items != items else { return false }
        replaceItems(next.items)
        status = "Taken off the plane"
        return true
    }

    func planeName(_ id: Item.ID) -> String {
        "\(doc.item(id)?.displayLabel ?? "Perspective") plane"
    }
}
