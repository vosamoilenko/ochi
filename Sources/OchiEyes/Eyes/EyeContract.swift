import CoreGraphics
import Foundation

// The types every part of the face agrees on. Nothing here draws, schedules, or reads a
// preference: the reducer, the renderer, the clock and the four trigger channels all speak
// in these and nothing else, so a change to how an eye *looks* cannot reach the thing that
// decides when it blinks, and a new trigger channel cannot invent a new kind of feeling.
//
// Everything is a value type and every transition is a pure function of state plus input.
// That is not style — it is the only way the timing claims (a blink lasts 100-150ms, a 20°
// saccade takes ~65ms, the eyes are 15-20 blinks per minute) can be asserted by a test that
// runs a simulated hour in a millisecond and never opens a window.

// MARK: - Feeling

/// What the face is doing. Deliberately small and deliberately not a mood *value*: a caller
/// sending a feeling over a socket should not have to know that "tired" means droopy lids
/// rather than half-closed ones. `MoodShape` owns that translation.
public enum Emotion: String, CaseIterable, Sendable, Codable {
    /// The resting face. Every other emotion decays back to this.
    case neutral
    /// Smile eyes — the lower lid arcs up over the pupil.
    case happy
    /// Inner-top wedge lids.
    case angry
    /// Droopy straight lids, slow gaze, more blinks.
    case tired
    /// Wide, and the head cocks toward whatever the gaze went to.
    case curious
    /// Snapped to centre, lids wide, blink suppressed.
    case alert
    /// A canted head and a wandering gaze that will not settle.
    case confused
    /// The shake — a short burst that decays fast.
    case laugh
    /// Narrowed and still. What the face does while the app is working.
    case focused
    /// A one-beat pop: wide, then squash back.
    case surprised
}

/// A point in the face's own space. `(0, 0)` is straight ahead, `±1` is as far as the eye
/// travels before it would leave its socket. Not pixels: the renderer owns how far one unit
/// is, and the reducer must stay valid when the wing gets wider.
public struct GazePoint: Sendable, Equatable, Codable {
    public var x: Double
    public var y: Double

    public static let ahead = GazePoint(x: 0, y: 0)

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// Clamped to the unit square, because every producer of one of these is either a random
    /// draw or a pointer position divided by a screen width, and both overshoot.
    public var clamped: GazePoint {
        GazePoint(x: min(1, max(-1, x)), y: min(1, max(-1, y)))
    }

    /// Clamped to a wider square, for the deliberate looks that may press past the socket.
    /// `limit` is `1 + overdrive`: a face allowed to strain toward a far corner is still not
    /// allowed to be sent to infinity by a script that divided by zero.
    public func clamped(limit: Double) -> GazePoint {
        let l = max(1, limit)
        return GazePoint(x: min(l, max(-l, x)), y: min(l, max(-l, y)))
    }

    /// Angular distance from another gaze point, in degrees of visual angle. The saccade
    /// model's input: main sequence is a relation on *degrees*, so the conversion from face
    /// units has to live somewhere, and it lives here.
    public func degrees(to other: GazePoint) -> Double {
        let dx = (other.x - x) * Self.halfFieldDegrees
        let dy = (other.y - y) * Self.halfFieldDegrees
        return (dx * dx + dy * dy).squareRoot()
    }

    /// How much visual angle one unit of gaze travel stands for. A real eye's comfortable
    /// excursion before the head joins in is about 15°, and the face has no head.
    public static let halfFieldDegrees: Double = 15
}

// MARK: - Events

