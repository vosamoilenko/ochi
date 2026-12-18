import Carbon.HIToolbox
import Foundation
import Testing

@testable import Ochi

@Suite struct SystemHotkeysTests {
    /// keyCode 49 is `kVK_Space`, and 1048576 is `NSEvent.ModifierFlags.command`.
    static func spotlightEntry(enabled: Bool = true) -> [String: Any] {
        [
            "64": [
                "enabled": enabled,
                "value": [
                    "parameters": [65535, 49, 1_048_576],
                    "type": "standard"
                ] as [String: Any]
            ] as [String: Any]
        ]
    }

    static let spotlightChord = HotkeyBinding(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(cmdKey),
        label: "space"
    )

    @Test func aFixtureMatchingSpotlightIsFoundAndNamed() {
        let name = SystemHotkeys.decode(Self.spotlightEntry(), matching: Self.spotlightChord)
        #expect(name == "Spotlight search")
    }

    @Test func aDisabledEntryIsNotFound() {
        let name = SystemHotkeys.decode(
            Self.spotlightEntry(enabled: false), matching: Self.spotlightChord
        )
        #expect(name == nil)
    }

    @Test func anUnknownIdDegradesToTheGenericName() {
        let hotkeys: [String: Any] = [
            "999": [
                "enabled": true,
                "value": [
                    "parameters": [65535, 49, 1_048_576],
                    "type": "standard"
                ] as [String: Any]
            ] as [String: Any]
        ]
        let name = SystemHotkeys.decode(hotkeys, matching: Self.spotlightChord)
        #expect(name == "a macOS system shortcut")
    }

    @Test func aMalformedParametersArrayIsIgnoredNotTrapped() {
        let shapes: [[String: Any]] = [
            ["64": ["enabled": true, "value": ["parameters": [262_144, 9_223_372_036_854_775_807]]]],
            ["64": ["enabled": true, "value": ["parameters": ["nope", "nope", "nope"]]]],
            ["64": ["enabled": true, "value": ["type": "standard"]]],
            ["64": ["enabled": true]],
            ["64": "garbage"]
        ]
        for hotkeys in shapes {
            let name = SystemHotkeys.decode(hotkeys, matching: Self.spotlightChord)
            #expect(name == nil)
        }
    }

    @Test func aNonMatchingEnabledEntryIsIgnored() {
        let notSpotlight = HotkeyBinding(
            keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | optionKey), label: nil
        )
        let name = SystemHotkeys.decode(Self.spotlightEntry(), matching: notSpotlight)
        #expect(name == nil)
    }

    @Test func inputSourceSwitchingModifiersDecodeAsControlNotCarbonControlKey() {
        // 262144 is `NSEvent.ModifierFlags.control`, not Carbon's `controlKey`.
        let hotkeys: [String: Any] = [
            "60": [
                "enabled": true,
                "value": [
                    "parameters": [32, 49, 262_144],
                    "type": "standard"
                ] as [String: Any]
            ] as [String: Any]
        ]
        let binding = HotkeyBinding(
            keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey), label: "space"
        )
        let name = SystemHotkeys.decode(hotkeys, matching: binding)
        #expect(name == "Select the previous input source")
    }
}
