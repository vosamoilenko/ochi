import AppKit
import QuartzCore

/// Runs the face's frames, and — the part that matters — stops running them the moment the
/// face stops moving.
///
/// A pair of eyes that holds a display link open forever is a 60fps redraw on a machine whose
/// panel is shut. So the reducer answers `EyesActivity`
/// after every frame and this obeys it literally: `.running` keeps the display link, and
/// `.park(until:)` tears it down and sleeps once. Nothing is drawn while parked, and the tick
/// that ends a park hands the reducer the whole elapsed interval rather than a frame's worth,
/// because a face that wakes up must be where it would have been had it never slept.
///
/// Time only ever arrives through `tick(dt:)`. The display link and the sleep are two ways of
/// calling it, which is why the whole state machine can be driven by a test with no window,
/// no screen and no frames.
@MainActor
final class EyeClock: NSObject {
    /// One frame. Takes however long has actually passed and answers what to do next. Settable
    /// rather than an init parameter because the model owns the clock, and a clock that needed
    /// the model to exist first could not be one of its stored properties.
    var onStep: ((TimeInterval) -> EyesActivity)?

    /// What drives the frames.
    enum Drive: Equatable, Sendable {
        /// A display link and a real sleep. What ships.
        case automatic
        /// Nothing runs on its own and `tick(dt:)` is the only source of time. What tests use,
        /// and the reason parked and awake are observable without a screen.
        case manual
    }

    private let drive: Drive
    private let now: () -> TimeInterval

    /// How many frames have reached the reducer. The idle claim in one integer: a parked clock
    /// must not move this.
    private(set) var framesDrawn = 0
    /// Whether the clock has been started at all. A stopped clock ignores time entirely.
    private(set) var isStarted = false
    /// Seconds the current park still has to run, or `nil` while awake.
    private(set) var parkedUntil: TimeInterval?
    /// Time handed in that has not been delivered yet. Only ever non-zero during a park, and
    /// the reason the waking tick's `dt` is the real elapsed interval and not the last sleep's
    /// overshoot.
    private var pending: TimeInterval = 0

    private var link: CADisplayLink?
    /// The timer that stands in for the display link until a view exists.
    private var fallback: Timer?
    private var sleeper: Task<Void, Never>?
    private var powerObserver: NSObjectProtocol?
    /// When the current automatic park began, so a `wake()` can credit the reducer the time
    /// already slept. The sleeper's own tick measures it for the park that runs to term; this
    /// is for the park an event cuts short, whose elapsed time otherwise vanishes — every
    /// countdown in the reducer would run late by the length of every interrupted park.
    private var parkBegan: TimeInterval?
    private var lastStamp: TimeInterval?
    /// The view the display link belongs to. A `CADisplayLink` on macOS comes from a view, so
    /// the clock cannot make its own — the window controller lends it one.
    private weak var host: NSView?

    init(drive: Drive = .automatic, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.drive = drive
        self.now = now
        super.init()
    }

    /// Awake and drawing every frame, as opposed to parked or stopped.
    var isRunning: Bool { isStarted && parkedUntil == nil }

    // MARK: Running

    /// Lends the clock the view its display link comes from. Called once the window has a
    /// hosting view; until then an automatic clock falls back to a timer, which is correct but
    /// not synchronised to the display.
    func attach(to view: NSView?) {
        guard host !== view else { return }
        host = view
        // Old display link belonged to the previous view; tear it down so the next resume creates one on `view`.
        teardownLink()
        guard isRunning else { return }
        resume()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        parkedUntil = nil
        pending = 0
        lastStamp = nil
        installPowerObserverIfNeeded()
        resume()
    }

    /// Everything down: no link, no sleep, no frames. What hiding the face does, and the reason
    /// a face nobody can see costs nothing at all rather than one wake a second.
    func stop() {
        isStarted = false
        parkedUntil = nil
        pending = 0
        parkBegan = nil
        lastStamp = nil
        teardownLink()
        removePowerObserver()
        sleeper?.cancel()
        sleeper = nil
    }

