import AppKit
import Foundation

public struct SurfaceState: Equatable, Sendable {
    public enum Recording: String, Sendable {
        case idle
        case recording
        case transcribing
    }

    public var panel: Bool
    public var panelDisplayID: CGDirectDisplayID?
    public var pill: Bool
    public var recording: Recording

    public init(
        panel: Bool = false,
        panelDisplayID: CGDirectDisplayID? = nil,
        pill: Bool = false,
        recording: Recording = .idle
    ) {
        self.panel = panel
        self.panelDisplayID = panelDisplayID
        self.pill = pill
        self.recording = recording
    }
}

/// Curated user-facing controls for the notch eyes, keeping internal tuning encapsulated inside `OchiEyes`.
public struct EyesAppearance: Codable, Equatable, Sendable {
    public var isEnabled: Bool = true
    public var wingSide: WingSide = .right
    public var eyeSize: Double = 0.52
    public var followsPointer: Bool = true
    public var sleepEnabled: Bool = true

    public static let eyeSizeRange: ClosedRange<Double> = EyesSettings.eyeSizeRange

    public init(
        isEnabled: Bool = true,
        wingSide: WingSide = .right,
        eyeSize: Double = 0.52,
        followsPointer: Bool = true,
        sleepEnabled: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.wingSide = wingSide
        self.eyeSize = eyeSize
        self.followsPointer = followsPointer
        self.sleepEnabled = sleepEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = EyesAppearance()
        isEnabled = (try? container.decode(Bool.self, forKey: .isEnabled)) ?? defaults.isEnabled
        wingSide = (try? container.decode(WingSide.self, forKey: .wingSide)) ?? defaults.wingSide
        eyeSize = (try? container.decode(Double.self, forKey: .eyeSize)) ?? defaults.eyeSize
        followsPointer = (try? container.decode(Bool.self, forKey: .followsPointer)) ?? defaults.followsPointer
        sleepEnabled = (try? container.decode(Bool.self, forKey: .sleepEnabled)) ?? defaults.sleepEnabled
    }

    public var clamped: EyesAppearance {
        var copy = self
        copy.eyeSize = Self.eyeSizeRange.clamp(eyeSize)
        return copy
    }

    fileprivate func applied(to base: EyesSettings = EyesSettings()) -> EyesSettings {
        var settings = base
        let c = clamped
        settings.isEnabled = c.isEnabled
        settings.wingSide = c.wingSide
        settings.eyeSize = c.eyeSize
        settings.followsPointer = c.followsPointer
        settings.sleepEnabled = c.sleepEnabled
        return settings.clamped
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
    private var powerObservers: [NSObjectProtocol] = []
    private var pointerScreen: NSScreen?
    private var screenGeometries: [CGDirectDisplayID: NotchGeometry] = [:]
    private var isRunning = false

    public init(appearance: EyesAppearance = EyesAppearance()) {
        let settings = appearance.applied()
        eyes = EyesWindowController(settings: settings)
        pointerChannel = EyesPointerChannel(
            sink: eyes.model,
            notch: .zero,
            isEnabled: settings.followsPointer
        )
        appChannel = EyesAppChannel(sink: eyes.model)
    }

    public func updateAppearance(_ appearance: EyesAppearance) {
        let settings = appearance.applied()
        eyes.update(settings: settings)
        if pointerChannel.isEnabled != settings.followsPointer {
            pointerChannel.isEnabled = settings.followsPointer
            if !settings.followsPointer {
                pointerChannel.reset()
            }
        }
    }

    public func start(installPointerMonitors: Bool = true) {
        guard !isRunning else { return }
        isRunning = true
        eyes.setSystemSuspended(false)
        rebuildForAllScreens()

        if installPointerMonitors {
            let handler: @Sendable (NSEvent) -> Void = { [weak self] _ in
                MainActor.assumeIsolated { self?.handlePointerMove(to: NSEvent.mouseLocation) }
            }
            let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
            moveMonitors = [
                NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: handler),
                NSEvent.addLocalMonitorForEvents(matching: kinds) { event in
                    handler(event)
                    return event
                },
            ].compactMap { $0 }
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildForAllScreens() }
        }

        let ws = NSWorkspace.shared.notificationCenter
        let suspendNames: [Notification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        let resumeNames: [Notification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ]
        for name in suspendNames {
            powerObservers.append(
                ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.eyes.setSystemSuspended(true) }
                }
            )
        }
        for name in resumeNames {
            powerObservers.append(
                ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.eyes.setSystemSuspended(false) }
                }
            )
        }
    }

    public func stop() {
        isRunning = false
        moveMonitors.forEach(NSEvent.removeMonitor)
        moveMonitors = []
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        let ws = NSWorkspace.shared.notificationCenter
        powerObservers.forEach(ws.removeObserver)
        powerObservers = []
        pointerScreen = nil
        screenGeometries = [:]
        eyes.reframe(for: [])
    }

    /// Forwards pointer coordinates from an external shared monitor (e.g. `HoverMonitor`) so the
    /// process only registers one global + one local mouse-move monitor instead of duplicating them.
    public func handlePointerMove(to location: CGPoint) {
        guard isRunning else { return }
        pointerMoved(to: location)
    }

    public func updateSurface(_ next: SurfaceState) {
        let old = surface
        guard next != old else { return }
        surface = next
        // Update visibility before reactions so a beat landing as a surface hides isn't dropped.
        eyes.panelExpanded(next.panel, on: next.panelDisplayID)
        eyes.pillVisible(next.pill)
        appChannel.recordingChanged(from: old.recording, to: next.recording)
    }

    // MARK: Private

    private func pointerMoved(to location: CGPoint) {
        if let screen = screenContaining(location), screen !== pointerScreen {
            updatePointerField(for: screen)
        }
        pointerChannel.pointerMoved(to: location)
    }
    private func screenContaining(_ location: CGPoint) -> NSScreen? {
        if let pointerScreen, pointerScreen.frame.contains(location) { return pointerScreen }
        return NSScreen.screens.first { $0.frame.contains(location) }
    }

    private func rebuildForAllScreens() {
        let screens = NSScreen.screens
        let resolved: [(geometry: NotchGeometry, screen: NSScreen)] = screens.map { screen in
            (NotchGeometry.resolve(for: screen, metrics: metrics), screen)
        }
        screenGeometries = Dictionary(
            resolved.map { ($0.screen.eyesDisplayID, $0.geometry) },
            uniquingKeysWith: { first, _ in first }
        )
        eyes.reframe(for: resolved)
        if let active = NSScreen.underPointer ?? screens.first {
            updatePointerField(for: active)
        }
    }

    private func updatePointerField(for screen: NSScreen) {
        let geometry = screenGeometries[screen.eyesDisplayID]
            ?? NotchGeometry.resolve(for: screen, metrics: metrics)
        pointerScreen = screen
        pointerChannel.notch = geometry.notchRect
        pointerChannel.field = screen.frame
        pointerChannel.reset()
        eyes.model.notchRect = geometry.notchRect
        eyes.model.fieldRect = screen.frame
    }
}
