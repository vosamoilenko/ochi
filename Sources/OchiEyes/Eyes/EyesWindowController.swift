import AppKit
import SwiftUI

/// Owns the face's window — the black band spanning the cutout and the wing beside it, flush with the
/// top of the screen.
///
/// This is pretending to be part of the display, so anything that would give it away as a window
/// is switched off. No shadow above all — a shadow under the bezel is the single cue that says
/// "floating panel".
///
/// Visibility is the other half of the job:
///
/// - **Off entirely** when the preference is off. A utility that grows eyes unasked has taken
///   something it was not offered.
/// - **Yields to NotchClipboard's panel** while it is expanded. Both grow out of the same
///   cutout and two shells on one bezel is nonsense.
/// - **Yields to NotchClipboard's recording pill and level strip**, for that same reason.
///   Both arrive through `SurfaceChannel`.
/// - **Parks the clock whenever it is hidden.** A face nobody can see costs nothing: not a
///   frame, not a timer, not a wake a second.
///
/// Click-through throughout. The face is not a control, and a band across the notch that ate
/// clicks would break both the menu bar behind it and the hover that opens NotchClipboard's
/// panel.
@MainActor
final class EyesWindowController {
    let model: EyesModel

    private struct ScreenEntry {
        let displayID: CGDirectDisplayID
        let geometry: NotchGeometry
        let screen: NSScreen
    }

    private var entries: [ScreenEntry] = []
    private var panels: [CGDirectDisplayID: NSPanel] = [:]
    private var settings: EyesSettings
    /// NotchClipboard's panel is expanded and owns the cutout on `yieldingPanelDisplayID` (or all screens if `nil`).
    private var yieldsToPanel = false
    private var yieldingPanelDisplayID: CGDirectDisplayID?
    /// NotchClipboard's recording pill, level strip, or video HUD is up and owns the cutout.
    private var yieldsToPill = false
    /// Display or system is asleep / screen locked / user session inactive.
    private var isSystemSuspended = false

    init(settings: EyesSettings = EyesSettings(), model: EyesModel? = nil) {
        self.settings = settings
        let resolvedModel = model ?? EyesModel(settings: settings)
        self.model = resolvedModel
        resolvedModel.onRenderDidChange = { [weak self] in
            guard let self else { return }
            for panel in self.panels.values where panel.isVisible {
                panel.contentView?.needsDisplay = true
            }
        }
    }

    var isVisible: Bool {
        !isSystemSuspended && entries.contains { isVisible(on: $0.displayID) }
    }

    func isVisible(on displayID: CGDirectDisplayID) -> Bool {
        guard !isSystemSuspended, entries.contains(where: { $0.displayID == displayID }) else { return false }
        return Self.shouldShow(
            enabled: settings.isEnabled,
            yieldsToPill: yieldsToPill,
            yieldsToPanel: yieldsToPanel,
            yieldingPanelDisplayID: yieldingPanelDisplayID,
            on: displayID
        )
    }

    static func shouldShow(
        enabled: Bool,
        yieldsToPill: Bool,
        yieldsToPanel: Bool,
        yieldingPanelDisplayID: CGDirectDisplayID?,
        on displayID: CGDirectDisplayID
    ) -> Bool {
        guard enabled, !yieldsToPill else { return false }
        if yieldsToPanel, yieldingPanelDisplayID == nil || yieldingPanelDisplayID == displayID {
            return false
        }
        return true
    }

    // MARK: Entry points

    /// The preference changed. Takes the face away, brings it back, or just resizes the wings —
    /// `wingWidth` is a slider and the window is measured from it.
    func update(settings: EyesSettings) {
        self.settings = settings
        model.settings = settings
        apply()
    }

    /// NotchClipboard's panel expanded or collapsed.
    func panelExpanded(_ expanded: Bool, on displayID: CGDirectDisplayID? = nil) {
        yieldsToPanel = expanded
        yieldingPanelDisplayID = expanded ? displayID : nil
        apply()
    }

    /// NotchClipboard's recording pill, level strip, or video HUD came up or went away.
    func pillVisible(_ visible: Bool) {
        yieldsToPill = visible
        apply()
    }

    /// Display sleep, machine sleep, or session lock: tears down the clock until wake.
    func setSystemSuspended(_ suspended: Bool) {
        guard isSystemSuspended != suspended else { return }
        isSystemSuspended = suspended
        apply()
    }

