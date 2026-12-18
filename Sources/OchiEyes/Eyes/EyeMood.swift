import Foundation

/// What one emotion does to a pair of eyes, as numbers. The translation layer between a name
/// a caller sent over a socket and the geometry the renderer draws.
///
/// Public because `EyesState` carries one: the pose a morph set out from (`EyesState.origin`)
/// is a shape, not a name — an interrupted morph starts from wherever the face actually was,
/// which is a blend no emotion has a word for.
public struct MoodShape: Sendable, Hashable {
    /// Lid aperture the mood wants, 0-1.
    public var openness: Double = 1
    /// Bottom arc over the eye — the smile.
    public var smile: Double = 0
    /// Top wedge in from the inner corner — the frown.
    public var wedge: Double = 0
    /// Flat top lid hanging down — the droop.
    public var droop: Double = 0
    /// Resting vertical squash. Below 1 is squashed, above is stretched.
    public var squash: Double = 1
    /// How far the gaze is pulled toward centre, 0-1.
    public var centring: Double = 0
    /// Multiplier on the blink rate.
    public var blinkRate: Double = 1
    /// Multiplier on how often the gaze wanders.
    public var wanderRate: Double = 1
    /// How much glow the eyes carry, 0-1.
    public var glow: Double = 0
    /// Horizontal shake amplitude, in face units.
    public var shake: Double = 0
    /// Seconds the mood holds at full strength before decaying back to neutral.
    public var hold: TimeInterval = 2

    /// Fixed head roll, in radians, positive clockwise. The whole eye pair rotates with it and
    /// the blink closes along it — the third rotation axis the bloub write-up argued for
    /// (`docs/learnings/what-bloub-does-better-than-our-face.md`). `confused` tilts here, where
    /// it used to fake the tilt with per-eye lid asymmetry.
    public var roll: Double = 0

    /// Head roll per unit of horizontal gaze, in radians. The head cocks toward whatever the
    /// eyes went to — `curious`'s gesture, which used to be faked by growing the near eye.
    public var rollGaze: Double = 0

    public init(
        openness: Double = 1,
        smile: Double = 0,
        wedge: Double = 0,
        droop: Double = 0,
        squash: Double = 1,
        centring: Double = 0,
        blinkRate: Double = 1,
        wanderRate: Double = 1,
        glow: Double = 0,
        shake: Double = 0,
        hold: TimeInterval = 2,
        roll: Double = 0,
        rollGaze: Double = 0
    ) {
        self.openness = openness
        self.smile = smile
        self.wedge = wedge
        self.droop = droop
        self.squash = squash
        self.centring = centring
        self.blinkRate = blinkRate
        self.wanderRate = wanderRate
        self.glow = glow
        self.shake = shake
        self.hold = hold
        self.roll = roll
        self.rollGaze = rollGaze
    }

    /// Every field lerped independently — bloub's whole interpolator, and the reason an
    /// interrupted morph can set off from a pose no table row names. `hold` is deliberately
    /// `b`'s: it is a schedule, not geometry, and half a hold is not a look anyone asked for.
    public static func mix(_ a: MoodShape, _ b: MoodShape, _ t: Double) -> MoodShape {
        let t = min(1, max(0, t))
        func lerp(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        return MoodShape(
            openness: lerp(a.openness, b.openness),
            smile: lerp(a.smile, b.smile),
            wedge: lerp(a.wedge, b.wedge),
            droop: lerp(a.droop, b.droop),
            squash: lerp(a.squash, b.squash),
            centring: lerp(a.centring, b.centring),
            blinkRate: lerp(a.blinkRate, b.blinkRate),
            wanderRate: lerp(a.wanderRate, b.wanderRate),
            glow: lerp(a.glow, b.glow),
            shake: lerp(a.shake, b.shake),
            hold: b.hold,
            roll: lerp(a.roll, b.roll),
            rollGaze: lerp(a.rollGaze, b.rollGaze)
        )
    }

    /// The table, derived from FluxGarage RoboEyes by way of `Prototypes/viz-lab/src/viz/eyes.ts`.
    /// Every case is distinct in at least one field, because a mood that resolves to another
    /// mood's geometry is a mood the user can send and never see.
    public static func of(_ emotion: Emotion) -> MoodShape {
        switch emotion {
        case .neutral:
            return MoodShape()

        case .happy:
            // The smile is a bottom arc masking into the eye, so the lid also has to come down
            // a little or the arc eats a box that is still full height and reads as a squint.
            return MoodShape(
                openness: 0.86, smile: 0.62, squash: 0.94, blinkRate: 1.15,
                wanderRate: 1.2, glow: 0.2, hold: 2.4
            )

        case .angry:
            return MoodShape(
                openness: 0.78, wedge: 0.68, squash: 0.9, centring: 0.55,
                blinkRate: 0.7, wanderRate: 0.6, glow: 0.28, hold: 2.6
            )

        case .tired:
            // Tired blinks nearly twice as often and looks around half as much. Both are the
            // documented direction for drowsiness, and together they read as tired far faster
            // than the droopy lid does on its own.
            return MoodShape(
                openness: 0.5, droop: 0.55, squash: 0.88, blinkRate: 1.9,
                wanderRate: 0.5, hold: 4
            )

        case .curious:
            // The head-cock lives in `rollGaze`: the whole pair tilts toward whatever the gaze
            // went to, about nine degrees at full deflection. It used to be a per-eye scale
            // hack, and the seam was the blink still closing dead level.
            return MoodShape(
                openness: 1.08, squash: 1.04, blinkRate: 0.85, wanderRate: 1.8,
                glow: 0.22, hold: 3, rollGaze: 0.16
            )

        case .alert:
            // Snapped to centre with blinks all but off. A face that blinks while alert reads
            // as merely awake, so this is the one mood allowed to nearly stop the scheduler.
            return MoodShape(
                openness: 1.14, squash: 1.06, centring: 0.95, blinkRate: 0.15,
                wanderRate: 0.2, glow: 0.6, hold: 1.6
            )

        case .confused:
            // A fixed tilt rather than asymmetric lids: the puzzled head-cant is a rotation,
            // and now that the renderer has one it does not need two different eyes to fake it.
            return MoodShape(
                openness: 0.92, droop: 0.18, squash: 0.97, blinkRate: 1.2,
                wanderRate: 2.4, glow: 0.1, shake: 0.02, hold: 3,
                roll: 0.13
            )

        case .laugh:
            // Short by design: a shake that outlasts a second stops being a laugh and starts
            // being a malfunction, so the hold is under the shake spring's own decay.
            return MoodShape(
                openness: 0.6, smile: 0.75, squash: 0.86, blinkRate: 0.8,
                wanderRate: 0.4, glow: 0.24, shake: 0.055, hold: 0.7
            )

        case .focused:
            return MoodShape(
                openness: 0.72, squash: 0.95, centring: 0.8, blinkRate: 0.45,
                wanderRate: 0.25, glow: 0.34, hold: 5
            )

        case .surprised:
            // One beat. The pop lives in the squash spring's stretch impulse, not here; this
            // is only where the lids end up while that impulse rings out.
            return MoodShape(
                openness: 1.2, squash: 1.12, centring: 0.6, blinkRate: 0.3,
                wanderRate: 0.3, glow: 0.45, hold: 0.5
            )
        }
    }
}
