import Foundation

enum DebugOptions {
    static var startExpanded: Bool {
        ProcessInfo.processInfo.environment["NOTCH_START_EXPANDED"] == "1"
    }

    static var forceNoAccessibility: Bool {
        ProcessInfo.processInfo.environment["NOTCH_FORCE_NO_AX"] == "1"
    }

    static var openSettings: Bool {
        ProcessInfo.processInfo.environment["NOTCH_OPEN_SETTINGS"] == "1"
    }

    static var initialSettingsTab: SettingsView.Tab {
        ProcessInfo.processInfo.environment["NOTCH_SETTINGS_TAB"]
            .flatMap(SettingsView.Tab.init(rawValue:)) ?? .general
    }

    static var storeDirectory: URL? {
        guard let raw = ProcessInfo.processInfo.environment["NOTCH_STORE_DIR"], !raw.isEmpty
        else { return nil }
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
    }

    static var seedFixture: Bool {
        ProcessInfo.processInfo.environment["NOTCH_SEED_FIXTURE"] == "1" && storeDirectory != nil
    }

    static var seedLeavesBacklog: Bool {
        ProcessInfo.processInfo.environment["NOTCH_SEED_NO_STAMP"] == "1"
    }

    static var cardScale: Double? {
        guard let raw = ProcessInfo.processInfo.environment["NOTCH_CARD_SCALE"],
              let value = Double(raw)
        else { return nil }
        let range = ShelfSettings.cardScaleRange
        return min(max(value, range.lowerBound), range.upperBound)
    }

    static var fixtureCopies: Int {
        guard let raw = ProcessInfo.processInfo.environment["NOTCH_SEED_FIXTURE_COPIES"],
              let value = Int(raw)
        else { return 1 }
        return min(max(value, 1), 40)
    }

    static var initialFilter: ClipFilter {
        guard let raw = ProcessInfo.processInfo.environment["NOTCH_INITIAL_FILTER"],
              let filter = ClipFilter(rawValue: raw)
        else { return .recent }
        return filter
    }
}
