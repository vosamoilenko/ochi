import Foundation
import Testing

@testable import Ochi

@Suite struct PanelPaddingTests {
    @Test func oneAtRestIsTheReferenceInset() {
        let glass = GlassSettings()
        #expect(glass.paddingTop == Token.Metric.panelPaddingTop)
        #expect(glass.paddingHorizontal == Token.Metric.panelPaddingHorizontal)
        #expect(glass.paddingBottom == Token.Metric.panelPaddingBottom)
    }

    @Test func zeroIsNoInsetAtAll() {
        var glass = GlassSettings()
        glass.panelPadding = 0
        #expect(glass.paddingTop == 0)
        #expect(glass.paddingHorizontal == 0)
        #expect(glass.paddingBottom == 0)
    }

    @Test func theInsetsScaleTogetherAndStayWholePoints() {
        var glass = GlassSettings()
        glass.panelPadding = 1.5
        #expect(glass.paddingTop == 15)
        #expect(glass.paddingHorizontal == 18)
        #expect(glass.paddingBottom == 18)
        #expect(glass.paddingTop < glass.paddingHorizontal)
    }

    @Test func aSliderCannotStoreAnInsetOutsideTheRange() {
        var glass = GlassSettings()
        glass.panelPadding = 99
        #expect(glass.clamped.panelPadding == GlassSettings.paddingRange.upperBound)
        glass.panelPadding = -4
        #expect(glass.clamped.panelPadding == GlassSettings.paddingRange.lowerBound)
    }

    @Test func theInsetIsPartOfThePanelHeight() {
        let reference = Token.Metric.panelHeight(shelfHeight: 200)
        var glass = GlassSettings()
        glass.panelPadding = 0
        let bare = Token.Metric.panelHeight(
            shelfHeight: 200,
            paddingTop: glass.paddingTop,
            paddingBottom: glass.paddingBottom
        )
        #expect(reference - bare == Token.Metric.panelPaddingTop + Token.Metric.panelPaddingBottom)
    }

    @Test func aShellStoredBeforePaddingExistedStillDecodes() throws {
        let legacy = """
        {"material":"regular","isInteractive":true,"tint":"amber","tintStrength":0.3,
         "scrimTop":0.9,"scrimBottom":0.1,"fadeStart":0.4,"fadeEnd":0.8,
         "seamOffset":6,"rimStrength":0.3,"cornerRadius":30,"flare":12}
        """
        let glass = try JSONDecoder().decode(GlassSettings.self, from: Data(legacy.utf8))

        #expect(glass.material == .regular)
        #expect(glass.isInteractive)
        #expect(glass.tint == .amber)
        #expect(glass.scrimTop == 0.9)
        #expect(glass.cornerRadius == 30)
        #expect(glass.flare == 12)
        #expect(glass.panelPadding == GlassSettings().panelPadding)
    }

    @Test func anEmptyObjectDecodesToTheDefaultShell() throws {
        let glass = try JSONDecoder().decode(GlassSettings.self, from: Data("{}".utf8))
        #expect(glass == GlassSettings())
    }

    @Test func aRoundTripSurvives() throws {
        var glass = GlassSettings()
        glass.panelPadding = 0.5
        glass.tint = .white
        let decoded = try JSONDecoder().decode(
            GlassSettings.self,
            from: JSONEncoder().encode(glass)
        )
        #expect(decoded == glass)
    }
}
