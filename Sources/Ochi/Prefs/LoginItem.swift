import AppKit
import ServiceManagement

@MainActor
enum LoginItem {
    static var isSupported: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    static var isEnabled: Bool {
        guard isSupported else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        guard isSupported else {
            NSLog("LoginItem: not running from an app bundle — ignoring")
            return false
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("LoginItem: could not \(enabled ? "register" : "unregister") — \(error)")
        }
        return isEnabled
    }

    static func reconcile(into preferences: Preferences) {
        let actual = isEnabled
        if preferences.launchAtLogin != actual { preferences.launchAtLogin = actual }
    }
}
