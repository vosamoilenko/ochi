import AppKit

/// Tracks explicit fade-out intent per window so an `orderFrontFading()` right after `orderOutFading()`
/// never short-circuits while `alphaValue` still reads `1`, and a stale fade-out completion cannot hide a re-shown window.
@MainActor
private enum WindowFadeState {
    private static let fadingOut = NSMapTable<NSWindow, NSNumber>.weakToStrongObjects()

    static func isFadingOut(_ window: NSWindow) -> Bool {
        fadingOut.object(forKey: window)?.boolValue == true
    }

    static func setFadingOut(_ value: Bool, for window: NSWindow) {
        if value {
            fadingOut.setObject(true, forKey: window)
        } else {
            fadingOut.removeObject(forKey: window)
        }
    }
}

extension NSWindow {
    var isFadingOut: Bool { WindowFadeState.isFadingOut(self) }

    func orderFrontFading() {
        let wasFadingOut = WindowFadeState.isFadingOut(self)
        WindowFadeState.setFadingOut(false, for: self)
        guard !isVisible || alphaValue < 1 || wasFadingOut else { return }
        guard !Motion.reduceMotion else {
            alphaValue = 1
            orderFrontRegardless()
            return
        }
        if !isVisible { alphaValue = 0 }
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.windowFade
            animator().alphaValue = 1
        }
    }

    func orderOutFading() {
        guard isVisible, !Motion.reduceMotion else {
            WindowFadeState.setFadingOut(false, for: self)
            orderOut(nil)
            return
        }
        WindowFadeState.setFadingOut(true, for: self)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.windowFade
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, WindowFadeState.isFadingOut(self), self.alphaValue == 0 else { return }
                WindowFadeState.setFadingOut(false, for: self)
                self.orderOut(nil)
            }
        }
    }
}
