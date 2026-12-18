import Foundation

/// The head, as a sphere with two eyes stuck on it.
///
/// Everything that makes a turn read as a turn — the pair narrowing, the gap closing, the far
/// eye shrinking faster than the near one, and eventually rolling off the side of the head —
/// is one orthographic projection of a rigid pair of points. **No effect here gets its own
/// tuning knob**, because none of them is a separate effect: they are all the same rotation
/// seen from the front. What `Tuning` describes is the head — how far apart the eyes are and
/// how far it turns — never how any one of those four things should look.
///
/// No AppKit, no `Canvas`, no state. Yaw, pitch and a side go in; sphere units come out. The
/// reducer turns a gaze into the two angles, the view turns sphere units into points, and this
/// is the only place the geometry lives.
public enum HeadPose {

    /// Which eye. `left` and `right` are the viewer's, matching `EyesRender.left`/`right` and
    /// the sign of `GazePoint.x`.
    public enum Side: Sendable, Equatable {
        case left
        case right

        /// Which way along `+x` this eye sits at rest.
        var sign: Double { self == .left ? -1 : 1 }
    }

    /// One eye, projected. Sphere units: multiply `x` and `y` by the sphere's radius in points
    /// to get an offset from the pair's centre. `y` is **up**, the way a `GazePoint` is — the
    /// `Canvas` flip belongs to the view, which already carries it for the gaze offset.
    public struct Projection: Sendable, Equatable {
        public var x: Double
        public var y: Double
        /// The projected `z`. `cos sigma` at rest, 1 when this eye is face-on, 0 when it has
        /// reached the silhouette and is about to go round the back.
        public var depth: Double
        /// Foreshortening, normalised so that yaw 0 pitch 0 is exactly 1 on both axes.
        public var scaleX: Double
        public var scaleY: Double
        /// The occlusion fade, 1 everywhere except the last sliver before the silhouette.
        public var opacity: Double
    }

    // MARK: - The sphere

    /// The shape of the head, as six numbers. Values rather than constants because the only
    /// way to judge how far a face should turn is to sit in front of a real notch and drag it
    /// — every one of these arrived at its default that way, and none of them is a fact.
    ///
    /// Clamped in `init` rather than at the call sites: `sigma` at 0 is an infinite sphere and
    /// a `fadeTo` under `occludeAt` is a division by a negative band, and neither is a state
    /// a slider should be able to reach through a decoded plist.
    public struct Tuning: Sendable, Equatable, Codable {
        /// Half the angle between the two eyes, about 23°. Not free in the way the others
        /// are: the projection at yaw 0, pitch 0 lands the eyes exactly where the flat layout
        /// put them whatever this says, because the radius is derived from it. What it
        /// changes is how *spherical* the head is — a small sigma is a big head with the eyes
        /// close to its nose, and it turns hard.
        public var sigma: Double
        /// How far the head turns at a full sideways gaze, about 26°.
        public var maxYaw: Double
        /// Half `maxYaw` at the default, on purpose: the notch is 32 points tall, and a
        /// pitched pair loses height to foreshortening before it loses width.
        public var maxPitch: Double
        /// How much of a gaze the head takes; the eyes travel the rest inside their sockets.
        /// A real gaze shift past about 20° recruits the head, and handing it a fixed share
        /// buys back travel the socket does not have.
        public var headShare: Double
        /// Past the silhouette. An eye at or under this is gone.
        public var occludeAt: Double
        /// Where the fade starts — the last 12% of the visible band at the defaults, which
        /// are bloub's numbers.
        public var fadeTo: Double
        /// Roughly how long the head takes to arrive, in seconds. The one number here that is
        /// not about shape: eyes saccade — 50ms, ballistic, and that is what a saccade *is* —
        /// but a neck cannot, and a head that snapped to each new gaze with them read as a
        /// cut rather than as a turn. So the head is sprung and lags, the eyes take up the
        /// slack while it catches up, and they slide back in their sockets as it arrives.
        /// That lag is the whole thing that makes a turn look like a turn.
        public var neckResponse: Double