/// Anything that can happen to the face, from any channel. A channel's whole job is to turn
/// what it saw into one of these; nothing downstream knows or cares whether a feeling arrived
/// over HTTP, from NotchClipboard, or from the pointer.
public enum EyesEvent: Sendable, Equatable {
    /// Feel something. `intensity` scales how far the mood is pushed (0 is a no-op, 1 is the
    /// full expression); `hold` is how long before it starts decaying back to neutral, and
    /// `nil` takes `MoodShape.hold` for that emotion.
    case emote(Emotion, intensity: Double, hold: TimeInterval?)
    /// Look somewhere, now. A deliberate gaze target — the reducer will saccade to it rather
    /// than snap, because a jump with no saccade is the thing that makes eyes read as a GIF.
    case look(GazePoint)
    /// The pointer moved. `speed` is in gaze units per second: the reducer decides whether
    /// that is fast enough to be worth noticing, so a channel never has to guess a threshold.
    case pointer(GazePoint, speed: Double)
    /// Blink on the next frame, whatever the schedule thought.
    case blinkNow
    /// Something is going on that deserves attention, 0-1. Suppresses blinks and pulls the
    /// gaze toward centre while it lasts. Audio loudness and app activity both land here.
    case attention(Double)
    /// Stay awake. `hold: nil` **latches** — the face will not go under again until `.rest`
    /// arrives, however long the machine stays quiet. A number is a timer instead.
    ///
    /// A latch rather than a long hold because the thing it models is a condition, not a
    /// moment: a session that has stopped and is waiting for an answer is still waiting an
    /// hour later, and a face that had drifted off by then would be a face that gave up on
    /// the one job it was given.
    case wake(hold: TimeInterval?)
    /// Release the latch. Whatever was being minded has been answered, and the face may sink
    /// again on the machine's own schedule.
    case rest
    /// Wear a colour. `hold: nil` holds it until something clears it — the same latch/timer
    /// split `.wake` has, and for the same reason: "Claude is talking to you" is a moment, and
    /// "this face is themed blue" is a setting somebody made.
    ///
    /// A `nil` tint clears back to the preference. The colour does not cut in or out: it is a
    /// sprung blend from whatever is on screen, so a three-second flash is a wash rather than
    /// two hard frames.
    case tint(EyeTint?, hold: TimeInterval?)
}

// MARK: - Colour

/// A colour the face is wearing over its preferences. Two surfaces, each optional, because they
/// are read against each other: a caller flashing the eyes orange means the eyes, and a caller
/// theming the wing means the wing, and neither should have to name the other to leave it alone.
///
/// 24-bit sRGB, the same spelling `EyesSettings` stores — the contract has no `Color`, and it
/// stays that way for the reason nothing else here draws.
public struct EyeTint: Sendable, Equatable, Hashable {
    /// What the eyes wear. `nil` leaves them on the preference.
    public var eyes: UInt32?
    /// What the wing and the cutout strip wear. `nil` leaves them on the preference.
    public var band: UInt32?

    public init(eyes: UInt32? = nil, band: UInt32? = nil) {
        self.eyes = eyes
        self.band = band
    }

    /// Whether this asks for anything at all. An empty tint is a caller who named no surface,
    /// and is treated as a clear rather than as an invisible state the face can be stuck in.
    public var isEmpty: Bool { eyes == nil && band == nil }

    /// One channel-wise mix, `t` of the way from `base` to `tint`. Plain 8-bit interpolation:
    /// what is being crossed here is a wash over a second, not a gradient anyone will hold a
    /// dropper to, and a linear-light detour would cost a pow per channel per frame to move the
    /// midpoint of a flash nobody is measuring.
    public static func blend(_ base: UInt32, _ tint: UInt32, _ t: Double) -> UInt32 {
        let amount = min(1, max(0, t))
        guard amount > 0 else { return base }
        guard amount < 1 else { return tint }
        var out: UInt32 = 0
        for shift in stride(from: 16, through: 0, by: -8) {
            let a = Double((base >> UInt32(shift)) & 0xFF)
            let b = Double((tint >> UInt32(shift)) & 0xFF)
            let mixed = UInt32((a + (b - a) * amount).rounded())
            out |= min(0xFF, mixed) << UInt32(shift)
        }
        return out
    }
}

