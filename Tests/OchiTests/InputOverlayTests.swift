import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing

@testable import Ochi

@Suite struct InputOverlaySettingsTests {
    @Test func modeActivationMatchesOffRecordingAndAlways() {
        #expect(InputOverlayMode.off.isActive(isScreenRecording: false) == false)
        #expect(InputOverlayMode.off.isActive(isScreenRecording: true) == false)

        #expect(InputOverlayMode.recording.isActive(isScreenRecording: false) == false)
        #expect(InputOverlayMode.recording.isActive(isScreenRecording: true) == true)

        #expect(InputOverlayMode.always.isActive(isScreenRecording: false) == true)
        #expect(InputOverlayMode.always.isActive(isScreenRecording: true) == true)
    }

    @Test func settingsDoNotListenWhenBothVisualsAreDisabled() {
        let settings = InputOverlaySettings(mode: .always, showsKeys: false, showsClicks: false)
        #expect(settings.shouldListen(isScreenRecording: true) == false)
        #expect(settings.shouldListen(isScreenRecording: false) == false)
    }

    @Test func decodingSurvivesMissingFields() throws {
        let partial = Data(#"{"mode":"always"}"#.utf8)
        let decoded = try JSONDecoder().decode(InputOverlaySettings.self, from: partial)
        #expect(decoded.mode == .always)
        #expect(decoded.showsKeys == true)
        #expect(decoded.showsClicks == true)
        #expect(decoded.position == .bottomRight)
    }
}

@Suite struct InputOverlayGeometryTests {
    @Test func convertsQuartzCoordinatesToAppKitAcrossDisplays() {
        // Primary display 1440x900: CG top-left (100, 50) -> AppKit (100, 850)
        #expect(
            InputOverlayGeometry.cocoaPoint(fromCG: CGPoint(x: 100, y: 50), primaryHeight: 900)
                == CGPoint(x: 100, y: 850)
        )
        // Secondary display above primary: CG y = -100 -> AppKit y = 1000
        #expect(
            InputOverlayGeometry.cocoaPoint(fromCG: CGPoint(x: 200, y: -100), primaryHeight: 900)
                == CGPoint(x: 200, y: 1000)
        )
    }

    @Test func positionsHudInEverySupportedAnchor() {
        let frame = CGRect(x: 0, y: 40, width: 1440, height: 860)
        let size = CGSize(width: 480, height: 80)

        #expect(
            InputOverlayGeometry.hudOrigin(for: frame, hudSize: size, position: .topLeft, edgeInset: 24)
                == CGPoint(x: 24, y: 796)
        )
        #expect(
            InputOverlayGeometry.hudOrigin(for: frame, hudSize: size, position: .topRight, edgeInset: 24)
                == CGPoint(x: 936, y: 796)
        )
        #expect(
            InputOverlayGeometry.hudOrigin(for: frame, hudSize: size, position: .bottomLeft, edgeInset: 24)
                == CGPoint(x: 24, y: 64)
        )
        #expect(
            InputOverlayGeometry.hudOrigin(for: frame, hudSize: size, position: .bottomCenter, edgeInset: 24)
                == CGPoint(x: 480, y: 64)
        )
        #expect(
            InputOverlayGeometry.hudOrigin(for: frame, hudSize: size, position: .bottomRight, edgeInset: 24)
                == CGPoint(x: 936, y: 64)
        )
    }
}

@Suite struct InputKeyFormatterTests {
    @Test func stripsImplicitFunctionFlagFromArrowAndFunctionKeys() {
        #expect(
            InputKeyFormatter.keyLabel(
                keyCode: UInt16(kVK_RightArrow),
                characters: "\u{F703}",
                modifiers: [.function]
            ) == "→"
        )
        #expect(
            InputKeyFormatter.keyLabel(
                keyCode: UInt16(kVK_F5),
                characters: nil,
                modifiers: [.function, .command]
            ) == "⌘F5"
        )
    }

    @Test func formatsChordsInCanonicalModifierOrder() {
        #expect(
            InputKeyFormatter.keyLabel(
                keyCode: UInt16(kVK_ANSI_K),
                characters: "k",
                modifiers: [.command, .option]
            ) == "⌥⌘K"
        )
        #expect(
            InputKeyFormatter.keyLabel(
                keyCode: UInt16(kVK_ANSI_4),
                characters: "4",
                modifiers: [.control, .option, .shift]
            ) == "⌃⌥⇧4"
        )
    }

    @Test func formatsModifierClicks() {
        #expect(
            InputKeyFormatter.modifierClickLabel(modifiers: [.command], button: .left) == "⌘ Click"
        )
        #expect(
            InputKeyFormatter.modifierClickLabel(modifiers: [.control], button: .right)
                == "⌃ Right Click"
        )
    }
}

