import AppKit
import Foundation

public struct SurfaceState: Equatable, Sendable {
    public enum Recording: String, Sendable {
        case idle
        case recording
        case transcribing
    }

    public var panel: Bool
    public var pill: Bool
    public var recording: Recording

    public init(panel: Bool = false, pill: Bool = false, recording: Recording = .idle) {
        self.panel = panel
        self.pill = pill
        self.recording = recording
    }
}

/// Hosts the always-on notch eyes in-process and keeps them synchronized with the active display,
/// pointer gaze, and Ochi's notch surfaces (clipboard panel, dictation pill, recording HUD).
@MainActor
public final class OchiEyesHost {
    private let eyes: EyesWindowController
    private let pointerChannel: EyesPointerChannel
    private let appChannel: EyesAppChannel
    private let metrics = NotchMetrics()

    private var surface = SurfaceState()
    private var moveMonitors: [Any] = []
    private var screenObserver: NSObjectProtocol?
    private var currentScreen: NSScreen?
    private var isRunning = false

    public init() {
        var settings = EyesSettings()
        settings.isEnabled = true
        eyes = EyesWindowController(settings: settings)
        pointerChannel = EyesPointerChannel(
            sink: eyes.model,
            notch: .zero,
            isEnabled: settings.followsPointer
        )
        appChannel = EyesAppChannel(sink: eyes.model)
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        rebuildForScreen(NSScreen.underPointer)

        let handler: @Sendable (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved(to: NSEvent.mouseLocation) }
        }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        moveMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: handler),
            NSEvent.addLocalMonitorForEvents(matching: kinds) { event in
                handler(event)
                return event
            },
        ].compactMap { $0 }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildForScreen(NSScreen.underPointer) }
        }
    }

    public func stop() {
        isRunning = false
        moveMonitors.forEach(NSEvent.removeMonitor)
        moveMonitors = []
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        eyes.reframe(for: nil, screen: nil)
    }

    public func updateSurface(_ next: SurfaceState) {
        let old = surface
        guard next != old else { return }
        surface = next
        // Update visibility before reactions so a beat landing as a surface hides isn't dropped.
        eyes.panelExpanded(next.panel)
        eyes.pillVisible(next.pill)
        appChannel.recordingChanged(from: old.recording, to: next.recording)
    }

    // MARK: Private

    private func pointerMoved(to location: CGPoint) {
        if !surface.panel,
            let screen = screenContaining(location),
            screen !== currentScreen
        {
            rebuildForScreen(screen)
        }
        pointerChannel.pointerMoved(to: location)
    }

    private func screenContaining(_ location: CGPoint) -> NSScreen? {
        if let currentScreen, currentScreen.frame.contains(location) { return currentScreen }
        return NSScreen.screens.first { $0.frame.contains(location) }
    }

    private func rebuildForScreen(_ screen: NSScreen?) {
        guard let screen else { return }
        let geometry = NotchGeometry.resolve(for: screen, metrics: metrics)
        currentScreen = screen
        eyes.reframe(for: geometry, screen: screen)
        pointerChannel.notch = geometry.notchRect
        pointerChannel.field = screen.frame
        pointerChannel.reset()
        eyes.model.notchRect = geometry.notchRect
        eyes.model.fieldRect = screen.frame
    }
}