/// What the face's surfaces are before anything tints them — the two colour preferences, handed
/// to the renderer rather than read by it. The seam that keeps `EyeReducer.render` the only
/// place a colour is decided: the view is given a number to fill with, not a base and a tint and
/// the arithmetic to combine them.
public struct EyePalette: Sendable, Equatable, Hashable {
    public var eyes: UInt32
    public var band: UInt32

    public init(eyes: UInt32 = 0xFFFFFF, band: UInt32 = 0x000000) {
        self.eyes = eyes
        self.band = band
    }
}

// MARK: - Sleep

/// When the face gets drowsy, when it is under, and how dark it goes. A preference in three
/// numbers, arriving as input for the same reason `liveliness` does — the reducer reads no
/// defaults and owns no clock.
public struct SleepCurve: Sendable, Equatable {
    /// Seconds of machine quiet before the lids start to fall.
    public var drowsyAfter: TimeInterval
    /// Seconds of quiet before the face is fully under.
    public var asleepAfter: TimeInterval
    /// What `EyesRender.dim` bottoms out at. Not zero: eyes that vanish read as a face that
    /// crashed, and the whole point of the sliver is that something is still there.
    public var dimFloor: Double

    public init(
        drowsyAfter: TimeInterval = 120,
        asleepAfter: TimeInterval = 600,
        dimFloor: Double = 0.18
    ) {
        self.drowsyAfter = max(0, drowsyAfter)
        // Strictly after, never equal: the ramp divides by the gap between them.
        self.asleepAfter = max(self.drowsyAfter + 1, asleepAfter)
        self.dimFloor = min(1, max(0, dimFloor))
    }

    /// How far under the face should be at this much quiet, 0 awake to 1 asleep. Linear
    /// between the two marks — the easing is the spring's job, and putting a curve here as
    /// well would be two shapes fighting over one ramp.
    public func drowsiness(atIdle idle: TimeInterval) -> Double {
        guard idle > drowsyAfter else { return 0 }
        guard idle < asleepAfter else { return 1 }
        return (idle - drowsyAfter) / (asleepAfter - drowsyAfter)
    }
}

// MARK: - Randomness

/// Where the face's unpredictability comes from, injected rather than reached for. Every
/// interesting claim about the face is a claim about a *distribution* — blinks per minute,
/// how often the gaze wanders — and a test cannot make one against `Double.random`.
public protocol RandomSource: Sendable {
    /// Uniform in `[0, 1)`.
    mutating func unit() -> Double
}

/// The deterministic one. Also the shipping one: a seeded stream is as unpredictable as the
/// face needs, and having production and test run the identical generator means a failing
/// seed is a bug that can be replayed rather than a flake to re-run.
public struct SeededRandom: RandomSource, Sendable, Equatable {
    private var state: UInt64

    public init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    public mutating func unit() -> Double {
        // splitmix64 — small, no dependency, and good enough for a face.
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return Double(z >> 11) * (1.0 / 9007199254740992.0)
    }

    /// Standard normal, for the interval distributions that are not uniform. Box-Muller,
    /// one value per call because the second is not worth the state to keep.
    public mutating func normal() -> Double {
        let u1 = max(unit(), 1e-12)
        let u2 = unit()
        return (-2 * Foundation.log(u1)).squareRoot() * Foundation.cos(2 * .pi * u2)
    }
}

// MARK: - Springs

/// A one-dimensional spring, critically damped unless a caller says otherwise. The repo's motion
/// rule is snappy and near-critical (DESIGN.md §6) and this is that rule made into a value: no
/// overshoot at the default damping, and no configuration beyond the one number a designer
/// actually thinks in — how long until it is there. The face lowers the ratio in two places on
/// purpose, because squash and shake are the two things that are supposed to overshoot.
public struct Spring: Sendable, Equatable {
    public var value: Double
    public var velocity: Double

    public init(value: Double = 0, velocity: Double = 0) {
        self.value = value
        self.velocity = velocity
    }

