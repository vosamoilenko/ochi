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
    var position: InputOverlayPosition = .bottomRight
}

@MainActor
final class InputOverlayController {
    private static let hudSize = CGSize(width: 480, height: 80)
    private static let rippleCanvasSize: CGFloat = 108
    private static let hudExitDelayNanoseconds: UInt64 = 260_000_000

    private let monitor = InputOverlayMonitor()
    private let hudModel = InputKeyHUDModel()
    private var state = InputOverlayState()

    private var settings = InputOverlaySettings()
    private var hasAppliedInitialSettings = false
    private var isScreenRecording = false
    private var isListening = false

    private var hudPanel: InputOverlayPanel?
    private var pruneTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var ripplePanels: [UInt64: InputOverlayPanel] = [:]
    private var ripplePool: [InputOverlayPanel] = []
    private static let maxPooledRipplePanels = 6

    init() {
        monitor.onEvent = { [weak self] event in
            self?.handle(event)
        }
    }

    func update(settings: InputOverlaySettings) {
        let positionChanged = hasAppliedInitialSettings && self.settings.position != settings.position
        hasAppliedInitialSettings = true
        self.settings = settings
        hudModel.position = settings.position
        reconcile()
        if positionChanged {
            if let panel = hudPanel, panel.isVisible {
                positionHUD(panel)
            }
            if settings.mode != .off, settings.showsKeys {
                showPositionPreview(settings.position)
            }
        }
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

    private func showPositionPreview(_ position: InputOverlayPosition) {
        let now = ProcessInfo.processInfo.systemUptime
        state.showTransientPreview(label: position.label, at: now)
        syncKeyHUD(now: now)
    }

    private func syncKeyHUD(now: TimeInterval) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if state.badges.isEmpty {
            pruneTask?.cancel()
            pruneTask = nil
            if reduceMotion {
                hudModel.badges = []
                hudPanel?.orderOut(nil)
            } else {
                withAnimation(.easeOut(duration: 0.22)) {
                    hudModel.badges = []
                }
                scheduleHide()
            }
            return
        }

        hideTask?.cancel()
        hideTask = nil

        let panel = ensureHUDPanel()
        let wasHidden = !panel.isVisible
        positionHUD(panel)
        if wasHidden {
            panel.orderFrontRegardless()
        }

        let applyLatest = { [weak self] in
            guard let self else { return }
            let latest = self.state.badges
            if reduceMotion {
                self.hudModel.badges = latest
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                    self.hudModel.badges = latest
                }
            }
        }

        // Ordering the empty panel front first lets the very first badge run its insertion spring cleanly.
        if wasHidden, !reduceMotion {
            DispatchQueue.main.async { applyLatest() }
        } else {
            applyLatest()
        }