@Suite struct InputOverlayStateTests {
    @Test func doubleControlTapShowsCoalescedCountAndSettles() {
        var state = InputOverlayState()

        state.handle(.flagsChanged(keyCode: UInt16(kVK_Control), modifiers: [.control], capsLock: false, at: 0.0))
        #expect(state.badges.count == 1)
        #expect(state.badges[0].label == "⌃")
        #expect(state.badges[0].count == 1)
        #expect(state.badges[0].isHeld == true)

        state.handle(.flagsChanged(keyCode: UInt16(kVK_Control), modifiers: [], capsLock: false, at: 0.08))
        #expect(state.badges.count == 1)
        #expect(state.badges[0].isHeld == false)

        state.handle(.flagsChanged(keyCode: UInt16(kVK_Control), modifiers: [.control], capsLock: false, at: 0.22))
        #expect(state.badges.count == 1)
        #expect(state.badges[0].label == "⌃")
        #expect(state.badges[0].count == 2)
        #expect(state.badges[0].isHeld == true)

        state.handle(.flagsChanged(keyCode: UInt16(kVK_Control), modifiers: [], capsLock: false, at: 0.30))
        #expect(state.badges.count == 1)
        #expect(state.badges[0].label == "⌃")
        #expect(state.badges[0].count == 2)
        #expect(state.badges[0].isHeld == false)
    }

    @Test func chordPromotesPendingModifierWithoutStrayBadges() {
        var state = InputOverlayState()

        state.handle(.flagsChanged(keyCode: UInt16(kVK_Option), modifiers: [.option], capsLock: false, at: 0.0))
        state.handle(.flagsChanged(keyCode: UInt16(kVK_Command), modifiers: [.option, .command], capsLock: false, at: 0.05))
        #expect(state.badges.map(\.label) == ["⌥⌘"])

        state.handle(.keyDown(keyCode: UInt16(kVK_ANSI_K), characters: "k", modifiers: [.option, .command], isRepeat: false, isSecure: false, at: 0.10))
        #expect(state.badges.map(\.label) == ["⌥⌘K"])
        #expect(state.badges[0].isHeld == true)

        // Releasing ⌘ then ⌥ must not spawn a trailing ⌥ badge.
        state.handle(.flagsChanged(keyCode: UInt16(kVK_Command), modifiers: [.option], capsLock: false, at: 0.16))
        state.handle(.flagsChanged(keyCode: UInt16(kVK_Option), modifiers: [], capsLock: false, at: 0.20))
        #expect(state.badges.map(\.label) == ["⌥⌘K"])
        #expect(state.badges[0].isHeld == false)
    }

    @Test func modifierTapFollowedByChordPreservesTheInitialTap() {
        var state = InputOverlayState()

        // Tap Control once.
        state.handle(.flagsChanged(keyCode: UInt16(kVK_Control), modifiers: [.control], capsLock: false, at: 0.0))
        state.handle(.flagsChanged(keyCode: UInt16(kVK_Control), modifiers: [], capsLock: false, at: 0.06))
        // Press Control again, then press C instead of releasing.
        state.handle(.flagsChanged(keyCode: UInt16(kVK_Control), modifiers: [.control], capsLock: false, at: 0.20))
        state.handle(.keyDown(keyCode: UInt16(kVK_ANSI_C), characters: "c", modifiers: [.control], isRepeat: false, isSecure: false, at: 0.26))
        state.handle(.flagsChanged(keyCode: UInt16(kVK_Control), modifiers: [], capsLock: false, at: 0.32))

        #expect(state.badges.map(\.label) == ["⌃", "⌃C"])
        #expect(state.badges.map(\.count) == [1, 1])
    }

    @Test func sequentialChordsWhileHoldingModifierHighlightOnlyTheLatest() {
        var state = InputOverlayState()

        state.handle(.flagsChanged(keyCode: UInt16(kVK_Control), modifiers: [.control], capsLock: false, at: 0.0))
        state.handle(.keyDown(keyCode: UInt16(kVK_ANSI_A), characters: "a", modifiers: [.control], isRepeat: false, isSecure: false, at: 0.05))
        state.handle(.keyDown(keyCode: UInt16(kVK_ANSI_E), characters: "e", modifiers: [.control], isRepeat: false, isSecure: false, at: 0.12))

        #expect(state.badges.map(\.label) == ["⌃A", "⌃E"])
        #expect(state.badges.map(\.isHeld) == [false, true])

        state.handle(.flagsChanged(keyCode: UInt16(kVK_Control), modifiers: [], capsLock: false, at: 0.20))
        #expect(state.badges.map(\.isHeld) == [false, false])
    }

