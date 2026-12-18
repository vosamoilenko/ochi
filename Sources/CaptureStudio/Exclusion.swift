import AppKit
import ScreenCaptureKit

protocol StudioOwned: NSWindow {}

extension FloatingPanel: StudioOwned {}
extension StudioWindow: StudioOwned {}

@MainActor
enum Exclusion {
    static var windowIDs: Set<CGWindowID> {
        Set(NSApp.windows.compactMap { window in
            guard window is StudioOwned, window.windowNumber > 0 else { return nil }
            return CGWindowID(exactly: window.windowNumber)
        })
    }

    static func filter(display: SCDisplay, in content: SCShareableContent) -> SCContentFilter {
        let ids = windowIDs
        return SCContentFilter(display: display, excludingWindows: content.windows.filter { ids.contains($0.windowID) })
    }
}
