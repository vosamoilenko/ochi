import AppKit

@MainActor
final class HoverMonitor {
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var clickMonitor: Any?
    private var openTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?

    private let openDelay: Duration = .milliseconds(180)
    private let closeDelay: Duration = .milliseconds(320)

    var onMove: ((CGPoint) -> Void)?

    /// Global monitor only: a click on our non-activating panel can still arrive here, so the caller checks the point against the panel.
    var onClickOutside: ((CGPoint) -> Void)?

    func start() {
        stop()
        let handler: @Sendable (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                // `NSEvent.mouseLocation` is global and bottom-left origin, like `NotchGeometry`; `event.locationInWindow` is not usable here.
                self?.onMove?(NSEvent.mouseLocation)
            }
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged],
            handler: handler
        )
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged]
        ) { event in
            handler(event)
            return event
        }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onClickOutside?(NSEvent.mouseLocation) }
        }
    }

    func stop() {
        [globalMonitor, localMonitor, clickMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor)
        globalMonitor = nil
        localMonitor = nil
        clickMonitor = nil
        cancelPending()
    }

    func scheduleOpen(_ action: @escaping @MainActor () -> Void) {
        closeTask?.cancel()
        closeTask = nil
        guard openTask == nil else { return }
        openTask = Task { [weak self, openDelay] in
            try? await Task.sleep(for: openDelay)
            guard !Task.isCancelled else { return }
            // Cleared before the action, which may schedule the next open or close itself.
            self?.openTask = nil
            action()
        }
    }

    func scheduleClose(_ action: @escaping @MainActor () -> Void) {
        openTask?.cancel()
        openTask = nil
        guard closeTask == nil else { return }
        closeTask = Task { [weak self, closeDelay] in
            try? await Task.sleep(for: closeDelay)
            guard !Task.isCancelled else { return }
            // Cleared before the action, which may schedule the next open or close itself.
            self?.closeTask = nil
            action()
        }
    }

    func cancelPending() {
        openTask?.cancel()
        closeTask?.cancel()
        openTask = nil
        closeTask = nil
    }
}