    /// One step toward `target`. `response` is roughly the time to settle in seconds;
    /// `damping` below 1 overshoots, which is exactly what a squash wants and a lid does not.
    public func stepped(
        toward target: Double,
        response: Double,
        damping: Double = 1,
        dt: TimeInterval
    ) -> Spring {
        let omega = 2 * Double.pi / max(response, 1e-4)
        // Semi-implicit Euler: stable at the frame rates a parked clock produces, where an
        // explicit integrator blows up the first time a long sleep hands it a 200ms step.
        let step = min(dt, 1.0 / 30)
        var next = self
        let acceleration = -omega * omega * (next.value - target) - 2 * damping * omega * next.velocity
        next.velocity += acceleration * step
        next.value += next.velocity * step
        // Any remainder of a long step is run again rather than dropped, so a wake after a
        // second of sleep lands where it would have if every frame had been drawn.
        if dt > step {
            return next.stepped(toward: target, response: response, damping: damping, dt: dt - step)
        }
        return next
    }

    /// Whether this has stopped moving to within what a 2× display can show.
    public func isSettled(at target: Double, epsilon: Double = 0.002) -> Bool {
        abs(value - target) < epsilon && abs(velocity) < epsilon * 8
    }
}

// MARK: - State

/// Where the blink scheduler is. Separate from the reducer's state so `Blink` can be tested
/// as the thing it is — a clock with a refractory period and a suppression rule.
public struct BlinkState: Sendable, Equatable {
    /// Seconds until the next scheduled blink. Counts down; a blink is due at or below zero.
    public var countdown: TimeInterval
    /// How far through a closure, in seconds. `nil` means the lids are not moving.
    public var phase: TimeInterval?
    /// Seconds since the last closure ended, for the refractory rule.
    public var sinceLast: TimeInterval
    /// A blink the attention rule postponed. Fires as a rebound the moment attention drops.
    public var isPostponed: Bool
    /// Seconds the closing half of the current blink takes, sampled per blink. The two halves
    /// are stored rather than derived because a blink is asymmetric — the lid falls faster
    /// than it lifts — and the renderer has to know where in which half it is.
    public var down: TimeInterval
    /// Seconds the reopening half takes. Always the longer of the two.
    public var up: TimeInterval

    public init(
        countdown: TimeInterval = 2,
        phase: TimeInterval? = nil,
        sinceLast: TimeInterval = 0,
        isPostponed: Bool = false,
        down: TimeInterval = 0.05,
        up: TimeInterval = 0.085
    ) {
        self.countdown = countdown
        self.phase = phase
        self.sinceLast = sinceLast
        self.isPostponed = isPostponed
        self.down = down
        self.up = up
    }
}

/// A saccade in flight. Ballistic on purpose: once it starts, where it lands and how long it
/// takes are fixed, and no new target can steer it mid-flight. That is what a real saccade
/// does, and it is the difference between eyes that flick and eyes that slide.
public struct SaccadeState: Sendable, Equatable {
    public var from: GazePoint
    public var to: GazePoint
    /// Seconds elapsed into the flight.
    public var elapsed: TimeInterval
    /// Total flight time, from the main sequence.
    public var duration: TimeInterval

    public init(from: GazePoint, to: GazePoint, elapsed: TimeInterval = 0, duration: TimeInterval) {
        self.from = from
        self.to = to
        self.elapsed = elapsed
        self.duration = duration
    }

    public var isDone: Bool { elapsed >= duration }
}

