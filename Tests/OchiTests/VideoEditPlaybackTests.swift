import AppKit
import AVKit
import Testing

@testable import CaptureStudio

@Suite @MainActor struct VideoEditPlaybackTests {
    @Test func togglePlaysFromCurrentPositionAndPausesWhenPlaying() {
        #expect(VideoPlayback.toggle(isPlaying: false, currentSeconds: 0, duration: 10) == .play(seekTo: nil))
        #expect(VideoPlayback.toggle(isPlaying: false, currentSeconds: 4.5, duration: 10) == .play(seekTo: nil))
        #expect(VideoPlayback.toggle(isPlaying: true, currentSeconds: 4.5, duration: 10) == .pause)
    }

    @Test func toggleRewindsWhenPausedAtEndOrInvalidTime() {
        #expect(VideoPlayback.toggle(isPlaying: false, currentSeconds: 10, duration: 10) == .play(seekTo: 0))
        #expect(VideoPlayback.toggle(isPlaying: false, currentSeconds: 9.97, duration: 10) == .play(seekTo: 0))
        #expect(VideoPlayback.toggle(isPlaying: false, currentSeconds: .nan, duration: 10) == .play(seekTo: 0))
        #expect(VideoPlayback.toggle(isPlaying: false, currentSeconds: -1, duration: 10) == .play(seekTo: 0))
    }

    @Test func interactivePlayerViewDisablesFrameAnalysisAndRoutesSurfaceClicks() {
        let view = InteractivePlayerView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        #expect(view.controlsStyle == .inline)
        #expect(!view.allowsVideoFrameAnalysis)
        #expect(view.acceptsFirstMouse(for: nil))

        let surface = NSView(frame: view.bounds)
        view.addSubview(surface)
        let button = NSButton(title: "Play", target: nil, action: nil)
        button.frame = NSRect(x: 20, y: 20, width: 60, height: 24)
        view.addSubview(button)

        #expect(!InteractivePlayerView.isInlineControl(surface, within: view))
        #expect(InteractivePlayerView.isInlineControl(button, within: view))
        #expect(view.hitTest(NSPoint(x: 320, y: 180)) === view)
        #expect(view.hitTest(NSPoint(x: 40, y: 30)) === button)

        var toggled = 0
        view.onTogglePlayback = { toggled += 1 }
        if let event = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 320, y: 180),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ) {
            view.mouseDown(with: event)
        }
        #expect(toggled == 1)
    }
}
