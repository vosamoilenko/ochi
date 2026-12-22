import CoreGraphics
import Testing

@testable import Ochi

@Suite struct HorizontalWheelScrollTests {
    @Test func notchedMouseWheelMapsVerticalToHorizontal() {
        let right = HorizontalWheelScroll.horizontalDelta(
            deltaX: 0,
            deltaY: -1,
            hasPreciseDeltas: false,
            isTrackpadGesture: false
        )
        #expect(right == HorizontalWheelScroll.lineStep)

        let left = HorizontalWheelScroll.horizontalDelta(
            deltaX: 0,
            deltaY: 2,
            hasPreciseDeltas: false,
            isTrackpadGesture: false
        )
        #expect(left == -HorizontalWheelScroll.lineStep * 2)
    }

    @Test func smoothMouseWheelScalesOneToOne() {
        let delta = HorizontalWheelScroll.horizontalDelta(
            deltaX: 0,
            deltaY: -18,
            hasPreciseDeltas: true,
            isTrackpadGesture: false
        )
        #expect(delta == 18)
    }

    @Test func horizontalAndDiagonalTrackpadSwipesPassThrough() {
        let horizontal = HorizontalWheelScroll.horizontalDelta(
            deltaX: -14,
            deltaY: 2,
            hasPreciseDeltas: true,
            isTrackpadGesture: true
        )
        #expect(horizontal == nil)

        let diagonal = HorizontalWheelScroll.horizontalDelta(
            deltaX: 1.5,
            deltaY: -4,
            hasPreciseDeltas: true,
            isTrackpadGesture: true
        )
        #expect(diagonal == nil)
    }

    @Test func pureVerticalTrackpadSwipeStillSlidesShelf() {
        let vertical = HorizontalWheelScroll.horizontalDelta(
            deltaX: 0,
            deltaY: -10,
            hasPreciseDeltas: true,
            isTrackpadGesture: true
        )
        #expect(vertical == 10)
    }

    @Test func nextOffsetClampsWithinContentBounds() {
        #expect(
            HorizontalWheelScroll.nextOffset(
                current: 100,
                delta: 80,
                contentWidth: 1200,
                containerWidth: 600
            ) == 180
        )
        #expect(
            HorizontalWheelScroll.nextOffset(
                current: 560,
                delta: 120,
                contentWidth: 1200,
                containerWidth: 600
            ) == 600
        )
        #expect(
            HorizontalWheelScroll.nextOffset(
                current: 20,
                delta: -90,
                contentWidth: 1200,
                containerWidth: 600
            ) == 0
        )
        #expect(
            HorizontalWheelScroll.nextOffset(
                current: 0,
                delta: 50,
                contentWidth: 400,
                containerWidth: 600
            ) == 0
        )
    }
}