        schedulePrune(now: now)
    }

    private func ensureHUDPanel() -> InputOverlayPanel {
        if let existing = hudPanel { return existing }
        let created = InputOverlayPanel.make(contentRect: CGRect(origin: .zero, size: Self.hudSize))
        let hosting = NSHostingView(rootView: InputKeyHUDView(model: hudModel))
        hosting.frame = CGRect(origin: .zero, size: Self.hudSize)
        created.contentView = hosting
        hudPanel = created
        return created
    }

    private func positionHUD(_ panel: InputOverlayPanel) {
        guard let screen = activeScreen else { return }
        let origin = InputOverlayGeometry.hudOrigin(
            for: screen.visibleFrame,
            hudSize: Self.hudSize,
            position: settings.position
        )
        let target = CGRect(origin: origin, size: Self.hudSize)
        if panel.frame != target {
            panel.setFrame(target, display: false)
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.hudExitDelayNanoseconds)
            guard !Task.isCancelled, let self, self.hudModel.badges.isEmpty else { return }
            self.hudPanel?.orderOut(nil)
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

    // MARK: Click ripples

    private func acquireRipplePanel(frame: CGRect) -> (InputOverlayPanel, CALayer)? {
        let panel: InputOverlayPanel
        if let reused = ripplePool.popLast() {
            reused.setFrame(frame, display: false)
            if let layer = reused.contentView?.layer {
                layer.sublayers = nil
                reused.contentView?.frame = CGRect(origin: .zero, size: frame.size)
                return (reused, layer)
            }
            panel = reused
        } else {
            panel = InputOverlayPanel.make(contentRect: frame)
        }
        let container = NSView(frame: CGRect(origin: .zero, size: frame.size))
        container.wantsLayer = true
        guard let rootLayer = container.layer else { return nil }
        panel.contentView = container
        return (panel, rootLayer)
    }

    private func showRipple(_ ripple: InputClickRipple) {
        let size = Self.rippleCanvasSize
        let frame = CGRect(
            x: ripple.location.x - size / 2,
            y: ripple.location.y - size / 2,
            width: size,
            height: size
        )
        guard let (panel, rootLayer) = acquireRipplePanel(frame: frame) else { return }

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
                finished.contentView?.layer?.sublayers = nil
                if self.ripplePool.count < Self.maxPooledRipplePanels {
                    self.ripplePool.append(finished)
                } else {
                    finished.contentView = nil
                }
            }
        }

        if reduceMotion {
            addStaticFadeRing(to: rootLayer, center: center, color: color)
        } else {
            addInnerFillPulse(to: rootLayer, center: center, color: color, maxRadius: 26, duration: 0.28)
            addExpandingRing(
                to: rootLayer,
                center: center,
                color: color,
                maxRadius: 30,
                duration: 0.44,
                delay: 0
            )
            if ripple.clickCount >= 2 {
                addExpandingRing(
                    to: rootLayer,
                    center: center,
                    color: color,
                    maxRadius: 44,
                    duration: 0.50,
                    delay: 0.07
                )
            }
        }

        CATransaction.commit()
    }

    private func addStaticFadeRing(to rootLayer: CALayer, center: CGPoint, color: CGColor) {
        let radius: CGFloat = 18
        let layerSize = radius * 2
        let path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: layerSize, height: layerSize), transform: nil)

        let halo = CAShapeLayer()
        halo.bounds = CGRect(x: 0, y: 0, width: layerSize, height: layerSize)
        halo.position = center
        halo.path = path
        halo.fillColor = color.copy(alpha: 0.14)
        halo.strokeColor = NSColor.black.withAlphaComponent(0.38).cgColor
        halo.lineWidth = 4.4

        let ring = CAShapeLayer()
        ring.bounds = halo.bounds
        ring.position = center
        ring.path = path
        ring.fillColor = nil
        ring.strokeColor = color
        ring.lineWidth = 2.2

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.92
        fade.toValue = 0.0
        fade.duration = 0.30
        fade.timingFunction = Self.expoOut
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false

        halo.add(fade, forKey: "fade")
        ring.add(fade, forKey: "fade")
        rootLayer.addSublayer(halo)
        rootLayer.addSublayer(ring)
    }

    private func addInnerFillPulse(
        to rootLayer: CALayer,
        center: CGPoint,
        color: CGColor,
        maxRadius: CGFloat,
        duration: CFTimeInterval
    ) {
        let diameter = maxRadius * 2
        let fill = CAShapeLayer()
        fill.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        fill.position = center
        fill.path = CGPath(ellipseIn: fill.bounds, transform: nil)
        fill.fillColor = color.copy(alpha: 0.22)
        fill.strokeColor = nil
        fill.opacity = 0

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.22
        scale.toValue = 0.92

        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = [0.0, 1.0, 0.0]
        opacity.keyTimes = [0.0, 0.12, 1.0]

        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = duration
        group.timingFunction = Self.expoOut
        group.fillMode = .both
        group.isRemovedOnCompletion = false

        fill.add(group, forKey: "fillPulse")
        rootLayer.addSublayer(fill)
    }

    private func addExpandingRing(
        to rootLayer: CALayer,
        center: CGPoint,
        color: CGColor,
        maxRadius: CGFloat,
        duration: CFTimeInterval,
        delay: CFTimeInterval
    ) {
        let diameter = maxRadius * 2
        let bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        let path = CGPath(ellipseIn: bounds, transform: nil)

        let halo = CAShapeLayer()
        halo.bounds = bounds
        halo.position = center
        halo.path = path
        halo.fillColor = nil
        halo.strokeColor = NSColor.black.withAlphaComponent(0.36).cgColor
        halo.lineWidth = 1.6
        halo.opacity = 0

        let ring = CAShapeLayer()
        ring.bounds = bounds
        ring.position = center
        ring.path = path
        ring.fillColor = nil
        ring.strokeColor = color
        ring.lineWidth = 0.9
        ring.opacity = 0

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.20
        scale.toValue = 1.0

        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = [0.0, 0.96, 0.82, 0.0]
        opacity.keyTimes = [0.0, 0.07, 0.42, 1.0]

        let haloWidth = CABasicAnimation(keyPath: "lineWidth")
        haloWidth.fromValue = 5.4
        haloWidth.toValue = 1.6

        let ringWidth = CABasicAnimation(keyPath: "lineWidth")
        ringWidth.fromValue = 3.0
        ringWidth.toValue = 0.85

        let begin = delay > 0 ? CACurrentMediaTime() + delay : 0

        let haloGroup = CAAnimationGroup()
        haloGroup.animations = [scale, opacity, haloWidth]
        haloGroup.duration = duration
        if begin > 0 { haloGroup.beginTime = begin }
        haloGroup.timingFunction = Self.expoOut
        haloGroup.fillMode = .both
        haloGroup.isRemovedOnCompletion = false

        let ringGroup = CAAnimationGroup()
        ringGroup.animations = [scale, opacity, ringWidth]
        ringGroup.duration = duration
        if begin > 0 { ringGroup.beginTime = begin }
        ringGroup.timingFunction = Self.expoOut
        ringGroup.fillMode = .both
        ringGroup.isRemovedOnCompletion = false

        halo.add(haloGroup, forKey: "ripple")
        ring.add(ringGroup, forKey: "ripple")
        rootLayer.addSublayer(halo)
        rootLayer.addSublayer(ring)
    }

    /// Snappy onset with a silky deceleration tail.
    private static var expoOut: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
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
        hideTask?.cancel()
        hideTask = nil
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
        for panel in ripplePool {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        ripplePool.removeAll()
    }
}