/// Everything the face is, right now. One value, and the only thing the reducer touches.
public struct EyesState: Sendable, Equatable {
    /// Where the eyes are actually pointing, in face units. Driven by the saccade in flight
    /// and by drift between saccades — never sprung toward a target directly, because a
    /// sprung eye is a sliding eye.
    public var gaze: GazePoint
    /// Where they would like to be. Set by `look`, by the pointer, and by the wander timer.
    public var target: GazePoint
    /// The flight, when there is one.
    public var saccade: SaccadeState?
    /// Seconds until the idle wander picks a new target.
    public var wander: TimeInterval
    /// Seconds of smooth pursuit left. Non-zero means a target that is *moving* — the pointer —
    /// so the gaze slides after it instead of stepping toward it in a saccade per sample. Set by
    /// every pointer event and run down by the clock, so pursuit ends on its own a quarter of a
    /// second after the pointer stops and the eye goes back to flying between fixations.
    public var pursuit: TimeInterval
    /// Seconds the pointer keeps the gaze even after it stops moving. Longer than `pursuit`,
    /// and it answers a different question: pursuit is whether the target is *moving*, this is
    /// whether it is still the thing being looked *at*. Without it the wander clock took the
    /// gaze back off a parked pointer a quarter of a second after it stopped — which as a pair
    /// of sliding boxes was a fidget and as a whole turned head is the face looking away from
    /// you and then snapping back the moment the mouse twitches.
    public var fixation: TimeInterval
    /// Microsaccade and drift accumulators. Tiny, and the reason a still face still looks alive.
    public var tremor: GazePoint
    public var tremorCountdown: TimeInterval

    public var blink: BlinkState
    /// Lid aperture, 0 shut to 1 wide. Sprung so a mood change moves the lids rather than
    /// cutting to them; the blink multiplies this rather than fighting it.
    public var lid: Spring
    /// Vertical squash. Above 1 is stretch. Carries the Vector-style overshoot on a saccade
    /// landing and on a mood change, and is where the face gets its weight.
    public var squash: Spring
    /// Horizontal shake, for `laugh` and `confused`.
    public var shake: Spring
    /// Head roll, radians, positive clockwise. Sprung toward what the mood and the gaze ask
    /// for, and the renderer rotates the whole eye pair by it — so a blink mid-tilt closes
    /// along the head's own up vector, not the screen's.
    public var roll: Spring
    /// The head's own share of the gaze, per axis, in gaze units rather than radians — so a
    /// `maxYaw` dragged mid-turn changes where the head is pointing without teleporting the
    /// spring. Sprung, and the only sprung thing here whose target is a *position* the eyes
    /// also have: eyes saccade to a new gaze in 50ms and the neck cannot, so the head lags,
    /// the eyes cover the difference, and they slide back as it arrives.
    public var headX: Spring
    public var headY: Spring

    public var emotion: Emotion
    /// The pose the current morph set out from. bloub's `departFige`, held as state: when an
    /// emote interrupts a morph mid-flight the blended pose on screen is snapshotted here and
    /// becomes the new origin, so rapid emotes blend away from what is visible rather than
    /// snapping back to a table row.
    public var origin: MoodShape
    /// Morph progress, 0 at `origin` to 1 at the emotion's own shape. Sprung, and the target
    /// is always 1 — a decay is not the weight falling but a new morph whose destination is
    /// neutral.
    public var emotionWeight: Spring
    /// Seconds left before `emotion` starts decaying back to `neutral`.
    public var emotionHold: TimeInterval
    /// 0-1, from `attention` events. Suppresses blinks and centres the gaze.
    public var attention: Double
    /// How far the current emotion was asked to be expressed, 0-1. The spring's target while
    /// the hold lasts; kept separate from the spring so a decay can be told from a mood that
    /// was only ever sent at half intensity.
    public var emotionIntensity: Double

    /// The colour the face is wearing, if any. Kept through the fade back out — the weight is
    /// what says how much of it is showing, so clearing it on the instant it expires would cut
    /// the colour rather than wash it away.
    public var tint: EyeTint?
    /// Seconds the tint has left. `nil` is "until something clears it"; zero is fading out.
    public var tintHold: TimeInterval?
    /// How much of the tint is showing, 0 to 1. Sprung, which is the whole difference between
    /// a face that flashed a colour and a face that was recoloured for three frames.
    public var tintWeight: Spring

