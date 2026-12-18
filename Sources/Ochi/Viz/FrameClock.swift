import AppKit
import QuartzCore

enum FrameActivity: Sendable, Equatable {
    case running
    case park(until: TimeInterval)
}

@MainActor
final class FrameClock: NSObject {
    var onStep: ((TimeInterval) -> FrameActivity)?

    enum Drive: Equatable, Sendable {
        case automatic
        case manual
    }

    private let drive: Drive
    private let now: () -> TimeInterval

    private(set) var framesDrawn = 0
    private(set) var isStarted = false
    private(set) var parkedUntil: TimeInterval?
    private var pending: TimeInterval = 0

    private var link: CADisplayLink?
    private var fallback: Timer?
    private var sleeper: Task<Void, Never>?
    private var lastStamp: TimeInterval?
    private weak var host: NSView?

    init(drive: Drive = .automatic, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.drive = drive
        self.now = now
        super.init()
    }

    var isRunning: Bool { isStarted && parkedUntil == nil }

    // MARK: Running

    func attach(to view: NSView?) {
        guard host !== view else { return }
        host = view
        guard isRunning else { return }
        suspend()
        resume()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        parkedUntil = nil
        pending = 0
        lastStamp = nil
        resume()
    }

    func stop() {
        isStarted = false
        parkedUntil = nil
        pending = 0
        lastStamp = nil
        suspend()
        sleeper?.cancel()
        sleeper = nil
    }

    // MARK: Time

    func tick(dt: TimeInterval) {
        guard isStarted, let onStep else { return }
        pending += max(0, dt)
        if let parkedUntil, pending < parkedUntil { return }

        let elapsed = pending
        pending = 0
        parkedUntil = nil
        framesDrawn += 1
        apply(onStep(elapsed))
    }

    private func apply(_ activity: FrameActivity) {
        switch activity {
        case .running:
            resume()
        case .park(let interval):
            parkedUntil = max(0, interval)
            suspend()
            scheduleWake(after: max(0, interval))
        }
    }

    /// Measured, not assumed: the sleep that ends a park overshoots by however long the main queue was busy.
    fileprivate func tickNow() {
        let stamp = now()
        let dt = lastStamp.map { stamp - $0 } ?? 0
        lastStamp = stamp
        tick(dt: dt)
    }

    // MARK: The hardware

    private func resume() {
        guard drive == .automatic, isStarted, link == nil, fallback == nil, sleeper == nil else { return }
        lastStamp = now()
        if let host {
            // The link retains its target and the clock owns the link, so a direct target would be a retain cycle.
            let link = host.displayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.fired))
            // Cap to 60 Hz on ProMotion displays: matches the exposure tape's 60 ticks/s and avoids 120 Hz SwiftUI/Metal churn.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tickNow() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fallback = timer
        }
    }

    private func suspend() {
        link?.invalidate()
        link = nil
        fallback?.invalidate()
        fallback = nil
        lastStamp = nil
    }

    private func scheduleWake(after interval: TimeInterval) {
        guard drive == .automatic else { return }
        sleeper?.cancel()
        let parked = now()
        sleeper = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(interval))
            guard let self, !Task.isCancelled, self.isStarted else { return }
            self.sleeper = nil
            self.lastStamp = nil
            self.tick(dt: self.now() - parked)
        }
    }
}

@MainActor
private final class DisplayLinkTarget: NSObject {
    private weak var clock: FrameClock?

    init(_ clock: FrameClock) {
        self.clock = clock
    }

    @objc func fired() {
        clock?.tickNow()
    }
}
