import XCTest

@testable import CaptureCore

final class MotionTests: XCTestCase {
    func testClickTimingAndPrecision() {
        let samples: [PointerSample] = (0...60).map { (i: Int) -> PointerSample in
            let x: CGFloat = i == 20 ? 0.9 : 0.2
            return PointerSample(
                time: Double(i) / 60, point: CGPoint(x: x, y: 0.3),
                pressed: (30...40).contains(i), click: i == 30, visible: i < 55)
        }
        let track = PointerTrack(samples, damping: 0.8)
        XCTAssertLessThan(track.samples[20].point.x, 0.9)
        XCTAssertNil(track.frame(at: 0.49).pulse)
        XCTAssertEqual(track.frame(at: 0.5).pointer?.point, samples[30].point)
        XCTAssertEqual(track.frame(at: 0.55).pulse?.time, 0.5)
        XCTAssertNil(track.frame(at: 0.92).pulse)
        XCTAssertNil(track.frame(at: 0.95).pointer)
        XCTAssertEqual(PointerTrack(samples, damping: 0).samples[20].point, samples[20].point)
    }
    func testGlideEndpoints() {
        let a = CGPoint(x: 2, y: 7)
        let b = CGPoint(x: 63, y: 91)
        for damping in [0.0, 0.5, 1.0] {
            XCTAssertEqual(PointerTrack.glide(a, b, fraction: 0, damping: damping), a)
            XCTAssertEqual(PointerTrack.glide(a, b, fraction: 1, damping: damping), b)
        }
    }
}
