import Foundation
import Testing

@testable import OchiEyes

/// The idle-cost half of the face. `docs/plans/2026-08-04_idle-and-capture-cost.md` is about what
/// this app costs with the panel shut, which is ~99% of its life, and a pair of eyes holding a
/// 60fps display link open through all of it would undo the lot.
///
/// Every clock here is `.manual`: no display link, no timer, no sleep. `tick(dt:)` is the only
/// source of time, which is what makes "parked draws nothing" a thing a test can assert rather
/// than a thing to watch in Activity Monitor.
@MainActor
struct EyeClockTests {
    /// Records what the reducer was handed, and answers with whatever the test wants next.
    private final class Recorder {
        var steps: [TimeInterval] = []
        var activity: EyesActivity

        init(_ activity: EyesActivity) {
            self.activity = activity
        }
    }

    private func clock(_ activity: EyesActivity) -> (EyeClock, Recorder) {
        let recorder = Recorder(activity)
        let clock = EyeClock(drive: .manual)
        clock.onStep = { dt in
            recorder.steps.append(dt)
            return recorder.activity
        }
        return (clock, recorder)
    }

    // MARK: Parking

    /// The claim the battery cares about: a parked clock draws nothing at all until its interval
    /// is up, however much time is handed to it in the meantime.
    @Test func aParkedClockDrawsNoFramesUntilItsIntervalElapses() {
        let (clock, recorder) = self.clock(.park(until: 0.5))
        clock.start()

        // The first tick is the frame that parks it.
        clock.tick(dt: 1.0 / 60)
        #expect(clock.framesDrawn == 1)
        #expect(clock.parkedUntil == 0.5)
        #expect(!clock.isRunning)

        for _ in 0..<20 { clock.tick(dt: 1.0 / 60) }
        #expect(clock.framesDrawn == 1)
        #expect(recorder.steps.count == 1)
    }

    /// And the interval being up is one frame, not a burst of the frames the park skipped.
    @Test func theParkEndsInASingleFrame() {
        let (clock, _) = self.clock(.park(until: 0.5))
        clock.start()
        clock.tick(dt: 1.0 / 60)

        clock.tick(dt: 0.6)
        #expect(clock.framesDrawn == 2)
    }

    /// The waking frame is owed the whole time that passed, not a frame's worth of it. Every
    /// spring in the reducer integrates `dt`, so a face that woke from a one-second park with a
    /// 16ms step would spend a second catching up in visible slow motion.
    @Test func theFrameAfterAParkGetsTheRealElapsedTime() {
        let (clock, recorder) = self.clock(.park(until: 1))
        clock.start()
        clock.tick(dt: 0.016)

        // Handed in as the sleep's own bookkeeping would: many small steps, or one big one.
        clock.tick(dt: 0.4)
        clock.tick(dt: 0.4)
        #expect(recorder.steps.count == 1)
        clock.tick(dt: 0.4)

        #expect(recorder.steps.count == 2)
        #expect(abs((recorder.steps.last ?? 0) - 1.2) < 1e-9)
    }

    // MARK: Waking

    /// An event arriving mid-park ends the park there and then. A face told something that
    /// answers when its sleep happens to be up has not reacted, it has caught up.
    @Test func anEventWakesAParkedClockOnTheNextTick() {
        let (clock, recorder) = self.clock(.park(until: 5))
        clock.start()
        clock.tick(dt: 0.016)
        #expect(clock.parkedUntil == 5)

        clock.wake()
        #expect(clock.isRunning)
        #expect(clock.parkedUntil == nil)

        clock.tick(dt: 0.016)
        #expect(clock.framesDrawn == 2)
        #expect(recorder.steps.count == 2)
    }

    /// The time already spent parked is not thrown away by the wake. The reducer's view of how
    /// long the face was idle has to survive being interrupted, or an event is also a small jump
    /// back in time.
    @Test func aWakeKeepsTheTimeAlreadySpentParked() {
        let (clock, recorder) = self.clock(.park(until: 5))
        clock.start()
        clock.tick(dt: 0.016)

        clock.tick(dt: 0.75)
        clock.wake()
        clock.tick(dt: 0.25)

        #expect(recorder.steps.last == 1.0)
    }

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

    /// A clock nobody started ignores time. The window controller starts it when the face goes
    /// on screen, and until then the model exists without costing anything.
    @Test func anUnstartedClockDrawsNothing() {
        let (clock, _) = self.clock(.running)

        clock.tick(dt: 1.0 / 60)

        #expect(clock.framesDrawn == 0)
        #expect(!clock.isRunning)
    }

    /// Hiding the face stops it dead — not a park with a wake at the end of it, nothing. Off
    /// screen has to cost zero, and a clock that kept waking once a second to redraw a window
    /// nobody can see would be the same battery bug in slower motion.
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

    /// And a wake cannot bring a stopped clock back. Only the controller putting the face on
    /// screen does that, so an event arriving while the panel is expanded costs nothing.
    @Test func wakingAStoppedClockDoesNothing() {
        let (clock, _) = self.clock(.running)
        clock.start()
        clock.tick(dt: 1.0 / 60)
        clock.stop()

        clock.wake()
        clock.tick(dt: 1.0 / 60)

        #expect(clock.framesDrawn == 1)
        #expect(!clock.isRunning)
    }

    // MARK: The model on top of it

    /// `send` queues rather than applies, and wakes the clock. Both halves matter: the reducer
    /// stays the only thing that moves the state, and the event does not wait out the park.
    @Test func sendingAnEventWakesTheModelsClock() {
        let clock = EyeClock(drive: .manual)
        let model = EyesModel(clock: clock)
        clock.start()
        clock.tick(dt: 0.016)

        let parked = clock.parkedUntil
        model.send(.blinkNow)

        // The stub reducer parks on every frame, so there is something to be woken from; a
        // reducer that answered `.running` would already be awake and the wake a no-op.
        if parked != nil { #expect(clock.parkedUntil == nil) }
        clock.tick(dt: 0.016)
        #expect(clock.framesDrawn == 2)
    }

    @Test func frameRateRangeCapsProMotionAndDropsInLowPowerMode() {
        let normal = EyeClock.preferredFrameRateRange(lowPowerMode: false)
        #expect(normal.maximum == 60)
        #expect(normal.preferred == 60)

        let lowPower = EyeClock.preferredFrameRateRange(lowPowerMode: true)
        #expect(lowPower.maximum == 30)
        #expect(lowPower.preferred == 30)
    }

    @Test func systemSleepSuspendsVisibilityAndStopsTheClock() {
        let clock = EyeClock(drive: .manual)
        let model = EyesModel(clock: clock)
        let controller = EyesWindowController(model: model)
        #expect(!controller.isVisible)
        controller.setSystemSuspended(true)
        #expect(!controller.isVisible)
        #expect(!clock.isStarted)
        controller.setSystemSuspended(false)
        #expect(!controller.isVisible) // still no screen/geometry attached
    }
}
