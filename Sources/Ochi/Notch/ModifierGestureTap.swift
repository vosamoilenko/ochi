import AppKit

/// Until Accessibility trust is granted `tapCreate` returns nil, so `install` is retried on app activation,
/// wake, and session switches. Those same notifications also recover taps disabled or invalidated by WindowServer.
@MainActor
final class ModifierGestureTap {
    var onRecord: (() -> Void)?
    var onDraw: (() -> Void)?
    var onVideoRecord: (() -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var isEnabled = false
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var wakeRecheckTask: Task<Void, Never>?
    private var router = ModifierGestureRouter()

    func start() {
        isEnabled = true
        ensureHealthy()
        installLifecycleObserversIfNeeded()
    }

    /// Explicit rather than `deinit`: the callback reaches `self` through an unretained pointer, so the tap must be gone before `self` is.
    func stop() {
        isEnabled = false
        wakeRecheckTask?.cancel()
        wakeRecheckTask = nil
        removeLifecycleObservers()
        teardownTap()
        router.reset()
    }

    func ensureHealthy() {
        guard isEnabled else { return }
        if let tap {
            if !CFMachPortIsValid(tap) {
                teardownTap()
                router.reset()
                install()
                return
            }
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                if !CGEvent.tapIsEnabled(tap: tap) {
                    teardownTap()
                    router.reset()
                    install()
                }
            }
            return
        }
        install()
    }

    // MARK: Private

    private func installLifecycleObserversIfNeeded() {
        guard lifecycleObservers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let wakeNames: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ]
        for name in wakeNames {
            lifecycleObservers.append(
                ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.recoverAfterWake() }
                }
            )
        }
        lifecycleObservers.append(
            ws.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.ensureHealthy() }
            }
        )
    }

    private func removeLifecycleObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        for observer in lifecycleObservers {
            ws.removeObserver(observer)
        }
        lifecycleObservers.removeAll()
    }

    private func recoverAfterWake() {
        guard isEnabled else { return }
        router.reset()
        ensureHealthy()
        wakeRecheckTask?.cancel()
        wakeRecheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.ensureHealthy()
        }
    }

    private func teardownTap() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func install() {
        guard tap == nil, Permissions.isTrustedForPasting else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(1 << CGEventType.flagsChanged.rawValue)
                | CGEventMask(1 << CGEventType.keyDown.rawValue)
                | CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
                | CGEventMask(1 << CGEventType.rightMouseDown.rawValue)
                | CGEventMask(1 << CGEventType.otherMouseDown.rawValue),
            callback: Self.callback,
            userInfo: context
        ) else {
            NSLog("ModifierGestureTap: tapCreate refused")
            return
        }
        // The main run loop, which is what makes `assumeIsolated` in the callback sound.
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
    }

    private static let callback: CGEventTapCallBack = { _, type, event, context in
        let passthrough = Unmanaged.passUnretained(event)
        guard let context else { return passthrough }
        let owner = Unmanaged<ModifierGestureTap>.fromOpaque(context).takeUnretainedValue()

        // The system disables a tap after one slow callback and never re-enables it on its own.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            MainActor.assumeIsolated { owner.reenable() }
            return passthrough
        }

        switch type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let flags = event.flags
            MainActor.assumeIsolated { owner.router.handleInterruption(flags: flags) }
        case .flagsChanged:
            let flags = event.flags
            let now = ProcessInfo.processInfo.systemUptime
            MainActor.assumeIsolated { owner.dispatch(flags, at: now) }
        default:
            return passthrough
        }
        return passthrough
    }

    private func reenable() {
        ensureHealthy()
    }

    private func dispatch(_ flags: CGEventFlags, at now: TimeInterval) {
        for action in router.handleFlags(flags, at: now) {
            switch action {
            case .dictate: onRecord?()
            case .draw: onDraw?()
            case .videoRecord: onVideoRecord?()
            }
        }
    }
}
