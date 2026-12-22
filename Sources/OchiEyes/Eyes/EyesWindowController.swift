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

    private var panel: NSPanel?
    private var geometry: NotchGeometry?
    /// The screen `geometry` was measured on. Framing against any other screen would place one
    /// display's cutout on another display's frame.
    private var screen: NSScreen?
    private var settings: EyesSettings
    /// NotchClipboard's panel is expanded and owns the cutout.
    private var yieldsToPanel = false
    /// NotchClipboard's recording pill or strip is up and owns the cutout.
    private var yieldsToPill = false
    /// Display or system is asleep / screen locked / user session inactive.
    private var isSystemSuspended = false

    init(settings: EyesSettings = EyesSettings(), model: EyesModel? = nil) {
        self.settings = settings
        self.model = model ?? EyesModel(settings: settings)
    }

    var isVisible: Bool {
        settings.isEnabled && !yieldsToPanel && !yieldsToPill && !isSystemSuspended && geometry != nil && screen != nil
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
    func panelExpanded(_ expanded: Bool) {
        yieldsToPanel = expanded
        apply()
    }

    /// NotchClipboard's recording pill or level strip came up or went away.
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

    /// The screen changed, or the pointer moved displays. `nil` geometry means there is no screen to be flush with, so the face goes away.
    func reframe(for geometry: NotchGeometry?, screen: NSScreen?) {
        self.geometry = geometry
        self.screen = geometry == nil ? nil : screen
        apply()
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
        // Rounded to whole points. The wing width is a slider, so it arrives with a long
        // fraction on it, and a band that is 285.82pt wide is a band whose rounded outer corner
        // is rasterised off the pixel grid — the same class of artefact as the join inside
        // `EyeBand`. The user cannot see a third of a point of wing; they can see the edge of it.
        let side = settings.wingSide
        let wing = (CGFloat(settings.wingWidth) * side.wingCount).rounded()
        let width = min((geometry.notchBandWidth + wing).rounded(), screen.frame.width)
        let height = geometry.faceBandHeight
        // Anchored to whichever cutout edge the band grows out of, rather than centred on it:
        // with one wing the band is the cutout plus that wing, so centring it would hang half
        // the wing's width of black off the empty side. Only `both` is symmetric about the
        // cutout, and only because both its wings are there.
        // A synthesized notch has a width but no position, so the cutout's left edge is
        // measured where there is one and centred where there is not — the same fallback
        // `notchBandWidth` makes for the width itself.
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
        // Clamped so a wide wing on a narrow external display cannot push the eyes past either
        // bezel — the left one matters now that a wing can grow that way.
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
        if isVisible {
            show()
        } else {
            hide()
        }
    }

    private func hide() {
        panel?.orderOut(nil)
        model.clock.stop()
    }

    private func show() {
        guard let geometry, let screen else { return }
        let frame = bandFrame(geometry, screen: screen)
        if let panel {
            panel.setFrame(frame, display: true)
            refreshRootView(geometry)
        } else {
            let panel = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = Self.windowLevel
            panel.collectionBehavior = [
                .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle
            ]
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isMovable = false
            // The face is not a control. Every click goes to whatever is behind it.
            panel.ignoresMouseEvents = true
            let hosting = NSHostingView(rootView: rootView(for: geometry))
            hosting.frame = CGRect(origin: .zero, size: frame.size)
            panel.contentView = hosting
            self.panel = panel
            // The display link belongs to a view, so the clock only gets a real one once there
            // is a window to draw in.
            model.clock.attach(to: hosting)
        }
        panel?.orderFrontRegardless()
        model.clock.start()
    }

    private func refreshRootView(_ geometry: NotchGeometry) {
        (panel?.contentView as? NSHostingView<EyesView>)?.rootView = rootView(for: geometry)
    }

    private func rootView(for geometry: NotchGeometry) -> EyesView {
        EyesView(
            model: model,
            settings: settings,
            cutoutWidth: geometry.notchBandWidth,
            metrics: geometry.metrics
        )
    }
}