        public init(
            sigma: Double = 0.40,
            maxYaw: Double = 0.45,
            maxPitch: Double = 0.22,
            headShare: Double = 0.55,
            occludeAt: Double = 0.02,
            fadeTo: Double = 0.14,
            neckResponse: Double = 0.42
        ) {
            // Strictly inside a quarter turn on both ends: at 0 the two eyes are the same
            // point and the radius is infinite, at 90° they are on the silhouette at rest.
            self.sigma = min(1.4, max(0.05, sigma))
            self.maxYaw = max(0, maxYaw)
            self.maxPitch = max(0, maxPitch)
            self.headShare = min(1, max(0, headShare))
            self.occludeAt = min(0.9, max(0, occludeAt))
            // The fade needs a band to ramp over, or it is a division by zero dressed as a
            // hard cut. A thousandth is below what any display can show, so this is the cut.
            self.fadeTo = max(self.occludeAt + 0.001, fadeTo)
            // A zero-response spring is an infinite frequency, which is the jump this exists
            // to remove. Floored at a frame rather than at zero.
            self.neckResponse = min(3, max(1.0 / 60, neckResponse))
        }

        /// Every key optional, the way `EyesSettings`' decoder is and for its reason: this
        /// rides inside a stored preference, and one new field must not reset a head somebody
        /// spent an evening tuning.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Tuning()
            func stored(_ key: CodingKeys, _ fallback: Double) -> Double {
                (try? container.decode(Double.self, forKey: key)) ?? fallback
            }
            self.init(
                sigma: stored(.sigma, defaults.sigma),
                maxYaw: stored(.maxYaw, defaults.maxYaw),
                maxPitch: stored(.maxPitch, defaults.maxPitch),
                headShare: stored(.headShare, defaults.headShare),
                occludeAt: stored(.occludeAt, defaults.occludeAt),
                fadeTo: stored(.fadeTo, defaults.fadeTo),
                neckResponse: stored(.neckResponse, defaults.neckResponse)
            )
        }
    }

    /// The authored head. What every default argument in this file resolves to, and what the
    /// settings window's reset button puts back.
    public static let defaults = Tuning()

    /// The sphere's radius, in whatever unit `halfSeparation` is measured in — that being the
    /// distance from the pair's centre to one eye's centre at rest.
    public static func radius(halfSeparation: Double, tuning: Tuning = defaults) -> Double {
        halfSeparation / sin(tuning.sigma)
    }

    // MARK: - The split

    /// How much of a gaze the head is being asked to take, as a fraction of that gaze on each
    /// axis. `turn` at 0 is the flat picture: the head takes nothing and the eyes keep it all.
    ///
    /// This is a *target*, not a pose. What the head is actually doing lags it — see
    /// `Tuning.neckResponse` — and every angle below is taken from the lagging value, so the
    /// only thing this function decides is where the neck is headed.
    public static func share(
        gaze: GazePoint,
        turn: Double,
        tuning: Tuning = defaults
    ) -> GazePoint {
        let share = tuning.headShare * max(0, min(1, turn))
        // No downward bias term. `Saccade.grounded` already folds every gaze below the
        // horizon, so `gaze.y` is never positive and the head is always tipped down by
        // however much the pointer is below the notch.
        return GazePoint(x: gaze.x * share, y: gaze.y * share)
    }

    /// The angles a head that has taken `share` of a gaze is at. One multiply per axis, kept
    /// here rather than at the two call sites so the reducer and the renderer cannot disagree
    /// about what a share means in radians.
    public static func angles(
        share: GazePoint,
        tuning: Tuning = defaults
    ) -> (yaw: Double, pitch: Double) {
        (share.x * tuning.maxYaw, share.y * tuning.maxPitch)
    }

    /// The head angles a gaze asks for once the neck has fully arrived — `share` and `angles`
    /// composed. The steady state, which is what the tests and the spec dump ask about.
    public static func angles(
        gaze: GazePoint,
        turn: Double,
        tuning: Tuning = defaults
    ) -> (yaw: Double, pitch: Double) {
        angles(share: share(gaze: gaze, turn: turn, tuning: tuning), tuning: tuning)
    }

    /// What is left of the gaze for the eyes themselves, given what the head has *actually*
    /// taken so far. Subtracted rather than scaled by a fixed fraction: the two together are
    /// always the whole gaze, so while the head is still swinging the eyes hold the glance on
    /// their own and then recentre as it arrives — which is what a real gaze shift does, and
    /// what stops the pair drifting off the point mid-turn.
    public static func residual(gaze: GazePoint, head: GazePoint) -> GazePoint {
        GazePoint(x: gaze.x - head.x, y: gaze.y - head.y)
    }

    /// What is left of the gaze for the eyes at the steady state. Kept for the callers that
    /// ask about a settled head — the spec dump, and the tests that pin the flat picture.
    public static func residual(turn: Double, tuning: Tuning = defaults) -> Double {
        1 - tuning.headShare * max(0, min(1, turn))
    }

    // MARK: - The projection

    /// One eye at one head pose.
    ///
    /// `yaw` is positive turning toward screen-right — the nose goes right, so the right eye
    /// recedes toward the silhouette and the left one swings face-on. `pitch` is positive
    /// tipping up.
    public static func project(
        yaw: Double,
        pitch: Double,
        side: Side,
        tuning: Tuning = defaults
    ) -> Projection {
        // The eye's resting point on the unit sphere: one half-separation either side of
        // forward, both on the equator.
        let x0 = side.sign * sin(tuning.sigma)
        let z0 = cos(tuning.sigma)

        // Yaw about the vertical axis.
        let cy = cos(yaw), sy = sin(yaw)
        let x1 = x0 * cy + z0 * sy
        let z1 = -x0 * sy + z0 * cy

        // Pitch about the horizontal one. The sign is chosen so that a positive pitch tips
        // forward *up*, which is the direction a positive `GazePoint.y` means; the textbook
        // `Rx` spelled with the other sign would tip it down and every glance below the
        // horizon would draw above it.
        let cp = cos(pitch), sp = sin(pitch)
        let y2 = z1 * sp
        let z2 = z1 * cp

        let depth = z2

        // Each eye is a disc whose normal is its own position vector. Projected, that is an
        // ellipse: squashed by |depth| along the in-plane direction of the vector, untouched
        // perpendicular to it. Split onto the two axes so no per-eye rotation is needed.
        let r2 = x1 * x1 + y2 * y2
        let sx: Double
        let syScale: Double
        if r2 < 1e-12 {
            // The eye is dead centre, facing the viewer: nothing to foreshorten.
            sx = 1
            syScale = 1
        } else {
            let flatten = 1 - abs(depth)
            sx = 1 - flatten * (x1 * x1) / r2
            syScale = 1 - flatten * (y2 * y2) / r2
        }

        return Projection(
            x: x1,
            y: y2,
            depth: depth,
            // Divided by their rest values, so yaw 0 pitch 0 multiplies the eye box by
            // exactly 1 — the identity that makes `headTurn` at 0 the picture we shipped.
            scaleX: sx / cos(tuning.sigma),
            scaleY: syScale,
            opacity: opacity(depth: depth, tuning: tuning)
        )
    }

    /// The occlusion fade. An eye disappears at the silhouette rather than shrinking to a
    /// line and staying there.
    ///
    /// Whether a two-eye face should ever lose an eye is a real question — a blob with
    /// fourteen states can afford it, a notch that is meant to be looking at you may just read
    /// as broken. The default `maxYaw` keeps `depth` well clear of the fade, so this exists
    /// and does not fire. If it looks wrong at the top of the range, the ceiling is the knob.
    public static func opacity(depth: Double, tuning: Tuning = defaults) -> Double {
        if depth <= tuning.occludeAt { return 0 }
        if depth >= tuning.fadeTo { return 1 }
        return (depth - tuning.occludeAt) / (tuning.fadeTo - tuning.occludeAt)
    }
}