    /// Rebuilds the eye bands across every connected display so they stay put instead of jumping.
    func reframe(for screens: [(geometry: NotchGeometry, screen: NSScreen)]) {
        entries = screens.map {
            ScreenEntry(displayID: $0.screen.eyesDisplayID, geometry: $0.geometry, screen: $0.screen)
        }
        apply()
    }

    /// Convenience single-screen entry point. `nil` geometry tears down all eye bands.
    func reframe(for geometry: NotchGeometry?, screen: NSScreen?) {
        if let geometry, let screen {
            reframe(for: [(geometry: geometry, screen: screen)])
        } else {
            reframe(for: [])
        }
    }

    /// One step above the menu bar it stands in for. NotchClipboard keeps its audio strip at
    /// `statusBar + 2` and its panel at `statusBar + 3`, so this band stays under both when they
    /// overlap the cutout during a hand-over.
    static let windowLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    // MARK: Geometry

    /// The cutout plus its wing or wings, top edge on the screen's top edge, as tall as the
    /// seam. Clamped to the screen because a wide wing on a narrow external display would
    /// otherwise put black past the bezel.
    func bandFrame(_ geometry: NotchGeometry, screen: NSScreen) -> CGRect {
        let side = settings.wingSide
        let wing = (CGFloat(settings.wingWidth) * side.wingCount).rounded()
        let width = min((geometry.notchBandWidth + wing).rounded(), screen.frame.width)
        let height = geometry.faceBandHeight
        let cutout = geometry.notchBandWidth
        let cutoutMinX = geometry.notchRect.width > 0
            ? geometry.notchRect.minX
            : screen.frame.midX - cutout / 2
        let x: CGFloat
        switch side {
        case .right: x = cutoutMinX
        case .left: x = cutoutMinX + cutout - width
        case .both: x = cutoutMinX + cutout / 2 - width / 2
        }
        let clamped = min(
            max(x, screen.frame.minX),
            max(screen.frame.minX, screen.frame.maxX - width)
        )
        return CGRect(
            x: clamped,
            y: screen.frame.maxY - height,
            width: width,
            height: height
        )
    }

    // MARK: Window

    private func apply() {
        let liveIDs = Set(entries.map(\.displayID))
        for (id, panel) in panels where !liveIDs.contains(id) {
            panel.orderOut(nil)
            panels.removeValue(forKey: id)
        }

        var clockHost: NSView?
        for entry in entries {
            if isVisible(on: entry.displayID) {
                let panel = show(entry)
                if clockHost == nil { clockHost = panel.contentView }
            } else {
                panels[entry.displayID]?.orderOut(nil)
            }
        }

        if let clockHost {
            model.clock.attach(to: clockHost)
            model.clock.start()
        } else {
            model.clock.attach(to: nil)
            model.clock.stop()
        }
    }

    private func show(_ entry: ScreenEntry) -> NSPanel {
        let frame = bandFrame(entry.geometry, screen: entry.screen)
        let panel: NSPanel
        if let existing = panels[entry.displayID] {
            existing.setFrame(frame, display: true)
            (existing.contentView as? EyeBandNSView)?.update(
                settings: settings,
                cutoutWidth: entry.geometry.notchBandWidth,
                metrics: entry.geometry.metrics
            )
            panel = existing
        } else {
            let created = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isFloatingPanel = true
            created.level = Self.windowLevel
            created.collectionBehavior = [
                .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle
            ]
            created.backgroundColor = .clear
            created.isOpaque = false
            created.hasShadow = false
            created.hidesOnDeactivate = false
            created.becomesKeyOnlyIfNeeded = true
            created.isMovable = false
            // The face is not a control. Every click goes to whatever is behind it.
            created.ignoresMouseEvents = true
            let bandView = EyeBandNSView(
                model: model,
                settings: settings,
                cutoutWidth: entry.geometry.notchBandWidth,
                metrics: entry.geometry.metrics
            )
            bandView.frame = CGRect(origin: .zero, size: frame.size)
            created.contentView = bandView
            panels[entry.displayID] = created
            panel = created
        }
        panel.orderFrontRegardless()
        return panel
    }
}

extension NSScreen {
    var eyesDisplayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