    /// How far under the face is, 0 awake to 1 asleep. Sprung rather than tracked straight
    /// off the idle clock so the way down is never a step and the way back up is a startle:
    /// the lids lift over about a quarter of a second, which is the whole difference between
    /// a face waking and a face cutting to a frame.
    public var drowsiness: Spring
    /// Latched awake. Something is waiting for the human and will still be waiting later, so
    /// no amount of quiet is allowed to close the eyes until it is released.
    public var vigil: Bool
    /// A wake that expires on its own, in seconds. `nil` when there is none. Separate from
    /// `vigil` because the two are answers to different questions — "until told otherwise"
    /// and "for a moment" — and one number cannot spell both.
    public var vigilCountdown: TimeInterval?

    /// Total seconds the face has been awake. Only the renderer uses it, for tremor phase.
    public var elapsed: TimeInterval

    public init(
        gaze: GazePoint = .ahead,
        target: GazePoint = .ahead,
        saccade: SaccadeState? = nil,
        wander: TimeInterval = 1.5,
        pursuit: TimeInterval = 0,
        fixation: TimeInterval = 0,
        tremor: GazePoint = .ahead,
        tremorCountdown: TimeInterval = 0.4,
        blink: BlinkState = BlinkState(),
        lid: Spring = Spring(value: 1),
        squash: Spring = Spring(value: 1),
        shake: Spring = Spring(),
        roll: Spring = Spring(),
        headX: Spring = Spring(),
        headY: Spring = Spring(),
        emotion: Emotion = .neutral,
        origin: MoodShape = MoodShape(),
        emotionWeight: Spring = Spring(value: 1),
        emotionHold: TimeInterval = 0,
        attention: Double = 0,
        emotionIntensity: Double = 0,
        tint: EyeTint? = nil,
        tintHold: TimeInterval? = nil,
        tintWeight: Spring = Spring(),
        drowsiness: Spring = Spring(),
        vigil: Bool = false,
        vigilCountdown: TimeInterval? = nil,
        elapsed: TimeInterval = 0
    ) {
        self.gaze = gaze
        self.target = target
        self.saccade = saccade
        self.wander = wander
        self.pursuit = pursuit
        self.fixation = fixation
        self.tremor = tremor
        self.tremorCountdown = tremorCountdown
        self.blink = blink
        self.lid = lid
        self.squash = squash
        self.shake = shake
        self.roll = roll
        self.headX = headX
        self.headY = headY
        self.emotion = emotion
        self.origin = origin
        self.emotionWeight = emotionWeight
        self.emotionHold = emotionHold
        self.attention = attention
        self.emotionIntensity = emotionIntensity
        self.tint = tint
        self.tintHold = tintHold
        self.tintWeight = tintWeight
        self.drowsiness = drowsiness
        self.vigil = vigil
        self.vigilCountdown = vigilCountdown
        self.elapsed = elapsed
    }
}

// MARK: - Input

/// One frame's worth of the outside world. `dt` is however long the clock actually slept,
/// which after a parked idle can be a whole second — every part of the reducer has to be
/// correct for a 16ms step and a 1000ms one, or a face that woke up would teleport.
public struct EyesInput: Sendable {
    public var dt: TimeInterval
    public var events: [EyesEvent]
    /// How lively the face is allowed to be, 0-1, straight from the user's preference.
    /// Scales wander frequency, blink rate and how far the gaze travels.
    public var liveliness: Double
    /// The user asked the system for less motion. Kills tremor, wander and squash; keeps
    /// blinks, because a face that never blinks is not calmer, it is dead.
    public var reduceMotion: Bool
    /// How far past the socket a deliberate `look` may press, in gaze units. Zero keeps the
    /// unit square; anything above it lets the eyes strain toward a corner they cannot reach.
    public var gazeOverdrive: Double
    /// Multiplier on every head roll — the mood's, the gaze-following cock, and the strain.
    /// A preference, so it arrives as input rather than being read.
    public var rollScale: Double
    /// How much of a gaze the head takes rather than the eyes, 0-1, scaling `HeadPose`'s
    /// share. Zero is the flat picture: no yaw, no pitch, and the eyes keep the whole gaze.
    public var headTurn: Double
    /// The shape of the head that share is taken against. Separate from `headTurn` because the
    /// two answer different questions: this is *what* the head is, `headTurn` is how much of
    /// any gaze it is allowed to take.
    public var headPose: HeadPose.Tuning
    /// Whether an emote that interrupts a morph blends away from the pose on screen (bloub's
    /// `departFige`) or restarts from neutral. On is correct; the switch exists to compare.
    public var freezeOnInterrupt: Bool
    /// Seconds since the human last touched anything on this machine. Read from the system
    /// once per frame and handed in, so the reducer's drowsiness stays a pure function of a
    /// number rather than of a `CGEventSource` call it would have to be given a screen to make.
    ///
    /// Zero is "the user is right here", which is also what the preference being off looks
    /// like — the model pins it, so there is no sleep switch inside the reducer.
    public var idle: TimeInterval
    /// When drowsy starts, when asleep starts, and how dark asleep is.
    public var sleep: SleepCurve

