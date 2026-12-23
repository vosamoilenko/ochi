import CoreGraphics
import Foundation
import Observation

/// The face's one mutable object: the state, the random stream it draws from, the events that
/// have not been applied yet, and the clock that applies them.
///
/// Everything a caller can do to the face goes through `send`, and `send` only queues. The
/// reducer is the sole thing that changes `state`, so there is no path where a trigger channel
/// pushes the eyes somewhere the timing rules never agreed to — which is what makes a face
/// with four independent input channels stay one face.
@MainActor
@Observable
final class EyesModel: EyesEventSink {
    /// What the view draws. Recomputed once per frame from the state the reducer just returned,
    /// rather than by the view from the state, so the view cannot accidentally become a second
    /// place where a mood is turned into geometry.
    private(set) var render: EyesRender {
        didSet {
            if render != oldValue {
                onRenderDidChange?()
            }
        }
    }

    @ObservationIgnored var onRenderDidChange: (() -> Void)?

    private(set) var state: EyesState
    /// Read by the model on every frame, written by the window controller when the preference
    /// changes. Liveliness is a slider, and a slider that only takes effect on relaunch is a
    /// slider nobody trusts.
    ///
    /// The colours reach the view through `render` rather than being read from here by it, so
    /// that a tint cannot be a thing one drawing path honours and another forgets — which
    /// means a preference change has to repaint without waiting for a frame. A parked face is
    /// parked for up to a second and a half, and a colour picker that lags a slider by that
    /// long is a colour picker nobody can use. Recomputing is arithmetic on one value; it is
    /// not a frame, and it does not wake the clock.
    var settings: EyesSettings {
        didSet {
            guard settings.palette != oldValue.palette
                || settings.sleepCurve != oldValue.sleepCurve
                || settings.headTurn != oldValue.headTurn
                || settings.headPose != oldValue.headPose else { return }
            let nextRender = EyeReducer.render(
                state,
                sleep: settings.sleepCurve,
                palette: settings.palette,
                headTurn: settings.headTurn,
                head: settings.headPose
            )
            if nextRender != render { render = nextRender }
            // The head is the one part of the face that cannot be repainted from a settings
            // change alone: its pose lives in a spring, and a spring only moves on a frame.
            // Without this a slider dragged while the face is parked shows the *old* head
            // until something else happens to wake the clock.
            if settings.headTurn != oldValue.headTurn || settings.headPose != oldValue.headPose {
                clock.wake()
            }
        }
    }

    let clock: EyeClock

    /// Where the face is and how far the display around it reaches, in global origin-bottom-left
    /// coordinates — the same pair `EyesPointerChannel` holds, written by the same window
    /// controller when the screen changes. Held here too because the model is the one object
    /// every remote caller already has, and a screen-coordinate `look` has to resolve somewhere
    /// that knows the geometry.
    var notchRect: CGRect = .zero
    var fieldRect: CGRect = .zero

    /// Seconds since the human last touched anything, injected rather than reached for: a test
    /// that had to make the machine idle for ten minutes is a test nobody runs.
    private let idleSeconds: () -> TimeInterval

    private var random: SeededRandom
    /// Events waiting for the next frame. A queue rather than an apply-on-arrival, because two
    /// channels firing in the same millisecond must produce one frame with two events in it and
    /// not two frames with a half-applied state between them.
    private var queue: [EyesEvent] = []

    init(
        settings: EyesSettings = EyesSettings(),
        seed: UInt64 = 0x5EED_FACE,
        clock: EyeClock = EyeClock(),
        idleSeconds: @escaping () -> TimeInterval = IdleSensor.seconds
    ) {
        let initial = EyesState()
        self.settings = settings
        self.idleSeconds = idleSeconds
        self.state = initial
        self.random = SeededRandom(seed: seed)
        self.clock = clock
        self.render = EyeReducer.render(
            initial,
            sleep: settings.sleepCurve,
            palette: settings.palette,
            headTurn: settings.headTurn,
            head: settings.headPose
        )
        clock.onStep = { [weak self] dt in
            self?.advance(dt) ?? .park(until: 1)
        }
    }

    /// Every trigger channel's only entry point. Queues, then wakes the clock — an event that
    /// arrived during a park and waited for the park to end would be a face that reacts a
    /// second late, which reads as a face that is not listening.
    func send(_ event: EyesEvent) {
        // A stopped clock is a face nobody can see — disabled, or yielding the cutout — and its
        // queue would never drain. The pointer channel alone sends up to twenty of these a
        // second, so queueing here is an array that grows for as long as the face stays off,
        // and replaying the backlog when it comes back would be a burst of stale feelings.
        guard clock.isStarted else { return }
        queue.append(event)
        clock.wake()
    }

    /// A global screen point as the gaze that would look at it — the pointer channel's mapping,
    /// allowed past the socket by the overdrive so a far corner arrives as a strain rather than
    /// as the same clamped glance a nearby point produces.
    func gaze(atScreen point: CGPoint) -> GazePoint {
        EyesPointerChannel
            .rawGaze(for: point, notch: notchRect, field: fieldRect)
            .clamped(limit: 1 + settings.gazeOverdrive)
    }

    /// One frame, and the only place `state` moves. `Motion.reduceMotion` is read here rather
    /// than stored so the face responds to the accessibility setting being changed while it is
    /// on screen; the value behind it is cached, so this is not a system call per frame.
    private func advance(_ dt: TimeInterval) -> EyesActivity {
        let curve = settings.sleepCurve
        let input = EyesInput(
            dt: dt,
            events: queue,
            liveliness: settings.liveliness,
            reduceMotion: Motion.reduceMotion,
            gazeOverdrive: settings.gazeOverdrive,
            rollScale: settings.rollAmount,
            headTurn: settings.headTurn,
            headPose: settings.headPose,
            freezeOnInterrupt: settings.freezeOnInterrupt,
            // The switch lives here and not in the reducer: a face told the machine was
            // touched a moment ago is a face that never gets drowsy, which is exactly what
            // "sleeps when you do" being off means. One pinned number beats a second branch
            // through every rule the sleep touches.
            idle: settings.sleepEnabled ? idleSeconds() : 0,
            sleep: curve
        )
        queue.removeAll(keepingCapacity: true)
        let (next, activity) = EyeReducer.step(state, input: input, random: &random)
        state = next
        let nextRender = EyeReducer.render(
            next,
            sleep: curve,
            palette: settings.palette,
            headTurn: settings.headTurn,
            head: settings.headPose
        )
        if nextRender != render { render = nextRender }
        return activity
    }
}
