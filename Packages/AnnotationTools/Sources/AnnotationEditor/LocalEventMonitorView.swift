import AppKit
import SwiftUI

/// Installs an `NSEvent` local monitor tied to an `NSView`'s window lifetime.
///
/// The monitor closure captures `self` weakly so AppKit's global local-monitor table can never
/// retain the hosting SwiftUI hierarchy or its `CanvasModel`. Moving the view out of its window
/// or deallocating it synchronously removes the monitor.
struct LocalEventMonitorView: NSViewRepresentable {
    let mask: NSEvent.EventTypeMask
    let handler: @MainActor (NSEvent) -> NSEvent?

    func makeNSView(context: Context) -> LocalEventMonitorNSView {
        let view = LocalEventMonitorNSView(mask: mask, handler: handler)
        return view
    }

    func updateNSView(_ nsView: LocalEventMonitorNSView, context: Context) {
        nsView.update(mask: mask, handler: handler)
    }
}

@MainActor
final class LocalEventMonitorNSView: NSView {
    private var mask: NSEvent.EventTypeMask
    private var handler: (@MainActor (NSEvent) -> NSEvent?)?
    private var activeMask: NSEvent.EventTypeMask = []
    nonisolated(unsafe) private var monitor: Any?

    init(mask: NSEvent.EventTypeMask, handler: @escaping @MainActor (NSEvent) -> NSEvent?) {
        self.mask = mask
        self.handler = handler
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func update(mask: NSEvent.EventTypeMask, handler: @escaping @MainActor (NSEvent) -> NSEvent?) {
        self.handler = handler
        if self.mask != mask {
            self.mask = mask
            if window != nil {
                installMonitor()
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            removeMonitor()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitor()
        } else {
            removeMonitor()
        }
    }

    private func installMonitor() {
        if monitor != nil && activeMask == mask { return }
        removeMonitor()
        activeMask = mask
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, self.window != nil, let handler = self.handler else { return event }
            return handler(event)
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        activeMask = []
    }
}