    public init(
        dt: TimeInterval,
        events: [EyesEvent] = [],
        liveliness: Double = 0.6,
        reduceMotion: Bool = false,
        gazeOverdrive: Double = 0,
        rollScale: Double = 1,
        headTurn: Double = 0,
        headPose: HeadPose.Tuning = HeadPose.defaults,
        freezeOnInterrupt: Bool = true,
        idle: TimeInterval = 0,
        sleep: SleepCurve = SleepCurve()
    ) {
        self.dt = dt
        self.events = events
        self.liveliness = liveliness
        self.reduceMotion = reduceMotion
        self.gazeOverdrive = max(0, gazeOverdrive)
        self.rollScale = max(0, rollScale)
        self.headTurn = min(1, max(0, headTurn))
        self.headPose = headPose
        self.freezeOnInterrupt = freezeOnInterrupt
        self.idle = max(0, idle)
        self.sleep = sleep
    }
}

// MARK: - Render

/// What the renderer is handed. A flat description of two eyes at one instant, with every
/// mood already resolved into geometry — the view has no idea what `tired` means, it just
/// draws the lid it is given. This is the seam that lets the drawing be rebuilt without
/// touching a single timing rule.
public struct EyesRender: Sendable, Equatable {
    /// One eye's shape. Two of these per frame — mirror images since the head-cocks moved to
    /// the pair-level `roll`, but kept separate because the wedge still cuts in from each
    /// eye's own inner corner.
    public struct Eye: Sendable, Equatable {
        /// Centre offset from the eye's rest position, in face units.
        public var offset: GazePoint
        /// Width and height multipliers on the resting eye box.
        public var scaleX: Double
        public var scaleY: Double
        /// Lid aperture, 0-1, blink already folded in.
        public var openness: Double
        /// How far a bottom arc rises over the eye, 0-1 — the smile.
        public var smile: Double
        /// How far a top wedge cuts in from the inner corner, 0-1 — the frown.
        public var wedge: Double
        /// How far a flat top lid hangs down, 0-1 — the droop.
        public var droop: Double
        /// Corner radius as a fraction of the smaller dimension.
        public var radius: Double
        /// The projected `z` of this eye on the head's sphere — 1 face-on, `cos sigma` at
        /// rest, 0 at the silhouette. Carried so the spec dump and the tests can see the turn;
        /// the drawing reads `opacity`, which is the only thing depth changes that a fill can
        /// show. The default is 1 because a default-constructed eye has no sphere behind it.
        public var depth: Double
        /// The occlusion fade, 1 until the eye is about to go round the side of the head.
        public var opacity: Double

        public init(
            offset: GazePoint = .ahead,
            scaleX: Double = 1,
            scaleY: Double = 1,
            openness: Double = 1,
            smile: Double = 0,
            wedge: Double = 0,
            droop: Double = 0,
            radius: Double = 0.42,
            depth: Double = 1,
            opacity: Double = 1
        ) {
            self.offset = offset
            self.scaleX = scaleX
            self.scaleY = scaleY
            self.openness = openness
            self.smile = smile
            self.wedge = wedge
            self.droop = droop
            self.radius = radius
            self.depth = depth
            self.opacity = opacity
        }
    }

