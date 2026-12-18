import AppKit

/// `canBecomeKey` must be overridden: `NSWindow` returns `false` for borderless windows, so the panel would never receive keystrokes.
final class KeyPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onResignKey: (() -> Void)?
    var onBecomeKey: (() -> Void)?
    var onKeyEquivalent: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Intercepted here, not in `keyDown`: the `NSHostingView` sees keys first and SwiftUI spends arrow keys on focus navigation.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    /// No main menu (`LSUIElement`), so editing chords are routed here by hand; reached only after `sendEvent` declined the key.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyEquivalent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func becomeKey() {
        super.becomeKey()
        onBecomeKey?()
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    /// Swallows the system beep for keys we deliberately ignore.
    override func noResponder(for eventSelector: Selector) {}
}
