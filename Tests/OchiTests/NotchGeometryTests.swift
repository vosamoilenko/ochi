import AppKit
import Testing

@testable import Ochi

@Suite("Notch geometry") struct NotchGeometryTests {
    private func geometry(
        notchWidth: CGFloat,
        panelWidth: CGFloat = 1100,
        isHardware: Bool = true,
        metrics: NotchMetrics = NotchMetrics()
    ) -> NotchGeometry {
        let notch = CGRect(x: 706 - notchWidth / 2, y: 900, width: notchWidth, height: 32)
        let panel = CGRect(
            x: notch.midX - panelWidth / 2,
            y: 900 - 200,
            width: panelWidth,
            height: 200
        )
        return NotchGeometry(
            notchRect: notch,
            panelFrame: panel,
            isHardware: isHardware,
            metrics: metrics
        )
    }

    @Test func theBandIsAsWideAsTheCutout() {
        #expect(geometry(notchWidth: 204).notchBandWidth == 204)
    }

    @Test func noCutoutFallsBackToTheSyntheticBand() {
        #expect(geometry(notchWidth: 0).notchBandWidth == Token.Metric.syntheticNotchWidth)
    }

    @Test func theBandIsCentredInThePanelSoBothGuttersAreEqual() {
        for notchWidth in [CGFloat(190), 204, 240] {
            let geometry = geometry(notchWidth: notchWidth)
            let leading = geometry.notchRect.minX - geometry.panelFrame.minX
            let trailing = geometry.panelFrame.width - leading - geometry.notchBandWidth
            #expect(leading == trailing)
            #expect(leading == (geometry.panelFrame.width - notchWidth) / 2)
        }
    }

    @Test func theSeamIsAsTallAsTheCutout() {
        #expect(geometry(notchWidth: 204).seamHeight == 32)
    }

    @Test func onlyAPhysicalCameraPushesRecordingsDown() {
        let external = geometry(notchWidth: 190, isHardware: false)
        #expect(external.recordingInset == 0)
        #expect(external.hoverRect.height == 32)
        #expect(geometry(notchWidth: 204).recordingInset == 32)
    }

    // MARK: The Base tab's corrections

    @Test func theStripIsTheCutoutUnlessWidened() {
        #expect(geometry(notchWidth: 185).stripWidth == 185)
        var metrics = NotchMetrics()
        metrics.stripWidthOffset = 24
        #expect(geometry(notchWidth: 185, metrics: metrics).stripWidth == 209)
    }

    @Test func derivedSizesStayWholeAndPositive() {
        var metrics = NotchMetrics()
        metrics.stripWidthOffset = -40
        #expect(geometry(notchWidth: 20, metrics: metrics).stripWidth == 1)
    }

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
}

@Suite("Notch window levels") struct NotchWindowLevelTests {
    @Test func theLadderRunsClipThenAudio() {
        #expect(NotchWindowLevel.clip.value.rawValue > NotchWindowLevel.audio.value.rawValue)
        #expect(NotchWindowLevel.audio.value.rawValue > NSWindow.Level.statusBar.rawValue + 1)
    }
}
