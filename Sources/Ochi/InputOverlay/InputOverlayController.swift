import AppKit
import Observation
import QuartzCore
import SwiftUI

/// Click-through, non-activating overlay panel. Intentionally NOT `StudioOwned` so ScreenCaptureKit
/// captures clicks and keystrokes in recordings when the user enables the overlay for recording.
private final class InputOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static func make(contentRect: CGRect) -> InputOverlayPanel {
        let panel = InputOverlayPanel(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        return panel
    }
}

@MainActor
@Observable
final class InputKeyHUDModel {
    var badges: [InputKeyBadge] = []
}

@MainActor
final class InputOverlayController {
    private static let hudSize = CGSize(width: 560, height: 76)
    private static let rippleCanvasSize: CGFloat = 96

    private let monitor = InputOverlayMonitor()
    private let hudModel = InputKeyHUDModel()
    private var state = InputOverlayState()

    private var settings = InputOverlaySettings()
    private var isScreenRecording = false
    private var isListening = false

    private var hudPanel: InputOverlayPanel?
    private var pruneTask: Task<Void, Never>?
    private var ripplePanels: [UInt64: InputOverlayPanel] = [:]

    init() {
        monitor.onEvent = { [weak self] event in
            self?.handle(event)
        }
    }

    func update(settings: InputOverlaySettings) {
        self.settings = settings
        reconcile()
    }

    func setRecording(_ recording: Bool) {
        guard isScreenRecording != recording else { return }
        isScreenRecording = recording
        reconcile()
    }

    func stop() {
        isListening = false
        monitor.stop()
        clearVisuals()
    }

    // MARK: Private

    private func reconcile() {
        let shouldRun = settings.shouldListen(isScreenRecording: isScreenRecording)
        if shouldRun {
            if !isListening {
                isListening = true
                monitor.start()
            } else {
                monitor.retryInstallIfNeeded()
            }
            if !settings.showsKeys { clearKeyHUD() }
            if !settings.showsClicks { clearRipples() }
        } else {
            if isListening {
                isListening = false
                monitor.stop()
            }
            clearVisuals()
        }
    }

    private func handle(_ event: InputOverlayEvent) {
        let ripple = state.handle(
            event,
            showsKeys: settings.showsKeys,
            showsClicks: settings.showsClicks
        )
        if let ripple {
            showRipple(ripple)
        }
        syncKeyHUD(now: ProcessInfo.processInfo.systemUptime)
    }

    private func syncKeyHUD(now: TimeInterval) {
        hudModel.badges = state.badges
        if state.badges.isEmpty {
            pruneTask?.cancel()
            pruneTask = nil
            hudPanel?.orderOut(nil)
            return
        }
        showKeyHUD()
        schedulePrune(now: now)
    }

    private func showKeyHUD() {
        let screen = activeScreen
        let panel: InputOverlayPanel
        if let existing = hudPanel {
            panel = existing
        } else {
            let created = InputOverlayPanel.make(contentRect: CGRect(origin: .zero, size: Self.hudSize))
            let hosting = NSHostingView(rootView: InputKeyHUDView(model: hudModel))
            hosting.frame = CGRect(origin: .zero, size: Self.hudSize)
            created.contentView = hosting
            hudPanel = created
            panel = created
        }

        if let screen {
            let origin = InputOverlayGeometry.hudOrigin(for: screen.visibleFrame, hudSize: Self.hudSize)
            let target = CGRect(origin: origin, size: Self.hudSize)
            if panel.frame != target {
                panel.setFrame(target, display: false)
            }
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func schedulePrune(now: TimeInterval) {
        pruneTask?.cancel()
        guard let delay = state.nextExpiryDelay(at: now) else {
            pruneTask = nil
            return
        }
        let nanoseconds = UInt64(max(0.05, delay + 0.02) * 1_000_000_000)
        pruneTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            let current = ProcessInfo.processInfo.systemUptime
            self.state.prune(at: current)
            self.syncKeyHUD(now: current)
        }
    }

    private func showRipple(_ ripple: InputClickRipple) {
        let size = Self.rippleCanvasSize
        let frame = CGRect(
            x: ripple.location.x - size / 2,
            y: ripple.location.y - size / 2,
            width: size,
            height: size
        )
        let panel = InputOverlayPanel.make(contentRect: frame)
        let container = NSView(frame: CGRect(origin: .zero, size: frame.size))
        container.wantsLayer = true
        guard let rootLayer = container.layer else { return }

        panel.contentView = container
        ripplePanels[ripple.id] = panel
        panel.orderFrontRegardless()

        let center = CGPoint(x: size / 2, y: size / 2)
        let color = Self.cgColor(for: ripple.button)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let finished = self.ripplePanels.removeValue(forKey: ripple.id) else {
                    return
                }
                finished.orderOut(nil)
                finished.contentView = nil
            }
        }

        if reduceMotion {
            addStaticFadeRing(to: rootLayer, center: center, color: color)
        } else {
            addExpandingRing(
                to: rootLayer,
                center: center,
                color: color,
                fromRadius: 6,
                toRadius: 27,
                duration: 0.38,
                delay: 0
            )
            addCenterDot(to: rootLayer, center: center, color: color)
            if ripple.clickCount >= 2 {
                addExpandingRing(
                    to: rootLayer,
                    center: center,
                    color: color,
                    fromRadius: 10,
                    toRadius: 38,
                    duration: 0.42,
                    delay: 0.06
                )
            }
        }