struct InputKeyHUDView: View {
    let model: InputKeyHUDModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            ForEach(model.badges) { badge in
                InputKeyBadgeView(badge: badge)
                    .transition(badgeTransition)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment)
        .allowsHitTesting(false)
    }

    private var frameAlignment: Alignment {
        switch model.position {
        case .topLeft, .bottomLeft: .leading
        case .bottomCenter: .center
        case .topRight, .bottomRight: .trailing
        }
    }

    private var badgeTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let enterY: CGFloat = model.position.isTop ? -10 : 10
        let exitY: CGFloat = model.position.isTop ? 5 : -5
        return .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.86))
                .combined(with: .offset(y: enterY)),
            removal: .opacity
                .combined(with: .scale(scale: 0.92))
                .combined(with: .offset(y: exitY))
        )
    }
}

struct InputKeyBadgeView: View {
    let badge: InputKeyBadge
    @State private var punch = false

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: badge.label)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(Token.Palette.boneWhite)
                .monospacedDigit()

            if badge.count > 1 {
                Text(verbatim: "×\(badge.count)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(Token.Palette.slateSink)
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(badge.count)))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule(style: .continuous).fill(Token.Palette.amberPin))
                    .transition(.scale(scale: 0.65).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 13)
        .frame(minWidth: 40, minHeight: 38)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Token.Palette.slateSink.opacity(badge.isHeld ? 0.72 : 0.80))
            if badge.isHeld {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Token.Palette.amberPin.opacity(0.08))
            }
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(borderStyle, lineWidth: badge.isHeld ? 1.5 : 1)
        }
        .shadow(color: .black.opacity(0.32), radius: 10, y: 4)
        .scaleEffect(scale)
        .animation(.spring(response: 0.20, dampingFraction: 0.66), value: badge.isHeld)
        .animation(.spring(response: 0.22, dampingFraction: 0.68), value: badge.count)
        .onChange(of: badge.count) { _, newValue in
            guard newValue > 1 else { return }
            withAnimation(.spring(response: 0.14, dampingFraction: 0.55)) {
                punch = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
                    punch = false
                }
            }
        }
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }

    private var scale: CGFloat {
        if punch { return 1.07 }
        return badge.isHeld ? 0.96 : 1.0
    }

    private var borderStyle: AnyShapeStyle {
        if badge.isHeld {
            return AnyShapeStyle(Token.Palette.amberPin.opacity(0.92))
        }
        return AnyShapeStyle(
            LinearGradient(
                colors: [Color.white.opacity(0.24), Color.white.opacity(0.08)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }
}
