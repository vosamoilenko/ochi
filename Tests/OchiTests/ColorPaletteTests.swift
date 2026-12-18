import AppKit
import Foundation
import Testing

@testable import Ochi

@Suite struct ColorPaletteTests {
    private static let gradient = """
        background: linear-gradient(90deg, #df3000 0.000%, #ff9125 16.667%, #dad99a 33.333%, \
        #72e0e8 50.000%, #14a3d6 66.667%, #004373 83.333%, #3a0005 100.000%);
        """

    // MARK: Scanning

    @Test func aGradientIsReadAsItsStops() {
        let stops = ColorParser.palette(from: Self.gradient)?.map(\.hex)
        #expect(stops == ["#DF3000", "#FF9125", "#DAD99A", "#72E0E8", "#14A3D6", "#004373", "#3A0005"])
    }

    @Test func functionalStopsAreFoundInsideAnEnclosingFunction() {
        let css = "background-image: linear-gradient(to right, rgb(255, 0, 0), oklch(51.1% 0.2301 277))"
        #expect(ColorParser.palette(from: css)?.map(\.hex) == ["#FF0000", "#4F46E5"])
    }

    @Test func aBareListOfSwatchesQualifies() {
        #expect(ColorParser.palette(from: "#fff, #000, #f00")?.count == 3)
    }

    @Test func aTokenLineQualifies() {
        #expect(ColorParser.palette(from: "--brand: #4F46E5; --accent: #DF3000;")?.count == 2)
    }

    // MARK: Refusals

    @Test func proseThatMentionsColorsIsNotAPalette() {
        #expect(ColorParser.palette(from: "I painted the shed #DF3000 and the door #14A3D6 last May") == nil)
    }

    @Test func aStylesheetIsNotAPalette() {
        let css = "a { color: #fff; }\nb { color: #000; }"
        #expect(ColorParser.palette(from: css) == nil)
    }

    @Test func oneColorIsNotAPalette() {
        #expect(ColorParser.palette(from: "border: 1px solid #4F46E5") == nil)
    }

    @Test func aLongStringIsNotAPalette() {
        #expect(ColorParser.palette(from: String(repeating: "#fff, ", count: 400)) == nil)
    }

    @Test func aBandedGradientWithCalcStopsQualifies() {
        let banded = "background: linear-gradient(90deg, #dac574 0.000%, #dac574 7.692%, "
            + (1...11).map { index in
                let hex = ["#d9b656", "#d5a337", "#d08f17", "#c87900", "#be6100",
                           "#b24800", "#a52f00", "#961600", "#860000", "#740000", "#620000"][index - 1]
                let start = Double(index) * 7.692
                return "\(hex) calc(\(String(format: "%.3f", start))% + 1px), "
                    + "\(hex) \(String(format: "%.3f", start + 7.693))%, "
            }.joined()
            + "#500000 calc(92.308% + 1px) 100.000%);"
        #expect(banded.count > 500)
        #expect(ColorParser.palette(from: banded)?.count == 25)
    }

    // MARK: Classification

    @Test func aGradientOnThePasteboardIsAColorClip() {
        let snapshot = PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: Self.gradient)
        guard case let .color(hex, source) = ClipClassifier.classify(snapshot) else {
            Issue.record("expected a color payload")
            return
        }
        #expect(hex == "#DF3000")
        #expect(source == Self.gradient)
    }

    @Test func aFlatColorCarriesNoSource() {
        let snapshot = PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "#0d99ff")
        #expect(ClipClassifier.classify(snapshot) == .color(hex: "#0D99FF"))
    }

    @Test func twoGradientsSharingAFirstStopAreTwoClips() {
        let a = ClipPayload.color(hex: "#FF0000", source: "#f00, #0f0")
        let b = ClipPayload.color(hex: "#FF0000", source: "#f00, #00f")
        #expect(a.contentHash != b.contentHash)
    }

    // MARK: Rewriting

    @Test func rewritingChangesTheColorsAndNothingElse() {
        let rewritten = ColorParser.rewrite(Self.gradient, in: .rgb)
        #expect(rewritten.hasPrefix("background: linear-gradient(90deg, rgb(223, 48, 0) 0.000%,"))
        #expect(rewritten.hasSuffix("rgb(58, 0, 5) 100.000%);"))
        #expect(!rewritten.contains("#"))
    }

    @Test(arguments: ColorFormat.allCases)
    func rewritingKeepsTheStopCount(format: ColorFormat) {
        let rewritten = ColorParser.rewrite(Self.gradient, in: format)
        #expect(ColorParser.tokens(in: rewritten).count == 7)
    }

    // MARK: The card

    @Test func aPaletteClipPastesItsWholeString() {
        let clip = palette(Self.gradient)
        let hex = clip.colorString(in: .hex)
        #expect(hex.hasPrefix("background: linear-gradient(90deg, #DF3000 0.000%,"))
        #expect(hex.hasSuffix("#3A0005 100.000%);"))

        let rgb = clip.colorString(in: .rgb)
        #expect(rgb.contains("rgb(223, 48, 0) 0.000%"))
        #expect(rgb.hasPrefix("background: linear-gradient(90deg,"))
    }

    @Test func aFlatColorClipStillPastesItsNotation() {
        var clip = palette("#4F46E5")
        clip.colorStops = []
        clip.colorHex = "#4F46E5"
        #expect(clip.colorString(in: .hex) == "#4F46E5")
        #expect(clip.colorString(in: .rgb) == "rgb(79, 70, 229)")
    }

    private func palette(_ source: String) -> Clip {
        let stops = ColorParser.tokens(in: source).map(\.hex)
        return Clip(
            id: UUID(),
            kind: .color,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.figma.Desktop",
            text: source,
            colorHex: stops.first,
            colorStops: stops
        )
    }
}