        CATransaction.commit()
    }

    private func addStaticFadeRing(to rootLayer: CALayer, center: CGPoint, color: CGColor) {
        let path = Self.circlePath(center: center, radius: 18)

        let halo = CAShapeLayer()
        halo.path = path
        halo.fillColor = nil
        halo.strokeColor = NSColor.black.withAlphaComponent(0.45).cgColor
        halo.lineWidth = 5

        let ring = CAShapeLayer()
        ring.path = path
        ring.fillColor = nil
        ring.strokeColor = color
        ring.lineWidth = 2.5

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.95
        fade.toValue = 0.0
        fade.duration = 0.32
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false

        halo.add(fade, forKey: "fade")
        ring.add(fade, forKey: "fade")
        rootLayer.addSublayer(halo)
        rootLayer.addSublayer(ring)
    }

    private func addExpandingRing(
        to rootLayer: CALayer,
        center: CGPoint,
        color: CGColor,
        fromRadius: CGFloat,
        toRadius: CGFloat,
        duration: CFTimeInterval,
        delay: CFTimeInterval
    ) {
        let startPath = Self.circlePath(center: center, radius: fromRadius)
        let endPath = Self.circlePath(center: center, radius: toRadius)

        let halo = CAShapeLayer()
        halo.path = endPath
        halo.fillColor = nil
        halo.strokeColor = NSColor.black.withAlphaComponent(0.45).cgColor
        halo.lineWidth = 4.8
        halo.opacity = 0

        let ring = CAShapeLayer()
        ring.path = endPath
        ring.fillColor = nil
        ring.strokeColor = color
        ring.lineWidth = 2.4
        ring.opacity = 0

        let pathAnim = CABasicAnimation(keyPath: "path")
        pathAnim.fromValue = startPath
        pathAnim.toValue = endPath

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = 0.95
        opacityAnim.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [pathAnim, opacityAnim]
        group.duration = duration
        if delay > 0 {
            group.beginTime = CACurrentMediaTime() + delay
        }
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.fillMode = .both
        group.isRemovedOnCompletion = false

        halo.add(group, forKey: "ripple")
        ring.add(group, forKey: "ripple")
        rootLayer.addSublayer(halo)
        rootLayer.addSublayer(ring)
    }

    private func addCenterDot(to rootLayer: CALayer, center: CGPoint, color: CGColor) {
        let dot = CAShapeLayer()
        dot.path = Self.circlePath(center: center, radius: 4.5)
        dot.fillColor = color
        dot.strokeColor = NSColor.black.withAlphaComponent(0.35).cgColor
        dot.lineWidth = 1
        dot.opacity = 0

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.85
        fade.toValue = 0.0
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false

        dot.add(fade, forKey: "dotFade")
        rootLayer.addSublayer(dot)
    }

    private static func circlePath(center: CGPoint, radius: CGFloat) -> CGPath {
        CGPath(
            ellipseIn: CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            ),
            transform: nil
        )
    }

    private static func cgColor(for button: InputMouseButton) -> CGColor {
        switch button {
        case .left:
            return NSColor.white.withAlphaComponent(0.95).cgColor
        case .right:
            return NSColor(red: 0xE0 / 255.0, green: 0xA3 / 255.0, blue: 0x2E / 255.0, alpha: 0.96).cgColor
        case .other:
            return NSColor(red: 0x6F / 255.0, green: 0xB6 / 255.0, blue: 0xEF / 255.0, alpha: 0.96).cgColor
        }
    }

    private var activeScreen: NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
    }

    private func clearVisuals() {
        clearKeyHUD()
        clearRipples()
    }

    private func clearKeyHUD() {
        pruneTask?.cancel()
        pruneTask = nil
        state.reset()
        hudModel.badges = []
        hudPanel?.orderOut(nil)
    }

    private func clearRipples() {
        for panel in ripplePanels.values {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        ripplePanels.removeAll()
    }
}

struct InputKeyHUDView: View {
    let model: InputKeyHUDModel

    var body: some View {
        HStack(spacing: 8) {
            ForEach(model.badges) { badge in
                InputKeyBadgeView(badge: badge)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(.easeOut(duration: 0.14), value: model.badges)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .allowsHitTesting(false)
    }
}

struct InputKeyBadgeView: View {
    let badge: InputKeyBadge

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: badge.label)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(Token.Palette.boneWhite)
                .monospacedDigit()

            if badge.count > 1 {
                Text(verbatim: "×\(badge.count)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Token.Palette.slateSink)
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule(style: .continuous).fill(Token.Palette.amberPin))
            }
        }
        .padding(.horizontal, 14)
        .frame(minWidth: 42, minHeight: 40)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Token.Palette.slateSink.opacity(0.9))
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    badge.isHeld
                        ? Token.Palette.amberPin.opacity(0.9)
                        : Token.Palette.hairlineHover,
                    lineWidth: badge.isHeld ? 1.5 : 1
                )
        }
        .shadow(color: .black.opacity(0.38), radius: 10, y: 4)
        .fixedSize()
    }
}
