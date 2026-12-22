import SwiftUI

/// Which side of the cutout the wing grows out of.
///
/// Not a pair of booleans: the three arrangements are exclusive, and `both` is not "left and
/// right at once" — it splits the pair one eye per wing, which neither single-sided case does.
public enum WingSide: String, Codable, CaseIterable, Identifiable, Sendable {
    case left
    case right
    case both

    public var id: String { rawValue }

    /// The label on the segmented control.
    public var label: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        case .both: "Both"
        }
    }

    /// Whether a wing is drawn on that side of the cutout.
    var hasLeading: Bool { self != .right }
    var hasTrailing: Bool { self != .left }

    /// Whether the pair is split across two wings — one eye each — rather than sitting together
    /// in one. Only `both` is, and it is the whole reason `both` is a third case.
    var isSplit: Bool { self == .both }

    /// How many wings the band carries, for the width the window is measured at.
    var wingCount: CGFloat { self == .both ? 2 : 1 }
}

/// Everything about the face in the notch, in one value.
///
/// How big an eye should be and how far the wings reach depends on the machine, the display and
/// the person looking at it, so these are preferences with clamps rather than tokens with
/// opinions.
struct EyesSettings: Codable, Equatable, Sendable {
    /// On. The face is the app's status surface, not an extra: the wings read as part of the
    /// hardware and the eyes cost nothing at rest, so there is no state worth shipping in which
    /// the cutout is blank and the user has to go looking for a switch to make it live. The
    /// switch is still here for whoever wants the bezel back.
    var isEnabled = true
    /// How far the wing reaches out from the cutout, in points. In `both` this is each wing's
    /// reach, not the pair's — dragging the slider must not make one arrangement grow twice as
    /// fast as another.
    var wingWidth: Double = 86
    /// Which side of the cutout the face hangs off. Right is the default and the original: a
    /// single wing reads as the hardware having grown a face on the side it keeps it on, where
    /// a symmetric band read as a wider notch with debris in it. `both` is the arrangement that
    /// earns the symmetry back by splitting the pair — one eye per wing, so the cutout is
    /// between the eyes rather than beside them, and the face wears the notch as its nose.
    var wingSide: WingSide = .right
    /// Eye box height as a fraction of the wing's drawable height.
    var eyeSize: Double = 0.52
    /// The band's own colour, stored as 24-bit sRGB. Black is the default and the honest one —
    /// the band exists to read as the bezel continuing — but the bezel is only black on this
    /// machine's hardware, and a band tuned to a wallpaper is the whole reason this is a
    /// preference rather than a token.
    var bandColorHex: UInt32 = 0x000000
    /// How solid the band is. 1 is hardware; below that the menu bar and the desktop come
    /// through and the eyes read as floating on the bezel rather than cut into it.
    ///
    /// Only the wing is affected. Over the cutout the band stays opaque whatever this says —
    /// there is nothing behind the camera to show through, and a translucent strip there is a
    /// seam against the hardware.
    var bandOpacity: Double = 1.0
    /// The eyes themselves. Separate from the band because the two are read against each other:
    /// a band someone has tinted deep blue wants its eyes moved off white, and picking one
    /// colour for both would only ever produce an invisible face.
    var eyeColorHex: UInt32 = 0xFFFFFF
    /// How lively the face is: wander frequency, blink rate and gaze travel all scale off it.
    var liveliness: Double = 0.6
    /// Whether the eyes track the pointer when it comes near or moves fast.
    var followsPointer = true
    /// How far past the socket a deliberate `look` may press, in gaze units. The excess never
    /// moves the eye — it becomes strain: the boxes lean and the head rolls toward the thing
    /// they cannot reach. Zero switches the straining off entirely.
    var gazeOverdrive: Double = 0.25
    /// Multiplier on every head roll — the moods' tilts, the gaze-following cock, the strain.
    /// 1 is the authored amount; 0 pins the pair level; 2 is a face that acts with its neck.
    var rollAmount: Double = 1.0
    /// How much of a gaze the head takes rather than the eyes, 0-1. The eyes stop being two
    /// boxes sliding in a slot and become two points on a sphere: the pair narrows, the gap
    /// closes and the far eye foreshortens, all out of one projection. Zero is the flat face
    /// that shipped before there was a sphere, which is also the fallback if this turns out to
    /// look wrong on a real notch at a real size.
    var headTurn: Double = 0.8
    /// The head that share is turned against — how far apart the eyes are on the sphere, how
    /// far it may yaw and pitch, how much of a gaze it takes, and where an eye rolling off the
    /// silhouette starts to fade. Six numbers rather than six constants because the only way
    /// to judge them is to drag them in front of a real notch; the defaults are the authored
    /// head, and the settings window has a button to put them back.
    var headPose = HeadPose.Tuning()
    /// Whether an emote that lands mid-morph departs from the pose on screen (bloub's
    /// `departFige`) rather than restarting from neutral. On is correct — off exists so the
    /// difference can be seen, which is the only way a motion preference gets judged.
    var freezeOnInterrupt = true
    /// Whether the face falls asleep when the machine goes quiet. On: a face that is awake at
    /// four in the morning in an empty room is a face that is not paying attention to anything,
    /// and the sleep is what makes the waking mean something.
    var sleepEnabled = true
    /// Seconds of quiet before the lids start to fall.
    var drowsyAfter: Double = 120
    /// Seconds of quiet before the face is fully under.
    var asleepAfter: Double = 600
    /// How bright a sleeping face is, as a fraction of an awake one. Not zero — see
    /// `SleepCurve.dimFloor`.
    var dimFloor: Double = 0.18
    /// Whether the loopback listener is running, and where. Off by default: a port nobody
    /// asked for is a port nobody is watching.
    var isHTTPEnabled = false
    var httpPort: Int = 8721
    /// Required in the `X-Nclip-Token` header when the listener is on. Empty means the
    /// listener refuses every request rather than accepting all of them.
    var httpToken: String = ""