    /// An event arrived. Ends any park immediately — a face that was told something and answers
    /// a second later has not reacted, it has caught up.
    func wake() {
        guard isStarted, parkedUntil != nil else { return }
        parkedUntil = nil
        sleeper?.cancel()
        sleeper = nil
        // The time already slept goes to the reducer with the next frame. Without this an
        // automatic park cut short by an event loses its elapsed time entirely — the sleeper
        // that would have measured it was just cancelled — and every interrupted park pushes
        // the blink and wander schedules late by its length. Manual drives never set
        // `parkBegan`: their time arrives through `tick(dt:)` even mid-park.
        if let began = parkBegan {
            pending += max(0, now() - began)
            parkBegan = nil
        }
        resume()
    }

    // MARK: Time

    /// Hands the clock the time that has passed. The only way anything advances.
    func tick(dt: TimeInterval) {
        guard isStarted, let onStep else { return }
        pending += max(0, dt)
        // Mid-park and not there yet. This is the branch that has to draw nothing: reaching the
        // reducer here would be a frame, and the whole point of a park is that there are none.
        if let parkedUntil, pending < parkedUntil { return }

        let elapsed = pending
        pending = 0
        parkedUntil = nil
        framesDrawn += 1
        apply(onStep(elapsed))
    }

    private func apply(_ activity: EyesActivity) {
        switch activity {
        case .running:
            resume()
        case .park(let interval):
            parkedUntil = max(0, interval)
            suspend()
            scheduleWake(after: max(0, interval))
        }
    }

    /// Time from whatever drove this frame, measured rather than assumed: the sleep that ends a
    /// park overshoots by however long the main queue was busy, and the reducer is owed the
    /// interval that really passed.
    fileprivate func tickNow() {
        let stamp = now()
        let dt = lastStamp.map { stamp - $0 } ?? 0
        lastStamp = stamp
        tick(dt: dt)
    }

    // MARK: The hardware

    /// Caps ProMotion 120 Hz displays to 60 Hz (30 Hz in Low Power Mode) — notch eyes do not need
    /// 120fps CPU Canvas redraws.
    static func preferredFrameRateRange(lowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) -> CAFrameRateRange {
        if lowPowerMode {
            CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        } else {
            CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        }
    }

    private func resume() {
        guard drive == .automatic, isStarted, sleeper == nil else { return }
        if let link {
            guard link.isPaused else { return }
            lastStamp = now()
            link.preferredFrameRateRange = Self.preferredFrameRateRange()
            link.isPaused = false
            return
        }
        guard fallback == nil else { return }
        lastStamp = now()
        if let host {
            // The link retains its target, and the clock owns the link: a direct target would
            // keep the clock alive for as long as nothing invalidated it.
            let link = host.displayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.fired))
            link.preferredFrameRateRange = Self.preferredFrameRateRange()
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            // No view yet. A timer is not frame-accurate, but a face that does not move until a
            // window finishes coming up is a face that looks broken for the first second.
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tickNow() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fallback = timer
        }
    }

    /// Pauses the display link in place during a park instead of invalidating and reallocating it
    /// every 0.3–1 s.
    private func suspend() {
        link?.isPaused = true
        fallback?.invalidate()
        fallback = nil
        lastStamp = nil
    }

    private func teardownLink() {
        link?.invalidate()
        link = nil
        fallback?.invalidate()
        fallback = nil
        lastStamp = nil
    }

    private func installPowerObserverIfNeeded() {
        guard drive == .automatic, powerObserver == nil else { return }
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.link?.preferredFrameRateRange = Self.preferredFrameRateRange()
            }
        }
    }

    private func removePowerObserver() {
        if let powerObserver {
            NotificationCenter.default.removeObserver(powerObserver)
            self.powerObserver = nil
        }
    }

    private func scheduleWake(after interval: TimeInterval) {
        guard drive == .automatic else { return }
        sleeper?.cancel()
        let parked = now()
        parkBegan = parked
        sleeper = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(interval))
            guard let self, !Task.isCancelled, self.isStarted else { return }
            self.sleeper = nil
            self.lastStamp = nil
            // This park ran to term, and the tick below carries its whole length — a `wake()`
            // arriving later must not credit it a second time.
            self.parkBegan = nil
            self.tick(dt: self.now() - parked)
        }
    }
}

/// The display link's target, holding the clock weakly. See `EyeClock.resume()`.
@MainActor
private final class DisplayLinkTarget: NSObject {
    private weak var clock: EyeClock?

    init(_ clock: EyeClock) {
        self.clock = clock
    }

    @objc func fired() {
        clock?.tickNow()
    }
}
