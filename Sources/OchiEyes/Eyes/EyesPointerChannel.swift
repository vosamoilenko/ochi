import CoreGraphics
import Foundation

/// The pointer, turned into gaze.
///
/// Fed straight off a global mouse-moved monitor, which means **every pixel of every mouse move
/// anywhere on any screen**, whether or not this app is in front. That is the entire design
/// constraint: a channel that woke the face on each of those samples would be a notch that costs
/// CPU while you drag a window in another app (`EyeCostTests` measures this).
///
/// So two gates, cheapest first, and both of them are questions this channel answers rather than
/// the reducer: has enough time passed, and has the gaze actually moved. Neither one asks *where*
/// the pointer is. It used to — a pointer more than a couple of notch-widths away was dropped
/// unless it was flinging — and the result was a face that tracked you inside a small box around
/// the cutout and stared past you everywhere else. The pointer is followed wherever it is now, on
/// whichever window it is over, because a face that only looks at you when you approach it reads
/// as broken rather than as restrained.
@MainActor
final class EyesPointerChannel {
    private let sink: EyesEventSink
    /// The cutout in global, origin-bottom-left coordinates — `NotchGeometry.notchRect`. Reassigned
    /// rather than captured, because the notch moves when the display does. Where the face *is*:
    /// gaze is measured from its centre.
    var notch: CGRect
    /// The screen the notch is on, in the same coordinates. Where the pointer can *get to*: this
    /// is what one gaze unit is scaled against, so the far edge of the display is a full glance
    /// and everything in between is proportional. Scaling against the cutout instead — which is
    /// what this did — pegged the eyes at full deflection about a hundred points out, so every
    /// pointer anywhere on the screen looked identical to the face.
    ///
    /// Empty means "not measured yet", and then the notch stands in for it.
    var field: CGRect
    /// `EyesSettings.followsPointer`, pushed in by whoever reads preferences. Not read here: a
    /// channel that reached for `Preferences` would be a second place the setting is interpreted.
    var isEnabled: Bool

    /// The last sample that was actually sent — the baseline for both the rate gate and the speed.
    private var lastSent: (gaze: GazePoint, speed: Double, at: TimeInterval)?

    init(sink: EyesEventSink, notch: CGRect, field: CGRect = .zero, isEnabled: Bool = true) {
        self.sink = sink
        self.notch = notch
        self.field = field
        self.isEnabled = isEnabled
    }

    /// 20Hz. Fast enough that a gaze following the pointer does not stutter — the reducer springs
    /// between samples anyway — and slow enough that a 500-sample second becomes twenty events.
    static let minimumInterval: TimeInterval = 0.05
    /// Below this much movement and this much change in speed, a sample says nothing the last one
    /// did not. A gaze unit is now half a display, so this is a few points of pointer travel —
    /// under it the renderer could not draw the difference.
    static let minimumTravel: Double = 0.005
    /// Companion to `minimumTravel`, in gaze units per second and scaled to match it: a display
    /// wide glance is about two units, so a quarter of a unit per second was a change no pointer
    /// ever made and the travel gate was effectively alone.
    static let minimumSpeedChange: Double = 0.05

    /// One pointer sample. `now` is injectable because the rate limit is the interesting claim
    /// here and a test that had to sleep for a real second to make it could not make it 500 times.
    func pointerMoved(to point: CGPoint, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard isEnabled else { return }

        // First gate, and the one that runs on nearly every sample: has enough time passed. A
        // clock comparison is all a dropped move costs, which is what lets this sit on a global
        // monitor at all.
        if let last = lastSent, now - last.at < Self.minimumInterval { return }

        let gaze = Self.rawGaze(for: point, notch: notch, field: field).clamped
        let speed: Double
        if let last = lastSent, now > last.at {
            let dx = gaze.x - last.gaze.x
            let dy = gaze.y - last.gaze.y
            speed = (dx * dx + dy * dy).squareRoot() / (now - last.at)
        } else {
            // The first sample has nothing to be a speed against, and guessing one would make the
            // face flinch at whatever the pointer happened to be doing when the app launched.
            speed = 0
        }

        // Second gate: nothing changed. A pointer parked with a hand resting on the mouse emits a
        // slow trickle of identical samples, and each one would otherwise wake a display link.
        if let last = lastSent {
            let dx = gaze.x - last.gaze.x
            let dy = gaze.y - last.gaze.y
            let travel = (dx * dx + dy * dy).squareRoot()
            if travel < Self.minimumTravel, abs(speed - last.speed) < Self.minimumSpeedChange {
                return
            }
        }

        lastSent = (gaze, speed, now)
        sink.send(.pointer(gaze, speed: speed))
    }

    /// Forget the baseline. Called when the channel is switched off or the notch moves, so the
    /// next sample is a first sample rather than a speed computed across a discontinuity — a
    /// display change would otherwise read as the pointer teleporting at enormous speed.
    func reset() {
        lastSent = nil
    }

    /// A global screen point as gaze, **unclamped**.
    ///
    /// Origin-bottom-left, which is what `NSEvent.mouseLocation` and `NotchGeometry` both work in,
    /// so `+y` here is up and up is where the face looks.
    ///
    /// Measured from the cutout, scaled to the display. Half the screen's width horizontally, so
    /// either edge is a full glance and the middle is straight ahead; the screen's whole height
    /// vertically, because the notch sits on the top edge and every pointer is therefore below it
    /// — halving that reach would peg the eyes down for anything past the menu bar, which is
    /// almost everything.
    ///
    /// The two axes are scaled differently on purpose. It was one isotropic scale off the notch's
    /// half-width, and that is the thing that made a wide display's far corner and a point just
    /// outside the cutout the same gaze.
    static func rawGaze(for point: CGPoint, notch: CGRect, field: CGRect) -> GazePoint {
        let reachX = max(field.width / 2, notch.width / 2)
        let reachY = max(field.height, notch.height)
        guard reachX > 0, reachY > 0 else { return .ahead }
        return GazePoint(
            x: (point.x - notch.midX) / reachX,
            y: (point.y - notch.midY) / reachY
        )
    }
}
