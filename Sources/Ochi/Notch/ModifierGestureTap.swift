import AppKit

/// Until Accessibility trust is granted `tapCreate` returns nil, so `install` is retried whenever another app activates.
@MainActor
final class ModifierGestureTap {
    var onRecord: (() -> Void)?
    var onDraw: (() -> Void)?
    var onVideoRecord: (() -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var isEnabled = false
    private var activationObserver: NSObjectProtocol?
    private var router = ModifierGestureRouter()

    func start() {
        isEnabled = true
        install()
        guard tap == nil, activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.retryInstall() }
        }
    }

    /// Explicit rather than `deinit`: the callback reaches `self` through an unretained pointer, so the tap must be gone before `self` is.
    func stop() {
        isEnabled = false
        removeActivationObserver()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    // MARK: Private

    private func retryInstall() {
        install()
        if tap != nil { removeActivationObserver() }
    }

    private func removeActivationObserver() {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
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
        guard isEnabled, let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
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
