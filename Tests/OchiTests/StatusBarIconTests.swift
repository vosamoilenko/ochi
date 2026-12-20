import AppKit
import Testing

@testable import Ochi

@Suite struct StatusBarIconTests {
    @Test func recordingTakesPrecedenceOverPaused() {
        #expect(StatusBarIcon.state(recording: false, paused: false) == .active)
        #expect(StatusBarIcon.state(recording: false, paused: true) == .paused)
        #expect(StatusBarIcon.state(recording: true, paused: false) == .recording)
        #expect(StatusBarIcon.state(recording: true, paused: true) == .recording)
    }

    @Test func templateModeMatchesState() {
        let active = StatusBarIcon.image(for: .active)
        let paused = StatusBarIcon.image(for: .paused)
        let recording = StatusBarIcon.image(for: .recording)

        #expect(active.size == StatusBarIcon.canvasSize)
        #expect(paused.size == StatusBarIcon.canvasSize)
        #expect(recording.size == StatusBarIcon.canvasSize)

        #expect(active.isTemplate == true)
        #expect(paused.isTemplate == true)
        #expect(recording.isTemplate == false)
    }

    @Test func everyStateRendersVisiblePixelsAndRecordingIncludesRed() {
        for state in [StatusBarIcon.State.active, .paused, .recording] {
            let image = StatusBarIcon.image(for: state)
            let rep = render(image, dark: true)
            let stats = pixelStats(in: rep)
            #expect(stats.opaquePixels > 20)
            if state == .recording {
                #expect(stats.redPixels > 10)
            }
        }
    }

    // MARK: Helpers

    private func render(_ image: NSImage, dark: Bool) -> NSBitmapImageRep {
        let scale = 2
        let width = Int(image.size.width) * scale
        let height = Int(image.size.height) * scale
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = image.size
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            image.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    private func pixelStats(in rep: NSBitmapImageRep) -> (opaquePixels: Int, redPixels: Int) {
        var opaque = 0
        var red = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.alphaComponent > 0.2 {
                    opaque += 1
                    if color.redComponent > 0.7 && color.greenComponent < 0.4 && color.blueComponent < 0.4 {
                        red += 1
                    }
                }
            }
        }
        return (opaque, red)
    }
}
