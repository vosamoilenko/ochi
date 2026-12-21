import AppKit
import Carbon.HIToolbox

/// Listen-only global input monitor for the on-screen click and keystroke overlay.
/// Until Accessibility trust is granted `tapCreate` returns nil, so `install` retries on app activation,
/// wake, and session switches. Those same notifications also recover taps disabled or invalidated by WindowServer.
@MainActor
final class InputOverlayMonitor {
    var onEvent: ((InputOverlayEvent) -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var isEnabled = false
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var wakeRecheckTask: Task<Void, Never>?

    var isInstalled: Bool { tap != nil }

    func start() {
        isEnabled = true
        ensureHealthy()
        installLifecycleObserversIfNeeded()
    }

    /// Explicit rather than `deinit`: the callback reaches `self` through an unretained pointer.
    func stop() {
        isEnabled = false
        wakeRecheckTask?.cancel()
        wakeRecheckTask = nil
        removeLifecycleObservers()
        teardownTap()
    }

    func retryInstallIfNeeded() {
        guard isEnabled else { return }
        ensureHealthy()
    }

    func ensureHealthy() {
        guard isEnabled else { return }
        if let tap {
            if !CFMachPortIsValid(tap) {
                teardownTap()
                install()
                return
            }
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                if !CGEvent.tapIsEnabled(tap: tap) {
                    teardownTap()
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
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        source = nil
    }

    private func install() {
        guard tap == nil, Permissions.isTrustedForPasting else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let mask: CGEventMask =
            CGEventMask(1 << CGEventType.flagsChanged.rawValue)
            | CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.rightMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.otherMouseDown.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: Self.callback,
            userInfo: context
        ) else {
            NSLog("InputOverlayMonitor: tapCreate refused")
            return
        }
        // Main run loop specifically: makes `MainActor.assumeIsolated` in the callback sound.
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
    }

    private static let callback: CGEventTapCallBack = { _, type, event, context in
        let passthrough = Unmanaged.passUnretained(event)
        guard let context else { return passthrough }
        let owner = Unmanaged<InputOverlayMonitor>.fromOpaque(context).takeUnretainedValue()

        // The system disables a tap after one slow callback and never re-enables it on its own.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            MainActor.assumeIsolated { owner.reenable() }
            return passthrough
        }

        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .flagsChanged:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let modifiers = InputModifiers(cgFlags: event.flags)
            let capsLock = event.flags.contains(.maskAlphaShift)
            MainActor.assumeIsolated {
                owner.onEvent?(.flagsChanged(
                    keyCode: keyCode,
                    modifiers: modifiers,
                    capsLock: capsLock,
                    at: now
                ))
            }

        case .keyDown:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let modifiers = InputModifiers(cgFlags: event.flags)
            let isSecure = IsSecureEventInputEnabled()
            let characters = isSecure ? nil : NSEvent(cgEvent: event)?.charactersIgnoringModifiers
            MainActor.assumeIsolated {
                owner.onEvent?(.keyDown(
                    keyCode: keyCode,
                    characters: characters,
                    modifiers: modifiers,
                    isRepeat: isRepeat,
                    isSecure: isSecure,
                    at: now
                ))
            }

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let button: InputMouseButton = switch type {
            case .leftMouseDown: .left
            case .rightMouseDown: .right
            default: .other
            }
            let clickCount = max(1, Int(event.getIntegerValueField(.mouseEventClickState)))
            let modifiers = InputModifiers(cgFlags: event.flags)
            let cgLocation = event.location
            MainActor.assumeIsolated {
                let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
                let location = InputOverlayGeometry.cocoaPoint(
                    fromCG: cgLocation,
                    primaryHeight: primaryHeight
                )
                owner.onEvent?(.mouseDown(
                    button: button,
                    location: location,
                    clickCount: clickCount,
                    modifiers: modifiers,
                    at: now
                ))
            }

        default:
            break
        }
        return passthrough
    }

    private func reenable() {
        ensureHealthy()
    }
}
