import CoreGraphics
import Foundation
import XCTest
@testable import CaptureCore

final class PresetTests: XCTestCase {
    func testFitDownscalesLandscapeAndPortrait() {
        XCTAssertEqual(Preset.medium.fit(CGSize(width: 3456, height: 2234), even: true), CGSize(width: 1920, height: 1240))
        XCTAssertEqual(Preset.medium.fit(CGSize(width: 3456, height: 2234), even: false), CGSize(width: 1920, height: 1241))
        XCTAssertEqual(Preset.medium.fit(CGSize(width: 1440, height: 2560), even: true), CGSize(width: 1080, height: 1920))
        XCTAssertEqual(Preset.small.fit(CGSize(width: 2560, height: 1440), even: true), CGSize(width: 1280, height: 720))
    }

    func testFitNeverUpscalesAndPreservesOddImagePixels() {
        XCTAssertEqual(Preset.medium.fit(CGSize(width: 800, height: 600), even: true), CGSize(width: 800, height: 600))
        XCTAssertEqual(Preset.medium.fit(CGSize(width: 1001, height: 501), even: false), CGSize(width: 1001, height: 501))
        XCTAssertEqual(Preset.medium.fit(CGSize(width: 1001, height: 501), even: true), CGSize(width: 1000, height: 500))
    }

    func testFitHandlesInvalidSizesWithoutCrashing() {
        XCTAssertEqual(Preset.medium.fit(.zero, even: true), CGSize(width: 2, height: 2))
        XCTAssertEqual(Preset.medium.fit(.zero, even: false), CGSize(width: 1, height: 1))
        XCTAssertEqual(Preset.medium.fit(CGSize(width: -100, height: 50), even: true), CGSize(width: 2, height: 2))
        XCTAssertEqual(Preset.medium.fit(CGSize(width: CGFloat.nan, height: 100), even: true), CGSize(width: 2, height: 2))
        XCTAssertEqual(Preset.medium.fit(CGSize(width: CGFloat.infinity, height: 100), even: true), CGSize(width: 2, height: 2))
    }

    func testFitAvoidsFloatingPointTruncationLoss() {
        XCTAssertEqual(Preset.medium.fit(CGSize(width: 1920, height: 1079.99999), even: true), CGSize(width: 1920, height: 1080))
    }

    func testParseSupportsIndicesAndNames() {
        XCTAssertEqual(Preset.parse("0"), Preset.small)
        XCTAssertEqual(Preset.parse("1"), Preset.medium)
        XCTAssertEqual(Preset.parse("2"), Preset.large)
        XCTAssertEqual(Preset.parse("small"), Preset.small)
        XCTAssertEqual(Preset.parse(" MEDIUM "), Preset.medium)
        XCTAssertEqual(Preset.parse("Large"), Preset.large)
        XCTAssertNil(Preset.parse("-1"))
        XCTAssertNil(Preset.parse("3"))
        XCTAssertNil(Preset.parse("99"))
        XCTAssertNil(Preset.parse("ultra"))
    }
}
