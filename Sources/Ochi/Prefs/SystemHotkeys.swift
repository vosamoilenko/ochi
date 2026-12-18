import AppKit
import Foundation

enum SystemHotkeys {
    static func name(matching binding: HotkeyBinding) -> String? {
        decode(current(), matching: binding)
    }

    /// `UserDefaults(suiteName:)` can be empty before the `cfprefsd` cache is warm, so the plist file is the fallback;
    /// it is not primary because the file can lag a write already in the cache.
    static func current() -> [String: Any] {
        if let cached = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
            .dictionary(forKey: "AppleSymbolicHotKeys"), !cached.isEmpty {
            return cached
        }
        let path = ("~/Library/Preferences/com.apple.symbolichotkeys.plist" as NSString)
            .expandingTildeInPath
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
              ) as? [String: Any],
              let hotkeys = plist["AppleSymbolicHotKeys"] as? [String: Any]
        else { return [:] }
        return hotkeys
    }

    static func decode(_ hotkeys: [String: Any], matching binding: HotkeyBinding) -> String? {
        for (id, rawEntry) in hotkeys {
            guard let entry = rawEntry as? [String: Any],
                  (entry["enabled"] as? Bool) == true,
                  let value = entry["value"] as? [String: Any],
                  let parameters = value["parameters"] as? [Any],
                  parameters.count == 3,
                  let keyCode = (parameters[1] as? NSNumber)?.uint32Value,
                  let rawModifiers = (parameters[2] as? NSNumber)?.uint64Value
            else { continue }

            // The plist stores the modifier mask as `NSEvent.ModifierFlags`, not the Carbon mask `HotkeyBinding` uses.
            let modifiers = HotkeyBinding.carbonModifiers(
                from: NSEvent.ModifierFlags(rawValue: UInt(rawModifiers))
            )
            guard keyCode == binding.keyCode, modifiers == binding.modifiers else { continue }

            return names[id] ?? "a macOS system shortcut"
        }
        return nil
    }

    private static let names: [String: String] = [
        "28": "Screenshot: save screen to a file",
        "29": "Screenshot: copy screen to the clipboard",
        "30": "Screenshot: save selection to a file",
        "31": "Screenshot: copy selection to the clipboard",
        "32": "Mission Control",
        "33": "Application windows",
        "34": "Mission Control",
        "35": "Application windows",
        "60": "Select the previous input source",
        "61": "Select the next input source",
        "64": "Spotlight search",
        "70": "Look Up in Dictionary",
        "175": "Do Not Disturb"
    ]
}
