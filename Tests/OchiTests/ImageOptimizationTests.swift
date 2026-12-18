import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite struct ImageOptimizationTests {
    private func decode(_ data: Data) throws -> [ImageOptimization] {
        try JSONDecoder().decode([ImageOptimization].self, from: data)
    }

    // MARK: The list a fresh install starts with

    @Test func defaultsAreJpegWebPHeicAtEightyPercent() {
        let defaults = ImageOptimization.defaults
        #expect(defaults.map(\.format) == [.jpeg, .webp, .heic])
        #expect(defaults.allSatisfy { $0.quality == 0.8 })
        #expect(Set(defaults.map(\.id)).count == 3)
    }

    @Test func defaultsAreFreshEachTime() {
        #expect(ImageOptimization.defaults.map(\.id) != ImageOptimization.defaults.map(\.id))
    }

    @Test func labelIsTheVendorSpellingAndAWholePercentage() {
        #expect(ImageOptimization(format: .jpeg, quality: 0.8).label == "JPEG 80%")
        #expect(ImageOptimization(format: .webp, quality: 0.65).label == "WebP 65%")
        #expect(ImageOptimization(format: .heic, quality: 1).label == "HEIC 100%")
        #expect(ImageFormat.allCases.map(\.label) == ["JPEG", "HEIC", "WebP"])
    }

    // MARK: Variant ids

    @Test func aVariantIdRoundTripsBackToTheRow() throws {
        let row = ImageOptimization(format: .heic, quality: 0.5)
        #expect(row.variantID == row.id.uuidString)
        #expect(ImageOptimization.optimizationID(for: row.variantID) == row.id)
    }

    @Test func reservedIdsAreNotOptimizations() {
        for id in [ImageClipType.originalVariantID, "text.original", "hex", "summary", ""] {
            #expect(ImageOptimization.optimizationID(for: id) == nil)
        }
    }

    // MARK: Clamping

    @Test func qualityRangeIsATenthToWhole() {
        #expect(ImageOptimization.qualityRange == 0.1...1.0)
    }

    @Test func clampingPullsQualitiesInAndKeepsEveryRow() {
        let rows = [
            ImageOptimization(format: .jpeg, quality: 5),
            ImageOptimization(format: .jpeg, quality: 0.42),
            ImageOptimization(format: .jpeg, quality: -1),
            ImageOptimization(format: .webp, quality: 0)
        ]
        let clamped = ImageOptimization.clamped(rows)

        #expect(clamped.map(\.quality) == [1.0, 0.42, 0.1, 0.1])
        #expect(clamped.map(\.format) == [.jpeg, .jpeg, .jpeg, .webp])
        #expect(clamped.map(\.id) == rows.map(\.id))
    }

    // MARK: Codable

    @Test func aListRoundTripsThroughJSON() throws {
        let rows = [
            ImageOptimization(format: .webp, quality: 0.35),
            ImageOptimization(format: .heic, quality: 1.0)
        ]
        #expect(try decode(JSONEncoder().encode(rows)) == rows)
    }

    @Test func aRowWithMissingKeysDecodesRatherThanFailing() throws {
        let rows = try decode(Data(#"[{"format":"heic"},{"quality":0.5},{}]"#.utf8))

        #expect(rows.count == 3)
        #expect(rows.map(\.format) == [.heic, .jpeg, .jpeg])
        #expect(rows.map(\.quality) == [0.8, 0.5, 0.8])
        #expect(Set(rows.map(\.id)).count == 3)
    }

    @Test func anUnknownFormatDecodesAsJpeg() throws {
        let rows = try decode(Data(#"[{"format":"avif","quality":0.4}]"#.utf8))

        #expect(rows.map(\.format) == [.jpeg])
        #expect(rows.map(\.quality) == [0.4])
    }

    // MARK: The preference

    private func makePreferences() -> Preferences {
        Preferences(defaults: MemoryDefaults())
    }

    @Test func aFreshInstallStartsWithTheDefaultRows() {
        let preferences = makePreferences()
        #expect(preferences.imageOptimizations.map(\.format) == [.jpeg, .webp, .heic])
    }

    @Test func rowsAreNotReorderedOnWrite() {
        let preferences = makePreferences()
        preferences.imageOptimizations = [
            ImageOptimization(format: .heic, quality: 0.5),
            ImageOptimization(format: .jpeg, quality: 0.9),
            ImageOptimization(format: .heic, quality: 0.5)
        ]
        #expect(preferences.imageOptimizations.map(\.format) == [.heic, .jpeg, .heic])
        #expect(preferences.imageOptimizations.count == 3)
    }

    @Test func qualitiesAreClampedOnWrite() {
        let preferences = makePreferences()
        preferences.imageOptimizations = [ImageOptimization(format: .jpeg, quality: 4)]
        #expect(preferences.imageOptimizations.map(\.quality) == [1.0])
    }

    @Test func rowsSurviveARelaunch() {
        let defaults = MemoryDefaults()
        let rows = [
            ImageOptimization(format: .webp, quality: 0.6),
            ImageOptimization(format: .jpeg, quality: 0.45)
        ]
        Preferences(defaults: defaults).imageOptimizations = rows

        #expect(Preferences(defaults: defaults).imageOptimizations == rows)
    }

    @Test func anEmptiedListStaysEmptyAcrossARelaunch() {
        let defaults = MemoryDefaults()
        Preferences(defaults: defaults).imageOptimizations = []

        #expect(Preferences(defaults: defaults).imageOptimizations.isEmpty)
    }
}