    public var left: Eye
    public var right: Eye
    /// Whole-face horizontal offset, in face units. The laugh shake.
    public var shake: Double
    /// Whole-pair rotation, radians, positive clockwise. The renderer rotates both eyes —
    /// lids included — around the pair's centre, which is what makes a tilted blink close
    /// along the head's own axis.
    public var roll: Double
    /// Where the head is pointed, radians. Positive yaw turns the face toward screen-right;
    /// positive pitch tips it up. The eyes' positions are the projection of these onto the
    /// screen — see `HeadPose` — and `offset` is what is left of the gaze afterwards.
    public var yaw: Double
    public var pitch: Double
    /// The sphere those two angles were resolved against. Carried rather than read from the
    /// preference by the view, for the reason `eyeHex` is: the reducer has already folded this
    /// head's foreshortening into `scaleX`, and a view that laid the pair out against a
    /// *different* sphere would draw eye boxes that do not belong to the positions they are at.
    /// One number, one place — the same seam the colours got.
    public var head: HeadPose.Tuning
    /// 0-1, how much glow the eyes carry. Attention and `alert` raise it.
    public var glow: Double
    /// How bright the eyes are, 1 awake down to the curve's `dimFloor` asleep. One field
    /// rather than a colour, because what dims is the eyes and not the wing: the wing is
    /// bezel, and bezel that fades reads as a rendering bug.
    public var dim: Double
    /// What to fill the eyes with, 24-bit sRGB — the preference with whatever tint is showing
    /// already mixed in. The view fills with this rather than reaching for the setting, so a
    /// tint cannot be a thing one drawing path honours and another forgets.
    public var eyeHex: UInt32
    /// What to fill the wing and the cutout strip with. Same deal.
    public var bandHex: UInt32

    public init(
        left: Eye,
        right: Eye,
        shake: Double = 0,
        roll: Double = 0,
        yaw: Double = 0,
        pitch: Double = 0,
        head: HeadPose.Tuning = HeadPose.defaults,
        glow: Double = 0,
        dim: Double = 1,
        eyeHex: UInt32 = 0xFFFFFF,
        bandHex: UInt32 = 0x000000
    ) {
        self.left = left
        self.right = right
        self.shake = shake
        self.roll = roll
        self.yaw = yaw
        self.pitch = pitch
        self.head = head
        self.glow = glow
        self.dim = dim
        self.eyeHex = eyeHex
        self.bandHex = bandHex
    }
}

// MARK: - The clock's question

/// What the reducer tells the clock after every step. The whole idle-cost story is this type:
/// a face that is not moving answers `.park(until:)` and the display link is torn down until
/// then, and a face mid-blink answers `.running` and gets every frame the display can give.
public enum EyesActivity: Sendable, Equatable {
    /// Keep drawing at full rate.
    case running
    /// Nothing is moving. Draw nothing more until this many seconds have passed, or until an
    /// event arrives — whichever comes first.
    case park(until: TimeInterval)
}

// MARK: - The sink

/// Where a trigger channel puts what it saw. One method, and the reason the channels —
/// NotchClipboard's recording, the pointer and the loopback listener — do not know
/// about each other or about the window they are feeding. A channel holds one of these and
/// nothing else.
@MainActor
public protocol EyesEventSink: AnyObject {
    func send(_ event: EyesEvent)

    /// A global screen point (origin bottom-left) as the gaze that would look at it. What the
    /// screen-coordinate `look` resolves through: only the face knows where the notch is and
    /// how wide the display around it reaches, so the callers hand it the point and ask.
    func gaze(atScreen point: CGPoint) -> GazePoint
}

public extension EyesEventSink {
    /// A sink with no geometry — a test spy, the settings preview — answers straight ahead,
    /// which is where a face that cannot know where a thing is should look for it.
    func gaze(atScreen point: CGPoint) -> GazePoint { .ahead }
}