    // MARK: Codable

    init() {}

    /// Every key optional, every miss falling back to the default. The synthesized one is
    /// all-or-nothing, and one new field would reset a face someone had tuned.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func stored<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decode(T.self, forKey: key)) ?? fallback
        }
        let defaults = EyesSettings()
        isEnabled = stored(.isEnabled, defaults.isEnabled)
        wingWidth = stored(.wingWidth, defaults.wingWidth)
        wingSide = stored(.wingSide, defaults.wingSide)
        eyeSize = stored(.eyeSize, defaults.eyeSize)
        bandColorHex = stored(.bandColorHex, defaults.bandColorHex)
        bandOpacity = stored(.bandOpacity, defaults.bandOpacity)
        eyeColorHex = stored(.eyeColorHex, defaults.eyeColorHex)
        liveliness = stored(.liveliness, defaults.liveliness)
        followsPointer = stored(.followsPointer, defaults.followsPointer)
        gazeOverdrive = stored(.gazeOverdrive, defaults.gazeOverdrive)
        rollAmount = stored(.rollAmount, defaults.rollAmount)
        headTurn = stored(.headTurn, defaults.headTurn)
        headPose = stored(.headPose, defaults.headPose)
        freezeOnInterrupt = stored(.freezeOnInterrupt, defaults.freezeOnInterrupt)
        sleepEnabled = stored(.sleepEnabled, defaults.sleepEnabled)
        drowsyAfter = stored(.drowsyAfter, defaults.drowsyAfter)
        asleepAfter = stored(.asleepAfter, defaults.asleepAfter)
        dimFloor = stored(.dimFloor, defaults.dimFloor)
        isHTTPEnabled = stored(.isHTTPEnabled, defaults.isHTTPEnabled)
        httpPort = stored(.httpPort, defaults.httpPort)
        httpToken = stored(.httpToken, defaults.httpToken)
    }

    // MARK: Clamping

    /// Clamped on write: a slider must not be able to
    /// store a wing too narrow to hold an eye.
    var clamped: EyesSettings {
        var copy = self
        copy.wingWidth = Self.wingWidthRange.clamp(wingWidth)
        copy.eyeSize = Self.eyeSizeRange.clamp(eyeSize)
        copy.bandOpacity = Self.bandOpacityRange.clamp(bandOpacity)
        copy.liveliness = Self.livelinessRange.clamp(liveliness)
        copy.gazeOverdrive = Self.gazeOverdriveRange.clamp(gazeOverdrive)
        copy.rollAmount = Self.rollAmountRange.clamp(rollAmount)
        copy.headTurn = Self.headTurnRange.clamp(headTurn)
        copy.drowsyAfter = Self.drowsyAfterRange.clamp(drowsyAfter)
        // Strictly after drowsy, not merely clamped to its own band: the two sliders share a
        // ramp, and one dragged past the other would be a face that is asleep before it is
        // drowsy — a division by a negative gap, and a lid that snaps.
        copy.asleepAfter = max(
            copy.drowsyAfter + 1,
            Self.asleepAfterRange.clamp(asleepAfter)
        )
        copy.dimFloor = Self.dimFloorRange.clamp(dimFloor)
        copy.httpPort = min(Self.portRange.upperBound, max(Self.portRange.lowerBound, httpPort))
        return copy
    }

    // MARK: Derived

    /// The two colour preferences, as the renderer takes them. What a tint is mixed *over*.
    var palette: EyePalette { EyePalette(eyes: eyeColorHex, band: bandColorHex) }

    /// The wing, filled with whatever colour the renderer arrived at rather than with the
    /// stored one. The stored opacity, whatever the hue — the tint changes the hue, never how much
    /// of the desktop comes through.
    func bandColor(_ hex: UInt32) -> Color {
        Color(hex: hex).opacity(Self.bandOpacityRange.clamp(bandOpacity))
    }

    /// The strip over the cutout: the same colour at full opacity, tint included. There is
    /// nothing behind the camera to show through — see `bandOpacity`.
    func cutoutColor(_ hex: UInt32) -> Color { Color(hex: hex) }

    /// The eyes' fill at a given colour. Not quite solid: a fully opaque eye on a near-black band
    /// is the one edge in the picture that aliases. `dim` is the sleep and multiplies into the
    /// alpha — a tinted sleeping face is orange *and* dark, because the two are answers to
    /// different questions.
    func eyeColor(_ hex: UInt32, dim: Double = 1) -> Color {
        Color(hex: hex).opacity(0.95 * min(1, max(0, dim)))
    }

    /// The same value with the shared secret removed. What gets encoded into defaults: the
    /// token lives in the Keychain, and a copy of it next to a slider position in a plist
    /// would be the only copy anything on the machine could read without asking.
    var withoutToken: EyesSettings {
        var copy = self
        copy.httpToken = ""
        return copy
    }

    /// A fresh listener secret. 32 bytes of `SystemRandomNumberGenerator`, hex — long enough
    /// that guessing it is not a strategy, and plain enough to survive being pasted into a
    /// shell hook by hand.
    static func freshHTTPToken() -> String {
        (0..<32)
            .map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }
            .joined()
    }

    // MARK: Bands

    /// From a sliver to a bar. There is no width at which the eye stops fitting — below the
    /// height-driven size the pair shrinks with the wing instead (see `EyeBand.drawEyes`) — so
    /// the floor is only where a wing stops being a wing and starts being a rounding error on
    /// the cutout's edge. Past 220 the black has stopped reading as the notch and started
    /// reading as a bar.
    static let wingWidthRange: ClosedRange<Double> = 8...220
    /// An eye smaller than a fifth of the wing is a dot, and one over 0.9 has no lid room.
    static let eyeSizeRange: ClosedRange<Double> = 0.2...0.9
    static let livelinessRange: ClosedRange<Double> = 0...1
    /// Past 0.6 the strain distortion stops reading as effort and starts reading as the eye
    /// melting against the socket wall.
    static let gazeOverdriveRange: ClosedRange<Double> = 0...0.6
    /// Twice the authored roll is about 15° on `confused` — past that the pair clips the
    /// wing's top edge at the larger eye sizes.
    static let rollAmountRange: ClosedRange<Double> = 0...2
    /// The whole of it. 1 hands the head the full `headShare` of every gaze, which is the
    /// authored split; past that the far eye starts approaching its own silhouette.
    static let headTurnRange: ClosedRange<Double> = 0...1

    // The head's own six, all in radians where they are angles. Every band runs well past its
    // default on purpose — these are here to be pushed until they break, which is the only way
    // to find out whether the default was cowardice or judgement. `HeadPose.Tuning` clamps
    // itself on init, so none of these can produce a sphere the projection cannot evaluate.

    /// From 6° — a cyclops whose eyes almost share a point, and which whips round at the
    /// slightest glance — to 57°, eyes so far apart they are near the silhouette at rest.
    static let sigmaRange: ClosedRange<Double> = 0.10...1.00
    /// Up to 137°, which is far past anything that reads as a face and is exactly why the
    /// band goes there: at the default separation and head share, the far eye does not reach
    /// its own silhouette until this is around 122°, and the two fade sliders below are inert
    /// until something does. A bench needs to be able to reach the end of the thing it is
    /// benching.
    static let maxYawRange: ClosedRange<Double> = 0...2.40
    /// Up to 40°. A pitched pair loses height faster than a yawed one loses width, so this
    /// band is deliberately shorter than the yaw's.
    static let maxPitchRange: ClosedRange<Double> = 0...0.70
    /// 0 is all eyes and no head — the flat face by another route. 1 is all head and no eye
    /// travel at all, which reads as a doll rather than as a person.
    static let headShareRange: ClosedRange<Double> = 0...1
    /// Where an eye is gone. Raising it eats into the visible band from the silhouette in.
    static let occludeAtRange: ClosedRange<Double> = 0...0.50
    /// Where the fade begins. Never below `occludeAt` — `HeadPose.Tuning` folds it up to a
    /// thousandth above, which is a hard cut rather than a ramp.
    static let fadeToRange: ClosedRange<Double> = 0...0.60
    /// How long the neck takes to arrive. The floor is a frame and a half, which is the jump
    /// this spring removes, so a person who wants the old snap can still see what it was.
    static let neckResponseRange: ClosedRange<Double> = 0.02...1.50
    /// The floor is not zero: an invisible wing with two eyes hanging in the menu bar is not a
    /// setting anyone wants, it is the face looking broken. Whoever wants no band turns the
    /// face off.
    static let bandOpacityRange: ClosedRange<Double> = 0.15...1
    /// Unprivileged ports only. Binding below 1024 needs root, which this app never has.
    static let portRange: ClosedRange<Int> = 1024...65535
    /// Fifteen seconds is a face that droops while you think; half an hour is one that only
    /// sleeps when you have genuinely gone.
    static let drowsyAfterRange: ClosedRange<Double> = 15...1800
    static let asleepAfterRange: ClosedRange<Double> = 60...7200
    /// The floor is not zero for the same reason the band's is not: eyes that vanish read as a
    /// crash rather than as sleep.
    static let dimFloorRange: ClosedRange<Double> = 0.05...1

    /// The three sleep numbers as the reducer takes them. Derived rather than stored so the
    /// clamp above is the only place the relationship between them is decided.
    var sleepCurve: SleepCurve {
        SleepCurve(drowsyAfter: drowsyAfter, asleepAfter: asleepAfter, dimFloor: dimFloor)
    }
}
