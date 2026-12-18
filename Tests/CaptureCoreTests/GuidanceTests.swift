import XCTest

@testable import CaptureCore

final class GuidanceTests: XCTestCase {
    func testTargetValidation() throws {
        let c = CGContext(
            data: nil, width: 240, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let step = TargetStep(point: .init(x: 0.5, y: 0.5))
        XCTAssertEqual(step.location(in: CGRect(x: -100, y: 40, width: 80, height: 20)), CGPoint(x: -60, y: 50))
        XCTAssertNil(TargetPatch(c.makeImage()!, at: step.point))
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(.init(x: 124, y: 44, width: 12, height: 12))
        let patch = try XCTUnwrap(TargetPatch(c.makeImage()!, at: step.point))
        XCTAssertTrue(patch.matches(patch))
        c.fill(.init(x: 104, y: 44, width: 12, height: 12))
        XCTAssertFalse(patch.matches(try XCTUnwrap(TargetPatch(c.makeImage()!, at: step.point))))
        XCTAssertNil(TargetPatch(c.makeImage()!, at: .init(x: 1.02, y: 0.5)))
    }
}
