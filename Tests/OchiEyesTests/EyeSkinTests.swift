import SwiftUI
import Testing

@testable import OchiEyes

/// The band's colour and opacity. Three claims worth pinning, none of them needing a window: a
/// colour survives the round trip through storage, the opacity floor holds, and the strip over
/// the cutout ignores the opacity entirely — that last one is the whole reason `cutoutColor`
/// exists beside `bandColor`.
struct EyeSkinTests {
    @Test func aStoredColourSurvivesTheRoundTrip() {
        for hex: UInt32 in [0x000000, 0xFFFFFF, 0x0D99FF, 0xE0A32E, 0x123456] {
            #expect(Color(hex: hex).hexValue == hex)
        }
    }

    @Test func theBandNeverGoesInvisible() {
        var settings = EyesSettings()
        settings.bandOpacity = 0
        #expect(settings.clamped.bandOpacity == EyesSettings.bandOpacityRange.lowerBound)
        settings.bandOpacity = 4
        #expect(settings.clamped.bandOpacity == 1)
    }

    /// A translucent wing over a solid cutout. Compared as `Color`s rather than as pixels: what
    /// is being held is that the two derivations differ, and differ only in the alpha.
    @Test func theCutoutStaysSolidWhateverTheWingDoes() {
        var settings = EyesSettings()
        settings.bandColorHex = 0x2A1B4D
        settings.bandOpacity = 0.5
        let hex = settings.bandColorHex
        #expect(settings.cutoutColor(hex) == Color(hex: 0x2A1B4D))
        #expect(settings.bandColor(hex) != settings.cutoutColor(hex))
        #expect(settings.bandColor(hex) == Color(hex: 0x2A1B4D).opacity(0.5))
    }

    /// Settings written by a build that had no colour fields still decode, and arrive black on
    /// white — the face nobody tuned looks exactly as it always did.
    @Test func settingsFromAnOlderBuildDecodeToTheOldFace() throws {
        let stored = try JSONSerialization.data(withJSONObject: ["wingWidth": 120])
        let decoded = try JSONDecoder().decode(EyesSettings.self, from: stored)
        #expect(decoded.wingWidth == 120)
        #expect(decoded.bandColorHex == 0x000000)
        #expect(decoded.eyeColorHex == 0xFFFFFF)
        #expect(decoded.bandOpacity == 1)
        // The motion fields that arrived after the first ship decode to their defaults too.
        #expect(decoded.gazeOverdrive == EyesSettings().gazeOverdrive)
        #expect(decoded.rollAmount == 1)
        #expect(decoded.freezeOnInterrupt)
        // And the sleep fields that arrived after those. A face somebody tuned before the sleep
        // existed comes back sleeping on the defaults rather than not at all.
        #expect(decoded.sleepEnabled)
        #expect(decoded.drowsyAfter == 120)
        #expect(decoded.asleepAfter == 600)
        #expect(decoded.dimFloor == EyesSettings().dimFloor)
    }

    /// The two sleep marks share one ramp, so the clamp is not two independent bands: whatever
    /// order the sliders were dragged in, the face cannot be asleep before it is drowsy.
    @Test func theSleepMarksCannotInvert() {
        var settings = EyesSettings()
        settings.drowsyAfter = 900
        settings.asleepAfter = 60
        #expect(settings.clamped.asleepAfter > settings.clamped.drowsyAfter)

        settings.drowsyAfter = -50
        settings.dimFloor = 0
        #expect(settings.clamped.drowsyAfter == EyesSettings.drowsyAfterRange.lowerBound)
        #expect(settings.clamped.dimFloor == EyesSettings.dimFloorRange.lowerBound)
    }

    /// The three numbers reach the reducer as one value, and the curve clamps them a second
    /// time — the settings and the reducer must not be able to disagree about the ramp.
    @Test func theCurveIsDerivedFromTheClampedSettings() {
        var settings = EyesSettings()
        settings.drowsyAfter = 300
        settings.asleepAfter = 900
        settings.dimFloor = 0.4
        let curve = settings.clamped.sleepCurve
        #expect(curve.drowsiness(atIdle: 299) == 0)
        #expect(abs(curve.drowsiness(atIdle: 600) - 0.5) < 1e-9)
        #expect(curve.drowsiness(atIdle: 1000) == 1)
        #expect(curve.dimFloor == 0.4)
    }

    /// The two new motion sliders clamp the way every other band does — a stored value outside
    /// the band would be a face no slider can reproduce.
    @Test func theMotionSlidersClamp() {
        var settings = EyesSettings()
        settings.gazeOverdrive = 9
        settings.rollAmount = -3
        #expect(settings.clamped.gazeOverdrive == EyesSettings.gazeOverdriveRange.upperBound)
        #expect(settings.clamped.rollAmount == 0)
    }
}
