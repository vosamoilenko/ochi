import Foundation
import Testing

@testable import Ochi

@Suite("Color notations")
struct ColorFormatTests {
    private let indigo = RGBA(hex: "#4F46E5")!

    @Test func hexIsTheStoredValue() {
        #expect(ColorFormat.hex.string(for: indigo) == "#4F46E5")
    }

    @Test func rgbAndHslAreCSS() {
        #expect(ColorFormat.rgb.string(for: indigo) == "rgb(79, 70, 229)")
        #expect(ColorFormat.hsl.string(for: indigo) == "hsl(243, 75%, 59%)")
    }

    @Test func hsbSharesTheHueAndNothingElse() {
        #expect(ColorFormat.hsb.string(for: indigo) == "hsb(243, 69%, 90%)")
    }

    @Test func oklchAndOklab() {
        #expect(ColorFormat.oklch.string(for: indigo) == "oklch(51.1% 0.2301 277)")
        #expect(ColorFormat.oklab.string(for: indigo) == "oklab(51.1% 0.0279 -0.2284)")
    }

    @Test func theEndsOfTheRange() {
        let black = RGBA(hex: "#000000")!
        let white = RGBA(hex: "#FFFFFF")!
        #expect(ColorFormat.oklch.string(for: black) == "oklch(0% 0 0)")
        #expect(ColorFormat.oklch.string(for: white) == "oklch(100% 0 0)")
        #expect(ColorFormat.hsl.string(for: white) == "hsl(0, 0%, 100%)")
    }

    @Test func greyHasNoHue() {
        let grey = RGBA(hex: "#808080")!
        #expect(ColorFormat.oklch.string(for: grey) == "oklch(60% 0 0)")
        #expect(ColorFormat.hsl.string(for: grey) == "hsl(0, 0%, 50%)")
        #expect(ColorFormat.hsb.string(for: grey) == "hsb(0, 0%, 50%)")
    }

    @Test func primaries() {
        let red = RGBA(hex: "#FF0000")!
        let green = RGBA(hex: "#00FF00")!
        #expect(ColorFormat.hsl.string(for: red) == "hsl(0, 100%, 50%)")
        #expect(ColorFormat.hsl.string(for: green) == "hsl(120, 100%, 50%)")
        #expect(ColorFormat.oklch.string(for: red) == "oklch(62.8% 0.2577 29.2)")
        #expect(ColorFormat.oklch.string(for: green) == "oklch(86.6% 0.2948 142.5)")
    }

    // MARK: Alpha

    @Test func alphaFollowsTheNotationsOwnConvention() {
        let translucent = RGBA(hex: "#4F46E5CC")!
        #expect(ColorFormat.hex.string(for: translucent) == "#4F46E5CC")
        #expect(ColorFormat.rgb.string(for: translucent) == "rgba(79, 70, 229, 0.8)")
        #expect(ColorFormat.hsl.string(for: translucent) == "hsla(243, 75%, 59%, 0.8)")
        #expect(ColorFormat.hsb.string(for: translucent) == "hsba(243, 69%, 90%, 0.8)")
        #expect(ColorFormat.oklch.string(for: translucent) == "oklch(51.1% 0.2301 277 / 0.8)")
        #expect(ColorFormat.oklab.string(for: translucent) == "oklab(51.1% 0.0279 -0.2284 / 0.8)")
    }

    @Test func fullAlphaIsNotWrittenDown() {
        let opaque = RGBA(hex: "#4F46E5FF")!
        #expect(ColorFormat.hex.string(for: opaque) == "#4F46E5")
        #expect(ColorFormat.rgb.string(for: opaque) == "rgb(79, 70, 229)")
        #expect(ColorFormat.oklch.string(for: opaque) == "oklch(51.1% 0.2301 277)")
    }

    // MARK: Parsing

    @Test func onlyTheNormalisedFormParses() {
        #expect(RGBA(hex: "4F46E5") != nil)
        #expect(RGBA(hex: "#fff") == nil)
        #expect(RGBA(hex: "#GGGGGG") == nil)
        #expect(RGBA(hex: "") == nil)
        #expect(ColorFormat.rgb.string(fromHex: "#abc") == nil)
    }

    // MARK: Round trip

    @Test(arguments: ColorFormat.allCases)
    func everyNotationRoundTrips(format: ColorFormat) {
        for hex in ["#4F46E5", "#FF0000", "#00FF00", "#808080", "#000000", "#FFFFFF"] {
            let emitted = format.string(fromHex: hex)
            #expect(emitted != nil)
            guard let emitted, let reparsed = ColorParser.hex(from: emitted),
                  let original = RGBA(hex: hex), let result = RGBA(hex: reparsed)
            else {
                Issue.record("\(format) emitted \(emitted ?? "nil") for \(hex), unparseable")
                continue
            }
            // Tolerance: HSL is written at whole percents, and 1% of saturation is worth up to
            // ~3/255 on a channel.
            #expect(abs(result.red - original.red) <= 3)
            #expect(abs(result.green - original.green) <= 3)
            #expect(abs(result.blue - original.blue) <= 3)
        }
    }

    @Test func cyclingWrapsThroughEveryNotation() {
        var format = ColorFormat.hex
        var seen: [ColorFormat] = []
        for _ in ColorFormat.allCases {
            seen.append(format)
            format = format.next
        }
        #expect(format == .hex)
        #expect(Set(seen).count == ColorFormat.allCases.count)
    }
}
