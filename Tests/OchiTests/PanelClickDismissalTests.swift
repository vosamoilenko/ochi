import CoreGraphics
import Testing

@testable import Ochi

@Suite("Panel click dismissal")
struct PanelClickDismissalTests {
    private let panel = CGRect(x: 100, y: 700, width: 600, height: 280)

    @Test func clicksOnTheNotchShelfOrBottomPaneStayInside() {
        let exit = panel.insetBy(dx: -8, dy: -8)

        #expect(!clickIsOutsidePanel(CGPoint(x: 400, y: 960), exitRect: exit, panelFrame: panel))
        #expect(!clickIsOutsidePanel(CGPoint(x: 400, y: 820), exitRect: exit, panelFrame: panel))
        #expect(!clickIsOutsidePanel(CGPoint(x: 400, y: 710), exitRect: exit, panelFrame: panel))
    }

    @Test func clicksBeyondTheWholeSurfaceDismiss() {
        let exit = panel.insetBy(dx: -8, dy: -8)

        #expect(clickIsOutsidePanel(CGPoint(x: 40, y: 600), exitRect: exit, panelFrame: panel))
    }

    @Test func theWindowFrameProtectsClicksDuringGeometryRebuild() {
        #expect(
            !clickIsOutsidePanel(
                CGPoint(x: 400, y: 820),
                exitRect: nil,
                panelFrame: panel
            )
        )
    }
}