    @Test func modifierClickShowsBothClickRippleAndHudBadge() {
        var state = InputOverlayState()

        state.handle(.flagsChanged(keyCode: UInt16(kVK_Command), modifiers: [.command], capsLock: false, at: 0.0))
        let ripple = state.handle(.mouseDown(
            button: .left,
            location: CGPoint(x: 320, y: 480),
            clickCount: 1,
            modifiers: [.command],
            at: 0.08
        ))
        state.handle(.flagsChanged(keyCode: UInt16(kVK_Command), modifiers: [], capsLock: false, at: 0.15))

        #expect(ripple?.button == .left)
        #expect(ripple?.location == CGPoint(x: 320, y: 480))
        #expect(state.badges.map(\.label) == ["⌘ Click"])
        #expect(state.badges[0].isHeld == false)
    }

    @Test func bareClickProducesRippleWithoutClutteringKeyHud() {
        var state = InputOverlayState()

        let ripple = state.handle(.mouseDown(
            button: .right,
            location: CGPoint(x: 500, y: 200),
            clickCount: 2,
            modifiers: [],
            at: 1.0
        ))

        #expect(ripple?.button == .right)
        #expect(ripple?.clickCount == 2)
        #expect(state.badges.isEmpty)
    }

    @Test func secureInputSuppressesKeystrokes() {
        var state = InputOverlayState()

        state.handle(.flagsChanged(keyCode: UInt16(kVK_Shift), modifiers: [.shift], capsLock: false, at: 0.0))
        state.handle(.keyDown(keyCode: UInt16(kVK_ANSI_S), characters: "s", modifiers: [.shift], isRepeat: false, isSecure: true, at: 0.05))
        state.handle(.flagsChanged(keyCode: UInt16(kVK_Shift), modifiers: [], capsLock: false, at: 0.10))

        #expect(state.badges.isEmpty)
    }

    @Test func keyRepeatCoalescesAndTrailIsCapped() {
        var state = InputOverlayState()

        state.handle(.keyDown(keyCode: UInt16(kVK_Delete), characters: nil, modifiers: [], isRepeat: false, isSecure: false, at: 0.0))
        state.handle(.keyDown(keyCode: UInt16(kVK_Delete), characters: nil, modifiers: [], isRepeat: true, isSecure: false, at: 0.3))
        state.handle(.keyDown(keyCode: UInt16(kVK_Delete), characters: nil, modifiers: [], isRepeat: true, isSecure: false, at: 0.4))
        #expect(state.badges.count == 1)
        #expect(state.badges[0].label == "⌫")
        #expect(state.badges[0].count == 3)

        let keys: [(Int, String)] = [
            (kVK_ANSI_A, "a"), (kVK_ANSI_B, "b"), (kVK_ANSI_C, "c"),
            (kVK_ANSI_D, "d"), (kVK_ANSI_E, "e"), (kVK_ANSI_F, "f")
        ]
        for (idx, pair) in keys.enumerated() {
            state.handle(.keyDown(
                keyCode: UInt16(pair.0),
                characters: pair.1,
                modifiers: [],
                isRepeat: false,
                isSecure: false,
                at: 0.5 + Double(idx) * 0.05
            ))
        }
        #expect(state.badges.count == InputOverlayState.maxBadges)
        #expect(state.badges.map(\.label) == ["B", "C", "D", "E", "F"])
    }

    @Test func expiredBadgesPruneCleanly() {
        var state = InputOverlayState()

        state.handle(.keyDown(keyCode: UInt16(kVK_Space), characters: " ", modifiers: [], isRepeat: false, isSecure: false, at: 1.0))
        #expect(state.nextExpiryDelay(at: 1.5) == InputOverlayState.dwellDuration - 0.5)

        let changedBefore = state.prune(at: 2.0)
        #expect(changedBefore == false)
        #expect(state.badges.count == 1)

        let changedAfter = state.prune(at: 1.0 + InputOverlayState.dwellDuration + 0.01)
        #expect(changedAfter == true)
        #expect(state.badges.isEmpty)
        #expect(state.nextExpiryDelay(at: 3.0) == nil)
    }

    @Test func respectsShowsKeysAndShowsClicksFlags() {
        var state = InputOverlayState()

        state.handle(
            .keyDown(keyCode: UInt16(kVK_ANSI_A), characters: "a", modifiers: [], isRepeat: false, isSecure: false, at: 0.0),
            showsKeys: false,
            showsClicks: true
        )
        #expect(state.badges.isEmpty)

        let suppressedRipple = state.handle(
            .mouseDown(button: .left, location: .zero, clickCount: 1, modifiers: [], at: 0.1),
            showsKeys: true,
            showsClicks: false
        )
        #expect(suppressedRipple == nil)
    }
}
