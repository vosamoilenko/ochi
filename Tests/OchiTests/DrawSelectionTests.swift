import AnnotationTools
import CoreGraphics
import Testing

@testable import AnnotationEditor

@Suite @MainActor struct DrawSelectionTests {
    private func drag(_ canvas: CanvasModel, from start: CGPoint, to end: CGPoint) {
        canvas.beginPointerDrag(at: start, modifiers: [])
        canvas.updatePointerDrag(start: start, current: end, modifiers: [])
        canvas.endPointerDrag(start: start, current: end, modifiers: [])
    }

    @Test(arguments: [ToolID.pen, .marker, .arrow, .line, .rectangle, .ellipse, .badge])
    func aDrawnMarkIsNotSelected(tool: ToolID) {
        let canvas = CanvasModel(profile: HostProfile())
        canvas.arm(tool)
        drag(canvas, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 180))
        #expect(canvas.items.count == 1)
        #expect(canvas.selection.isEmpty)
        #expect(canvas.active == tool)
    }

    @Test func theSelectToolStillSelects() {
        let canvas = CanvasModel(profile: HostProfile())
        canvas.arm(.pen)
        drag(canvas, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 180))
        canvas.arm(.select)
        #expect(canvas.selection.isEmpty)
        drag(canvas, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 300, y: 300))
        #expect(canvas.selection.count == 1)
    }
}
