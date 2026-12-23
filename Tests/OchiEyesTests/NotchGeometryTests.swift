import AppKit
import Testing

@testable import OchiEyes

/// Everything the app assumes about where the hardware is. `resolve(for:metrics:)` needs a real
/// `NSScreen`, so what is pinned here is the arithmetic downstream of it.
@Suite("Notch geometry") struct NotchGeometryTests {
    private func geometry(notchWidth: CGFloat, metrics: NotchMetrics = NotchMetrics()) -> NotchGeometry {
        NotchGeometry(
            notchRect: CGRect(x: 706 - notchWidth / 2, y: 900, width: notchWidth, height: 32),
            metrics: metrics
        )
    }

    @Test func theBandIsAsWideAsTheCutout() {
        #expect(geometry(notchWidth: 204).notchBandWidth == 204)
    }

    /// A display with no cutout still gets a band, so the face has somewhere to hang from.
    @Test func noCutoutFallsBackToTheSyntheticBand() {
        #expect(geometry(notchWidth: 0).notchBandWidth == Token.Metric.syntheticNotchWidth)
    }

    @Test func theSeamIsAsTallAsTheCutout() {
        #expect(geometry(notchWidth: 204).seamHeight == 32)
    }

    /// The face's band is the cutout plus whatever the user hangs below it, and nothing else —
    /// the wing's width is a different preference and must not leak into the height.
    @Test func theFaceBandHangsBelowTheCutout() {
        #expect(geometry(notchWidth: 185).faceBandHeight == 32)
        var metrics = NotchMetrics()
        metrics.faceHeightOffset = 6
        #expect(geometry(notchWidth: 185, metrics: metrics).faceBandHeight == 38)
    }

    /// Rounded and floored at 1: it comes off a slider, and a band framed at a fraction of a
    /// point has its rounded corners rasterised on different subpixel boundaries.
    @Test func theFaceBandStaysWholeAndPositive() {
        var metrics = NotchMetrics()
        metrics.faceHeightOffset = -12
        #expect(geometry(notchWidth: 20, metrics: metrics).faceBandHeight == 20)
    }

    /// Clamping is what the setter applies on every write, so a value out of band cannot reach
    /// the geometry at all — and `isDefault` is what the Reset chip reads.
    @Test func metricsClampAndReportDefault() {
        #expect(NotchMetrics().isDefault)
        var metrics = NotchMetrics()
        metrics.xOffset = 900
        metrics.cornerRadius = -5
        let clamped = metrics.clamped
        #expect(clamped.xOffset == NotchMetrics.nudgeRange.upperBound)
        #expect(clamped.cornerRadius == 0)
        #expect(!clamped.isDefault)
    }

    /// NotchClipboard's blob carries strip fields this app does not have. They are ignored, and
    /// the fields that are shared come through.
    @Test func notchClipboardMetricsDecode() throws {
        let blob = #"{"xOffset":0.5,"faceCornerRadius":12.5,"faceFlare":8,"stripWidthOffset":3,"stripCornerRadius":10}"#
        let metrics = try JSONDecoder().decode(NotchMetrics.self, from: Data(blob.utf8))
        #expect(metrics.xOffset == 0.5)
        #expect(metrics.faceCornerRadius == 12.5)
        #expect(metrics.faceFlare == 8)
    }

    /// The face is one rung above the menu bar, under NotchClipboard's strip (`+2`) and panel
    /// (`+3`).
    @Test @MainActor func theFaceSitsOneRungAboveTheMenuBar() {
        #expect(EyesWindowController.windowLevel.rawValue == NSWindow.Level.statusBar.rawValue + 1)
    }

    @Test @MainActor func expandingThePanelOnOneDisplayYieldsOnlyThatDisplay() {
        let primary: CGDirectDisplayID = 1
        let external: CGDirectDisplayID = 2
        #expect(!EyesWindowController.shouldShow(
            enabled: true, yieldsToPill: false, yieldsToPanel: true,
            yieldingPanelDisplayID: primary, on: primary
        ))
        #expect(EyesWindowController.shouldShow(
            enabled: true, yieldsToPill: false, yieldsToPanel: true,
            yieldingPanelDisplayID: primary, on: external
        ))
        #expect(!EyesWindowController.shouldShow(
            enabled: true, yieldsToPill: true, yieldsToPanel: false,
            yieldingPanelDisplayID: nil, on: primary
        ))
        #expect(!EyesWindowController.shouldShow(
            enabled: true, yieldsToPill: true, yieldsToPanel: false,
            yieldingPanelDisplayID: nil, on: external
        ))
    }
}
