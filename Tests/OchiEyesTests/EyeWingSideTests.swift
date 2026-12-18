import SwiftUI
import Testing

@testable import OchiEyes

/// Which side of the cutout the face hangs off, and what that does to the picture.
///
/// The band's own geometry is checked by drawing it: `bandFrame` needs a real `NSScreen` and a
/// test process may have none, but `EyeBand` is a pure function of one render and a size, so
/// `ImageRenderer` can say exactly where the eyes came out — which is the claim worth pinning.
/// Anything below that is arithmetic on the enum.
@Suite("Wing side") @MainActor struct EyeWingSideTests {
    private static let cutout: CGFloat = 200
    private static let wing: CGFloat = 86
    private static let height: CGFloat = 38

    /// A face at rest, drawn, as the columns that have any eye in them. White eyes on a black
    /// band, so "any eye" is any pixel that is not the band — measured in points from the band's
    /// left edge, which is where the wings and the cutout are measured from too.
    private func eyeColumns(_ side: WingSide) throws -> [Int] {
        var settings = EyesSettings()
        settings.wingSide = side
        var random = SeededRandom(seed: 0x5EED_FACE)
        var state = EyesState()
        (state, _) = EyeReducer.step(
            state,
            input: EyesInput(dt: 1.0 / 60, headTurn: settings.headTurn),
            random: &random
        )
        let render = EyeReducer.render(
            state,
            sleep: settings.sleepCurve,
            palette: settings.palette,
            headTurn: settings.headTurn,
            head: settings.headPose
        )
        let width = Self.cutout + Self.wing * side.wingCount
        let band = EyeBand(
            render: render,
            settings: settings,
            cutoutWidth: Self.cutout,
            metrics: NotchMetrics()
        )
        let renderer = ImageRenderer(content: band.frame(width: width, height: Self.height))
        // One point to one pixel, so a column index is a point offset.
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let bytes = try #require(image.dataProvider?.data as Data?)
        let stride = image.bytesPerRow
        let pixel = image.bitsPerPixel / 8
        var columns: Set<Int> = []
        for y in 0..<image.height {
            for x in 0..<image.width {
                let offset = y * stride + x * pixel
                // The band is black and the eyes are near-white, so any channel over halfway is
                // an eye. Alpha is skipped — the wing is opaque by default and the cover always
                // is, so a lit pixel is never just coverage.
                let lit = (0..<3).contains { bytes[offset + $0] > 128 }
                if lit { columns.insert(x) }
            }
        }
        return columns.sorted()
    }

    /// The eyes sit in the wing, and the wing is on the side that was asked for. Checked against
    /// the cutout's own edges rather than against a pixel count: what a person sees is whether
    /// there is anything beside the camera on the wrong side of it.
    @Test func theEyesLandInTheWingThatWasAskedFor() throws {
        let right = try eyeColumns(.right)
        #expect(!right.isEmpty)
        #expect(right.allSatisfy { CGFloat($0) >= Self.cutout })

        let left = try eyeColumns(.left)
        #expect(!left.isEmpty)
        #expect(left.allSatisfy { CGFloat($0) < Self.wing })
    }

    /// `both` is not "the pair, twice" and not "the pair, centred": it is one eye each side of
    /// the camera. So there is something in each wing, and nothing at all over the cutout.
    @Test func bothSplitsThePairAcrossTheCamera() throws {
        let columns = try eyeColumns(.both)
        #expect(!columns.isEmpty)
        #expect(columns.contains { CGFloat($0) < Self.wing })
        #expect(columns.contains { CGFloat($0) >= Self.wing + Self.cutout })
        #expect(!columns.contains { CGFloat($0) >= Self.wing && CGFloat($0) < Self.wing + Self.cutout })
    }

    /// And the two eyes are mirror images about the camera's centre, to within a point — the
    /// remainder of an odd slack goes to one wing, and that is the only asymmetry allowed.
    @Test func theSplitPairIsSymmetricAboutTheCamera() throws {
        let columns = try eyeColumns(.both)
        let width = Self.cutout + Self.wing * 2
        let leftmost = CGFloat(try #require(columns.first))
        let rightmost = CGFloat(try #require(columns.last))
        #expect(abs((width - rightmost - 1) - leftmost) <= 1)
    }

    /// A face somebody tuned before there was a left-hand one comes back on the right, which is
    /// where it was — the same claim `EyeSkinTests` makes for every other field added since.
    @Test func settingsFromAnOlderBuildKeepTheRightHandFace() throws {
        let stored = try JSONSerialization.data(withJSONObject: ["wingWidth": 120])
        let decoded = try JSONDecoder().decode(EyesSettings.self, from: stored)
        #expect(decoded.wingSide == .right)
    }

    @Test func aChosenSideSurvivesTheRoundTrip() throws {
        for side in WingSide.allCases {
            var settings = EyesSettings()
            settings.wingSide = side
            let data = try JSONEncoder().encode(settings)
            #expect(try JSONDecoder().decode(EyesSettings.self, from: data).wingSide == side)
        }
    }

    /// Only `both` carries two wings, and only `both` splits the pair. The window is measured
    /// off the first and the renderer branches on the second, so neither is allowed to drift
    /// into meaning the other.
    @Test func onlyBothIsTwoWingedAndOnlyBothIsSplit() {
        #expect(WingSide.allCases.filter(\.isSplit) == [.both])
        #expect(WingSide.allCases.filter { $0.wingCount == 2 } == [.both])
        #expect(WingSide.left.hasLeading && !WingSide.left.hasTrailing)
        #expect(WingSide.right.hasTrailing && !WingSide.right.hasLeading)
        #expect(WingSide.both.hasLeading && WingSide.both.hasTrailing)
    }
}
