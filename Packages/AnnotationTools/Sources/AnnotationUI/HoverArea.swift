import AppKit
import SwiftUI

extension View {
    /// `onHover` that also answers in a non-activating panel over someone else's app. Hover events
    /// do not arrive there, so in such a panel the pointer's position is read on a timer instead.
    public func onHoverAlways(_ action: @escaping (Bool) -> Void) -> some View {
        overlay { HoverArea(action: action).allowsHitTesting(false) }
    }
}

private struct HoverArea: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context: Context) -> HoverAreaView { HoverAreaView() }
    func updateNSView(_ view: HoverAreaView, context: Context) { view.action = action }
    static func dismantleNSView(_ view: HoverAreaView, coordinator: ()) { view.stopPolling() }
}

private final class HoverAreaView: NSView {
    var action: (Bool) -> Void = { _ in }
    private var isInside = false
    private var timer: Timer?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopPolling()
        guard let window, window.styleMask.contains(.nonactivatingPanel) else { return }
        let timer = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) { report(true) }
    override func mouseExited(with event: NSEvent) { report(false) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        guard let window, window.isVisible else { return report(false) }
        report(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    private func report(_ inside: Bool) {
        guard inside != isInside else { return }
        isInside = inside
        action(inside)
    }
}
