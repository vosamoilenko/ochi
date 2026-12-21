import AppKit

/// A hover-opened panel never takes key, so its keys come from a `CGEvent` tap: `NSEvent` global monitors cannot consume events.
/// Needs Accessibility trust; without it `tapCreate` returns nil.
@MainActor
final class HoverKeyTap {
    var onKeyDown: ((KeyStroke) -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var isEnabled = false
    /// Key-ups of swallowed presses are swallowed too: an unpaired `keyUp` makes text views cancel their key-repeat state.
    private var claimedKeyCodes: Set<UInt16> = []
    private var didLogFailure = false

    /// Explicit rather than `deinit`: the callback reaches `self` through an unretained pointer, so the tap must be removed while `self` is alive.
    func stop() {
        setEnabled(false)
        teardownTap()
    }

    func setEnabled(_ enabled: Bool) {
        if enabled == isEnabled {
            if !enabled { return }
            if let tap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) { return }
        }
        isEnabled = enabled
        guard enabled else {
            claimedKeyCodes.removeAll()
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            return
        }
        ensureEnabledTap()
    }

    // MARK: Private

    private func teardownTap() {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            self.source = nil
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
    }

    private func ensureEnabledTap() {
        if let tap, !CFMachPortIsValid(tap) {
            teardownTap()
        }
        if tap == nil { install() }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
            if !CGEvent.tapIsEnabled(tap: tap) {
                teardownTap()
                install()
                if let rebuilt = self.tap {
                    CGEvent.tapEnable(tap: rebuilt, enable: true)
                }
            }
        }
    }

    private func install() {
        // Checked at the moment of use, never cached: macOS revokes trust on every rebuild.
        guard Permissions.isTrustedForPasting else {
            logFailureOnce("Accessibility not granted")
            return
        }

        // Unretained: retaining here would make the tap and its owner immortal; `stop()` removes the tap.
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            // `.defaultTap` is required to swallow events; `.listenOnly` cannot.
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue)
                | CGEventMask(1 << CGEventType.keyUp.rawValue),
            callback: Self.callback,
            userInfo: context
        ) else {
            logFailureOnce("tapCreate refused")
            return
        }

        // The main run loop specifically: the callback's `MainActor.assumeIsolated` is only sound because of it.
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

        self.tap = tap
        self.source = source
    }

    private func logFailureOnce(_ reason: String) {
        guard !didLogFailure else { return }
        didLogFailure = true
        NSLog("HoverKeyTap: keys for a hover-opened panel are unavailable — \(reason)")
    }

    /// `CGEvent` is not `Sendable`, so it is turned into a `KeyStroke` outside `assumeIsolated` and only a `Bool` comes back.
    private static let callback: CGEventTapCallBack = { _, type, event, context in
        let passthrough = Unmanaged.passUnretained(event)
        guard let context else { return passthrough }
        let tap = Unmanaged<HoverKeyTap>.fromOpaque(context).takeUnretainedValue()

        // The system disables a tap whose callback was too slow and never re-enables it on its own.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            MainActor.assumeIsolated { tap.reenable() }
            return passthrough
        }

        guard type == .keyDown || type == .keyUp, let stroke = KeyStroke(event) else {
            return passthrough
        }
        let consumed = MainActor.assumeIsolated {
            type == .keyDown ? tap.handle(stroke) : tap.handleUp(stroke)
        }
        return consumed ? nil : passthrough
    }

    private func reenable() {
        guard isEnabled else { return }
        ensureEnabledTap()
    }

    private func handle(_ stroke: KeyStroke) -> Bool {
        let consumed = onKeyDown?(stroke) == true
        if consumed { claimedKeyCodes.insert(stroke.keyCode) }
        return consumed
    }

    private func handleUp(_ stroke: KeyStroke) -> Bool {
        claimedKeyCodes.remove(stroke.keyCode) != nil
    }
}
