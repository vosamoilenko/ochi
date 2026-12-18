import ApplicationServices
import AppKit

@MainActor
enum Permissions {
    static var isTrustedForPasting: Bool {
        !DebugOptions.forceNoAccessibility && AXIsProcessTrusted()
    }

    static func requestPastingTrust() {
        // The literal, not `kAXTrustedCheckOptionPrompt`: that is a mutable global, which strict concurrency rejects.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else { return }
        NSWorkspace.shared.open(url)
    }
}
