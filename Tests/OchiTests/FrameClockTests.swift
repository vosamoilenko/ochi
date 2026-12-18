import Foundation
import Testing

@testable import Ochi

@MainActor
struct FrameClockTests {
    private final class Recorder {
        var steps: [TimeInterval] = []
        var activity: FrameActivity

        init(_ activity: FrameActivity) {
            self.activity = activity
        }
    }

    private func clock(_ activity: FrameActivity) -> (FrameClock, Recorder) {
        let recorder = Recorder(activity)
        let clock = FrameClock(drive: .manual)
        clock.onStep = { dt in
            recorder.steps.append(dt)
            return recorder.activity
        }
        return (clock, recorder)
    }

    // MARK: Parking

    @Test func aParkedClockDrawsNoFramesUntilItsIntervalElapses() {
        let (clock, recorder) = self.clock(.park(until: 0.5))
        clock.start()

        clock.tick(dt: 1.0 / 60)
        #expect(clock.framesDrawn == 1)
        #expect(clock.parkedUntil == 0.5)
        #expect(!clock.isRunning)

        for _ in 0..<20 { clock.tick(dt: 1.0 / 60) }
        #expect(clock.framesDrawn == 1)
        #expect(recorder.steps.count == 1)
    }

    @Test func theParkEndsInASingleFrame() {
        let (clock, _) = self.clock(.park(until: 0.5))
        clock.start()
        clock.tick(dt: 1.0 / 60)

        clock.tick(dt: 0.6)
        #expect(clock.framesDrawn == 2)
    }

    @Test func theFrameAfterAParkGetsTheRealElapsedTime() {
        let (clock, recorder) = self.clock(.park(until: 1))
        clock.start()
        clock.tick(dt: 0.016)

        clock.tick(dt: 0.4)
        clock.tick(dt: 0.4)
        #expect(recorder.steps.count == 1)
        clock.tick(dt: 0.4)

        #expect(recorder.steps.count == 2)
        #expect(abs((recorder.steps.last ?? 0) - 1.2) < 1e-9)
    }

    // MARK: Waking

    // MARK: Running

    @Test func aRunningClockKeepsTicking() {
        let (clock, recorder) = self.clock(.running)
        clock.start()

        for _ in 0..<30 { clock.tick(dt: 1.0 / 60) }

        #expect(clock.framesDrawn == 30)
        #expect(clock.isRunning)
        #expect(clock.parkedUntil == nil)
        #expect(recorder.steps.count == 30)
    }

    @Test func anUnstartedClockDrawsNothing() {
        let (clock, _) = self.clock(.running)

        clock.tick(dt: 1.0 / 60)

        #expect(clock.framesDrawn == 0)
        #expect(!clock.isRunning)
    }

    @Test func stoppingParksItForGood() {
        let (clock, _) = self.clock(.running)
        clock.start()
        clock.tick(dt: 1.0 / 60)
        #expect(clock.framesDrawn == 1)

        clock.stop()
        #expect(!clock.isRunning)
        for _ in 0..<60 { clock.tick(dt: 1.0 / 60) }
        #expect(clock.framesDrawn == 1)
    }
}
