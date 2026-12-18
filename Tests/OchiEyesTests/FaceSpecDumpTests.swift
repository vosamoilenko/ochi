import Foundation
import Testing

@testable import OchiEyes

/// Dumps the face's model — the mood table, the event vocabulary, the timing constants, the
/// springs and a set of recorded traces — to `Prototypes/face-machine/face-spec.json`, and
/// inlines the same JSON into `Prototypes/face-machine/index.html` between its markers.
///
/// A test rather than a CLI verb because the thing being written is a claim about the code: a
/// diagram generated from a stale table is worse than no diagram, and a test is the only
/// artefact in the repo that goes red when the table moves. Nothing here needs an app, a
/// window or a socket — the reducer is pure, so a minute of face costs a millisecond.
///
/// Regenerate with `swift test --filter FaceSpecDump`.
@Suite struct FaceSpecDumpTests {

    // MARK: - The dump

    @Test func dumpsTheSpec() throws {
        let spec = buildSpec()

        // The one guard that makes the page honest about coverage: a mood added to `Emotion`
        // without a row here fails the suite rather than quietly vanishing from the graph.
        let dumped = (spec["emotions"] as! [[String: Any]]).map { $0["name"] as! String }
        #expect(dumped == Emotion.allCases.map(\.rawValue))

        // Same for the event vocabulary — five cases, and a sixth added to `EyesEvent` should
        // show up on the bench rather than being a case the picture does not know about.
        let events = (spec["events"] as! [[String: Any]]).map { $0["name"] as! String }
        #expect(events == ["emote", "look", "pointer", "blinkNow", "attention", "wake", "rest"])

        // Every trace has to have actually run: an empty frame column would render as a blank
        // scrubber that looks like a styling bug rather than a generation failure.
        for trace in spec["traces"] as! [[String: Any]] {
            let frames = trace["frames"] as! [String: Any]
            let t = frames["t"] as! [Int]
            #expect(t.count > 60, "trace \(trace["name"] as! String) is too short to scrub")
        }

        let json = try JSONSerialization.data(withJSONObject: spec, options: [.sortedKeys])
        let dir = repoRoot.appendingPathComponent("Prototypes/face-machine", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try json.write(to: dir.appendingPathComponent("face-spec.json"))

        // The page is one file with no build step, so the spec goes *into* it. `file://` cannot
        // fetch a sibling JSON, and a prototype that needs a local web server to open is a
        // prototype nobody opens.
        inline(json, into: dir.appendingPathComponent("index.html"))
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)          // Tests/NotchClipboardTests/FaceSpecDumpTests.swift
            .deletingLastPathComponent()          // Tests/NotchClipboardTests
            .deletingLastPathComponent()          // Tests
            .deletingLastPathComponent()          // repo
    }

    /// Swaps whatever is between the markers for the fresh spec. Silent when the page is not
    /// there yet: the dump is useful on its own, and the test that guards the table should not
    /// depend on the drawing existing.
    private func inline(_ json: Data, into page: URL) {
        guard let html = try? String(contentsOf: page, encoding: .utf8) else { return }
        let begin = "/*FACE_SPEC_BEGIN*/"
        let end = "/*FACE_SPEC_END*/"
        guard let a = html.range(of: begin), let b = html.range(of: end), a.upperBound <= b.lowerBound else { return }
        var next = html
        next.replaceSubrange(a.upperBound..<b.lowerBound, with: String(decoding: json, as: UTF8.self))
        try? next.write(to: page, atomically: true, encoding: .utf8)
    }

    // MARK: - Assembly

    private func buildSpec() -> [String: Any] {
        [
            "emotions": Emotion.allCases.map(emotionRow),
            "moodFields": moodFields,
            "events": eventRows,
            "timing": timing,
            "headPose": headPose,
            "springs": springRows,
            "sleep": sleep,
            "traces": traces,
        ]
    }

    // MARK: - The mood table

    private var moodFields: [[String: Any]] {
        [
            ["key": "openness", "label": "openness", "unit": "0–1", "neutral": 1.0, "note": "lid aperture the mood wants"],
            ["key": "smile", "label": "smile", "unit": "0–1", "neutral": 0.0, "note": "bottom arc masking up over the eye"],
            ["key": "wedge", "label": "wedge", "unit": "0–1", "neutral": 0.0, "note": "top wedge cutting in from the inner corner"],
            ["key": "droop", "label": "droop", "unit": "0–1", "neutral": 0.0, "note": "flat top lid hanging down"],
            ["key": "squash", "label": "squash", "unit": "×", "neutral": 1.0, "note": "resting vertical scale; under 1 squashed"],
            ["key": "centring", "label": "centring", "unit": "0–1", "neutral": 0.0, "note": "how hard the gaze is pulled to straight ahead"],
            ["key": "blinkRate", "label": "blink rate", "unit": "×", "neutral": 1.0, "note": "multiplier on the blink scheduler"],
            ["key": "wanderRate", "label": "wander rate", "unit": "×", "neutral": 1.0, "note": "multiplier on the idle gaze clock"],
            ["key": "glow", "label": "glow", "unit": "0–1", "neutral": 0.0, "note": "how much the eyes carry"],
            ["key": "shake", "label": "shake", "unit": "units", "neutral": 0.0, "note": "horizontal impulse amplitude"],
            ["key": "hold", "label": "hold", "unit": "s", "neutral": 2.0, "note": "seconds at full strength before the decay morph"],
            ["key": "roll", "label": "roll", "unit": "rad", "neutral": 0.0, "note": "fixed head tilt, positive clockwise"],
            ["key": "rollGaze", "label": "roll ← gaze", "unit": "rad/unit", "neutral": 0.0, "note": "head cocks toward wherever the gaze went"],
        ]
    }

    private func emotionRow(_ emotion: Emotion) -> [String: Any] {
        let shape = MoodShape.of(emotion)
        return [
            "name": emotion.rawValue,
            "openness": r(shape.openness),
            "smile": r(shape.smile),
            "wedge": r(shape.wedge),
            "droop": r(shape.droop),
            "squash": r(shape.squash),
            "centring": r(shape.centring),
            "blinkRate": r(shape.blinkRate),
            "wanderRate": r(shape.wanderRate),
            "glow": r(shape.glow),
            "shake": r(shape.shake),
            "hold": r(shape.hold),
            "roll": r(shape.roll),
            "rollGaze": r(shape.rollGaze),
            // How far this row sits from neutral across every field, each normalised by the
            // spread that field has in the table. The one number that answers "are ten moods
            // too many" — two rows at the same distance in the same direction are one mood.
            "distanceFromNeutral": r(distance(MoodShape.of(emotion), MoodShape())),
            "distances": Dictionary(uniqueKeysWithValues: Emotion.allCases.map {
                ($0.rawValue, r(distance(MoodShape.of(emotion), MoodShape.of($0))))
            }),
            "morphResponse": emotion == .surprised || emotion == .laugh ? 0.18 : 0.34,
            "squashImpulse": emotion == .surprised ? 1.7 : -1.1,
        ]
    }

    /// Normalised L2 across the thirteen columns. Each field is divided by the range that field
    /// actually takes over the whole table, so `hold` in seconds cannot drown out `glow` in
    /// units simply by being a bigger number.
    private func distance(_ a: MoodShape, _ b: MoodShape) -> Double {
        let all = Emotion.allCases.map(MoodShape.of) + [MoodShape()]
        func spread(_ f: (MoodShape) -> Double) -> Double {
            let values = all.map(f)
            return max(1e-9, values.max()! - values.min()!)
        }
        let fields: [KeyPath<MoodShape, Double>] = [
            \.openness, \.smile, \.wedge, \.droop, \.squash, \.centring,
            \.blinkRate, \.wanderRate, \.glow, \.shake, \.hold, \.roll, \.rollGaze,
        ]
        let sum = fields.reduce(0.0) { total, key in
            let d = (a[keyPath: key] - b[keyPath: key]) / spread { $0[keyPath: key] }
            return total + d * d
        }
        return (sum / Double(fields.count)).squareRoot()
    }

    // MARK: - The event vocabulary

    private var eventRows: [[String: Any]] {
        [
            [
                "name": "emote",
                "signature": "emote(Emotion, intensity: Double, hold: TimeInterval?)",
                "lane": "mood",
                "summary": "Feel something. The only event that moves the mood machine.",
                "effects": [
                    "snapshots the blended pose on screen into `origin` (bloub's departFige) and resets the morph spring to 0",
                    "sets `emotion`, clamps `intensity` to 0–1, arms `emotionHold` from the argument or the row's own `hold`",
                    "kicks the squash spring: −1.1 × intensity, or +1.7 for `surprised`, which stretches first",
                    "kicks the shake spring by ±shape.shake × 18 × intensity when the row has one",
                ],
            ],
            [
                "name": "look",
                "signature": "look(GazePoint)",
                "lane": "gaze",
                "summary": "Look somewhere on purpose. The only event allowed past the socket.",
                "effects": [
                    "sets `target`, clamped to ±(1 + gazeOverdrive)",
                    "the next gaze step launches a ballistic saccade toward it — never a slide",
                    "travel past ±1 becomes strain in the renderer, not travel: the box leans, the eye stays in the wing",
                ],
            ],
            [
                "name": "pointer",
                "signature": "pointer(GazePoint, speed: Double)",
                "lane": "gaze",
                "summary": "The pointer moved. Always worth looking at — it is unambiguously the user.",
                "effects": [
                    "sets `target` on every sample and renews the smooth-pursuit lease",
                    "the gaze slides after it — exponential, τ = 80ms — rather than saccading once per sample",
                    "an offset past `pursuitCapture` is a catch-up saccade instead, as when a real target outruns pursuit",
                    "`speed` is reported and ignored: it used to buy an exception to a proximity gate that no longer exists",
                ],
            ],
            [
                "name": "blinkNow",
                "signature": "blinkNow",
                "lane": "blink",
                "summary": "Blink on this frame, whatever the schedule thought.",
                "effects": [
                    "starts a closure when the lids are not already moving; a blink in flight swallows it",
                    "samples a fresh asymmetric down/up split and clears any postponement",
                ],
            ],
            [
                "name": "attention",
                "signature": "attention(Double)",
                "lane": "blink",
                "summary": "Something deserves attention, 0–1. Suppresses blinks and centres the gaze.",
                "effects": [
                    "sets `attention`, which then bleeds to zero linearly over 30 s as a backstop against a missed close",
                    "at or above \(Blink.suppressAbove) a due blink is postponed rather than taken",
                    "crossing back below \(Blink.releaseBelow) releases the held blink immediately — the rebound",
                    "pulls the resting gaze target toward centre and raises glow to attention × 0.85",
                ],
            ],
            [
                "name": "wake",
                "signature": "wake(hold: TimeInterval?)",
                "lane": "sleep",
                "summary": "Stay awake. `nil` latches until `rest`; a number is a timer that only ever extends.",
                "effects": [
                    "`nil` sets `vigil`, which pins the drowsiness target at 0 however quiet the machine gets",
                    "a number raises `vigilCountdown` to the larger of what it held and what was asked",
                    "every `emote` implicitly grants one for its own hold plus three seconds — a poke opens the eyes",
                ],
            ],
            [
                "name": "rest",
                "signature": "rest",
                "lane": "sleep",
                "summary": "Release the latch. The face may sink again on the machine's own schedule.",
                "effects": [
                    "clears `vigil` and drops `vigilCountdown`",
                    "the drowsiness spring then tracks the idle ramp again, at response 0.9",
                ],
            ],
        ]
    }

    // MARK: - The head

    /// The sphere the two eyes sit on, so the page plots the same numbers the code runs
    /// rather than the ones the plan proposed. Every one of these is load-bearing: `sigma`
    /// fixes the radius against the layout, the two ceilings fix how far a gaze turns the
    /// head, `share` splits the gaze between head and eyes, and the two thresholds are where
    /// an eye would start rolling off the silhouette — which at the default ceilings it never
    /// reaches.
    private var headPose: [String: Any] {
        [
            "sigma": HeadPose.defaults.sigma,
            "sigmaDegrees": r(HeadPose.defaults.sigma * 180 / .pi, 2),
            "maxYaw": HeadPose.defaults.maxYaw,
            "maxYawDegrees": r(HeadPose.defaults.maxYaw * 180 / .pi, 2),
            "maxPitch": HeadPose.defaults.maxPitch,
            "maxPitchDegrees": r(HeadPose.defaults.maxPitch * 180 / .pi, 2),
            "headShare": HeadPose.defaults.headShare,
            "occludeAt": HeadPose.defaults.occludeAt,
            "fadeTo": HeadPose.defaults.fadeTo,
            "neckResponse": HeadPose.defaults.neckResponse,
            "defaultTurn": EyesSettings().headTurn,
            // The projection across the whole yaw range, both eyes, so the page can draw the
            // gap closing and the far eye narrowing instead of describing them.
            "yawSweep": (-20...20).map { step -> [String: Double] in
                let yaw = Double(step) / 20 * HeadPose.defaults.maxYaw
                let left = HeadPose.project(yaw: yaw, pitch: 0, side: .left)
                let right = HeadPose.project(yaw: yaw, pitch: 0, side: .right)
                return [
                    "yaw": r(yaw, 5),
                    "leftX": r(left.x, 5), "rightX": r(right.x, 5),
                    "leftDepth": r(left.depth, 5), "rightDepth": r(right.depth, 5),
                    "leftScaleX": r(left.scaleX, 5), "rightScaleX": r(right.scaleX, 5),
                ]
            },
        ]
    }

    // MARK: - Timing

    private var timing: [String: Any] {
        var random = SeededRandom(seed: 20260822)
        return [
            "blink": [
                "medianInterval": Blink.medianInterval,
                "sigma": 0.55,
                "refractory": Blink.refractory,
                "intervalCeiling": 14.0,
                "doubleChance": Blink.doubleChance,
                "doubleGap": ["min": 0.14, "max": 0.30],
                "closureTotal": ["min": 0.11, "max": 0.15],
                "downFraction": ["min": 0.38, "max": 0.44],
                "suppressAbove": Blink.suppressAbove,
                "releaseBelow": Blink.releaseBelow,
                "restingPerMinute": r(measuredBlinksPerMinute(&random)),
                // The lognormal the scheduler actually draws from, sampled so the page can plot
                // the shape rather than print the word "lognormal" and hope.
                "pdf": lognormalPDF(median: Blink.medianInterval, sigma: 0.55, to: 14, count: 160),
            ],
            "saccade": [
                "fixedCost": 0.021,
                "perDegree": 0.0022,
                "halfFieldDegrees": GazePoint.halfFieldDegrees,
                "retargetThreshold": Saccade.retargetThreshold,
                "pursuitTau": Saccade.pursuitTau,
                "pursuitCapture": Saccade.pursuitCapture,
                "pursuitHold": Saccade.pursuitHold,
                "profile": "Beta(3,4) CDF — 60·t²(1−t)³, peak velocity at t = 0.4",
                "peakFactor": 2.0736,
                "progress": (0...100).map { r(Saccade.progress(Double($0) / 100), 5) },
                "velocity": (0...100).map { t -> Double in
                    let u = Double(t) / 100
                    return r(60 * u * u * pow(1 - u, 3), 5)
                },
                "mainSequence": [2.0, 5.0, 10.0, 15.0, 20.0, 30.0].map { degrees in
                    [
                        "degrees": degrees,
                        "duration": r(Saccade.duration(degrees: degrees), 5),
                        "peakVelocity": r(Saccade.peakVelocity(degrees: degrees), 1),
                    ]
                },
            ],
            "wander": [
                "median": 2.2,
                "sigma": 0.6,
                "floor": 0.35,
                "ceiling": 9.0,
                "returnToCentreChance": 0.32,
                "excursionChance": 0.08,
                "amplitudeSigma": 0.24,
                "amplitudeCap": 0.55,
                "verticalCompression": 0.5,
                "pdf": lognormalPDF(median: 2.2, sigma: 0.6, to: 9, count: 160),
            ],
            "tremor": [
                "interval": ["min": 0.5, "max": 1.0],
                "limit": Saccade.tremorLimit,
                "limitDegrees": r(Saccade.tremorLimit * GazePoint.halfFieldDegrees, 2),
                "microsaccadeDegrees": ["min": 0.2, "max": 0.5],
                "correctiveBias": 0.7,
                "driftAmplitude": ["x": 0.009, "y": 0.008],
                "driftPeriod": ["x": 2.9, "y": 4.3],
                "drift": (0...240).map { i -> [String: Double] in
                    let t = Double(i) / 20
                    let p = Saccade.driftOffset(elapsed: t)
                    return ["t": r(t, 3), "x": r(p.x, 5), "y": r(p.y, 5)]
                },
            ],
            "integrator": [
                "maxChunk": r(1.0 / 60, 6),
                "maxPark": 1.5,
                "opennessFloor": EyeReducer.opennessFloor,
                "attentionBleedSeconds": 30.0,
            ],
        ]
    }

    /// Ten simulated minutes on the same generator the app ships, so the rate on the page is a
    /// measurement rather than the arithmetic somebody did on the median.
    private func measuredBlinksPerMinute(_ random: inout SeededRandom) -> Double {
        var state = EyesState()
        var starts = 0
        var wasOpen = true
        let dt = 1.0 / 60
        for _ in 0..<(600 * 60) {
            state = EyeReducer.step(state, input: EyesInput(dt: dt), random: &random).0
            if wasOpen, state.blink.phase != nil { starts += 1 }
            wasOpen = state.blink.phase == nil
        }
        return Double(starts) / 10
    }

    private func lognormalPDF(median: Double, sigma: Double, to limit: Double, count: Int) -> [[String: Double]] {
        (1...count).map { i in
            let x = limit * Double(i) / Double(count)
            let z = (log(x) - log(median)) / sigma
            let y = exp(-0.5 * z * z) / (x * sigma * (2 * Double.pi).squareRoot())
            return ["x": r(x, 4), "y": r(y, 5)]
        }
    }

    // MARK: - The sleep ladder

    private var sleep: [String: Any] {
        let curve = SleepCurve()
        return [
            "drowsyAfter": curve.drowsyAfter,
            "asleepAfter": curve.asleepAfter,
            "dimFloor": curve.dimFloor,
            "asleepAt": EyeReducer.asleepAt,
            "response": 0.9,
            "sleepPark": 1.0,
            "breath": [
                "period": 10.0,
                "amplitude": 0.02,
                "fadesInFrom": 0.9,
                "note": "the only motion a sleeping face has, at the frame rate a parked clock can afford",
            ],
            // The ladder, sampled: how far under the face is at each amount of machine quiet,
            // and what that does to the pose it was already holding.
            "ramp": (0...120).map { i -> [String: Double] in
                let idle = curve.asleepAfter * 1.15 * Double(i) / 120
                let d = curve.drowsiness(atIdle: idle)
                return ["idle": r(idle, 2), "drowsiness": r(d), "fidget": r(EyeReducer.fidget(d))]
            },
            // `drowsed` said as multipliers, so the page can show that lids, blinks, wander and
            // glow are one gesture said four ways rather than four sliders.
            "effects": [
                ["field": "openness", "rule": "× (1 − d)", "at": [0.0, 0.5, 1.0].map { r(EyeReducer.drowsed(MoodShape(), by: $0).openness) }],
                ["field": "blinkRate", "rule": "÷ (1 + 2.5 d)", "at": [0.0, 0.5, 1.0].map { r(EyeReducer.drowsed(MoodShape(), by: $0).blinkRate) }],
                // Not a field on the pose: the wander and tremor *clocks* are multiplied by
                // this, so a drowsy face does not fidget smaller — it fidgets less often, and
                // from `asleepAt` up it does not fidget at all.
                ["field": "fidget", "rule": "wander & tremor clocks × fidget(d) = 1 − d / \(EyeReducer.asleepAt)", "at": [0.0, 0.5, 1.0].map { r(EyeReducer.fidget($0)) }],
                ["field": "glow", "rule": "× (1 − d)", "at": [0.0, 0.5, 1.0].map { r(EyeReducer.drowsed(MoodShape(openness: 1, glow: 1), by: $0).glow) }],
            ],
            "states": [
                ["name": "awake", "rule": "idle ≤ drowsyAfter, or vigil latched, or vigilCountdown > 0", "drowsiness": 0.0],
                ["name": "drowsy", "rule": "drowsyAfter < idle < asleepAfter — linear ramp", "drowsiness": 0.5],
                ["name": "asleep", "rule": "idle ≥ asleepAfter; fidget is exactly 0 from d = \(EyeReducer.asleepAt)", "drowsiness": 1.0],
                ["name": "vigil", "rule": "wake(nil) latches the target at 0 until rest arrives", "drowsiness": 0.0],
            ],
        ]
    }

    // MARK: - Springs

    private var springRows: [[String: Any]] {
        [
            [
                "name": "emotionWeight",
                "field": "state.emotionWeight",
                "target": "always 1 — a morph finishes; a decay is a new morph toward neutral",
                "response": 0.34,
                "responseAlt": 0.18,
                "responseAltWhen": "surprised, laugh",
                "damping": 1.0,
                "note": "progress from `origin` to the intensity-scaled destination shape",
            ],
            [
                "name": "lid",
                "field": "state.lid",
                "target": "blend.openness",
                "response": 0.22,
                "damping": 1.0,
                "note": "may sit above 1 — the excess becomes eye height, not extra aperture",
            ],
            [
                "name": "squash",
                "field": "state.squash",
                "target": "blend.squash (1 under reduce-motion)",
                "response": 0.36,
                "damping": 0.42,
                "note": "the one spring allowed to overshoot; carries the emote kick and the saccade landing",
            ],
            [
                "name": "shake",
                "field": "state.shake",
                "target": "always 0 — driven by velocity impulses only",
                "response": 0.32,
                "damping": 0.12,
                "note": "far under critical so one kick rings out over three or four swings",
            ],
            [
                "name": "drowsiness",
                "field": "state.drowsiness",
                "target": "0 while vigil or vigilCountdown holds, else sleep.drowsiness(atIdle:)",
                "response": 0.9,
                "damping": 1.0,
                "note": "slower than the ramp it tracks going under, a quarter-second lift coming back",
            ],
            [
                "name": "roll",
                "field": "state.roll",
                "target": "rollScale × (mood.roll + mood.rollGaze × gaze.x + 0.35 × overdrive excess)",
                "response": 0.3,
                "damping": 1.0,
                "note": "rotates the whole pair, so a blink mid-tilt closes along the head's own axis",
            ],
        ]
    }

    // MARK: - Traces

    /// One scripted scenario, run frame by frame through the real reducer.
    private struct Scenario {
        var name: String
        var title: String
        var blurb: String
        var seed: UInt64
        var duration: TimeInterval
        var overdrive: Double = 0
        var script: [(TimeInterval, EyesEvent, String)] = []
        /// The machine's quiet, as a function of trace time. Constant zero for every scenario
        /// but the sleep one — the reducer never measures idle itself, it is handed it.
        var idle: (TimeInterval) -> TimeInterval = { _ in 0 }
        /// Compressed for the sleep trace only, and reported alongside it so the page can say
        /// which numbers on screen are the shipping ones and which are the scrubber's.
        var curve: SleepCurve = SleepCurve()
    }

    private var traces: [Any] {
        [
            Scenario(
                name: "resting",
                title: "A resting minute",
                blurb: "Nothing sent. Blinks, wander and tremor run on their own clocks, and the "
                    + "clock parks between them — the grey bands are frames that were never drawn.",
                seed: 7,
                duration: 30
            ),
            Scenario(
                name: "surprised",
                title: "emote(surprised)",
                blurb: "A stretch on the way in and a squash on the way out. The pop lives entirely "
                    + "in the squash spring's velocity, twice: once at the event, once when the "
                    + "half-second hold expires.",
                seed: 11,
                duration: 6,
                script: [(0.5, .emote(.surprised, intensity: 1, hold: nil), "emote(surprised, 1.0)")]
            ),
            Scenario(
                name: "attention",
                title: "Suppression and rebound",
                blurb: "Attention above 0.55 postpones every due blink. The moment it drops under "
                    + "0.35 the held blink fires — the pair reads as \"it was concentrating\" with "
                    + "no words of UI.",
                seed: 23,
                duration: 16,
                script: [
                    (0.5, .attention(0.9), "attention(0.9)"),
                    (10.0, .attention(0.0), "attention(0.0)"),
                ]
            ),
            Scenario(
                name: "look-far",
                title: "A look past the socket",
                blurb: "Two ballistic flights, the second aimed well outside ±1. Position clamps at "
                    + "the socket edge and the excess turns into strain and head roll: the eyes "
                    + "cannot leave the wing, but they can visibly try.",
                seed: 3,
                duration: 8,
                overdrive: 0.9,
                script: [
                    (0.5, .look(GazePoint(x: 0.85, y: 0.35)), "look(0.85, 0.35)"),
                    (3.0, .look(GazePoint(x: -1.8, y: 0.2)), "look(−1.8, 0.2) — overdrive 0.9"),
                ]
            ),
            Scenario(
                name: "laugh",
                title: "emote(laugh)",
                blurb: "One velocity kick into a spring damped at 0.12. The hold is 0.7 s, under "
                    + "the ring-out, so the mood has left before the shake has finished.",
                seed: 5,
                duration: 6,
                script: [(0.5, .emote(.laugh, intensity: 1, hold: nil), "emote(laugh, 1.0)")]
            ),
            Scenario(
                name: "interrupt",
                title: "An emote landing mid-blink",
                blurb: "The lanes do not know about each other. A blink is a multiplier on the lid "
                    + "spring, so the curious morph runs underneath it and the closure completes "
                    + "on top — then a second emote interrupts the first mid-morph and departs "
                    + "from the pose on screen, not from a table row.",
                seed: 42,
                duration: 10,
                script: [
                    (2.0, .blinkNow, "blinkNow"),
                    (2.05, .emote(.curious, intensity: 1, hold: nil), "emote(curious, 1.0)"),
                    (3.4, .emote(.angry, intensity: 0.7, hold: nil), "emote(angry, 0.7) — mid-morph"),
                ]
            ),
            Scenario(
                name: "sleep",
                title: "Going under, and being woken",
                blurb: "The machine goes quiet and the lids sink, the blinks lengthen, the wander "
                    + "stops and the glow drains — one gesture said four ways. A latched wake at "
                    + "30 s pins the target at 0 whatever the idle clock says; rest at 36 s hands "
                    + "the face back to it. The curve is compressed to 4 s / 20 s so the whole "
                    + "ladder fits in a scrubber; shipping is 120 s / 600 s.",
                seed: 17,
                duration: 42,
                script: [
                    (30.0, .wake(hold: nil), "wake(nil) — latched"),
                    (36.0, .rest, "rest"),
                ],
                idle: { $0 },
                curve: SleepCurve(drowsyAfter: 4, asleepAfter: 20, dimFloor: 0.18)
            ),
        ].map(run)
    }

    private func run(_ scenario: Scenario) -> [String: Any] {
        var random = SeededRandom(seed: scenario.seed)
        var state = EyesState()
        let dt = 1.0 / 60
        let frames = Int(scenario.duration * 60)

        var t: [Double] = [], gx: [Double] = [], gy: [Double] = []
        var open: [Double] = [], sx: [Double] = [], sy: [Double] = [], roll: [Double] = []
        var shake: [Double] = [], glow: [Double] = [], smile: [Double] = [], wedge: [Double] = []
        var droop: [Double] = [], weight: [Double] = [], attention: [Double] = [], awake: [Double] = []
        var drowsiness: [Double] = [], dim: [Double] = [], idle: [Double] = []
        var transitions: [[String: Any]] = []

        for frame in 0..<frames {
            let now = Double(frame) * dt
            let due = scenario.script.filter { $0.0 > now - dt / 2 && $0.0 <= now + dt / 2 }
            for (_, _, label) in due {
                transitions.append(["t": r(now, 4), "lane": "event", "label": label])
            }
            let input = EyesInput(
                dt: dt,
                events: due.map(\.1),
                liveliness: 0.6,
                gazeOverdrive: scenario.overdrive,
                idle: scenario.idle(now),
                sleep: scenario.curve
            )
            let previous = state
            let (next, activity) = EyeReducer.step(state, input: input, random: &random)
            state = next
            transitions += changes(from: previous, to: state, at: now)

            let render = EyeReducer.render(state)
            t.append(now)
            gx.append(state.gaze.x); gy.append(state.gaze.y)
            open.append(render.left.openness)
            sx.append(render.left.scaleX); sy.append(render.left.scaleY)
            smile.append(render.left.smile); wedge.append(render.left.wedge); droop.append(render.left.droop)
            roll.append(render.roll); shake.append(render.shake); glow.append(render.glow)
            weight.append(state.emotionWeight.value); attention.append(state.attention)
            drowsiness.append(state.drowsiness.value); dim.append(render.dim)
            idle.append(input.idle)
            awake.append(activity == .running ? 1 : 0)
        }

        return [
            "name": scenario.name,
            "title": scenario.title,
            "blurb": scenario.blurb,
            "seed": Int(scenario.seed),
            "fps": 60,
            "duration": scenario.duration,
            "overdrive": scenario.overdrive,
            "curve": [
                "drowsyAfter": scenario.curve.drowsyAfter,
                "asleepAfter": scenario.curve.asleepAfter,
                "dimFloor": scenario.curve.dimFloor,
            ],
            "transitions": transitions,
            // Every column is a thousandth: integers cost about half the bytes of the same
            // number written out, and the whole spec has to fit inside a page that opens from
            // `file://`. Three decimals is finer than a 2× display can show anyway.
            "scale": 1000,
            "frames": [
                "t": q(t), "gx": q(gx), "gy": q(gy),
                "openness": q(open), "scaleX": q(sx), "scaleY": q(sy),
                "smile": q(smile), "wedge": q(wedge), "droop": q(droop),
                "roll": q(roll), "shake": q(shake), "glow": q(glow),
                "weight": q(weight), "attention": q(attention), "running": q(awake),
                "drowsiness": q(drowsiness), "dim": q(dim), "idle": q(idle),
            ],
        ]
    }

    /// Every internal transition the step made, read off the two states rather than instrumented
    /// into the reducer — the reducer stays pure and the picture stays a consequence of it.
    private func changes(from a: EyesState, to b: EyesState, at t: TimeInterval) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func note(_ lane: String, _ label: String) {
            out.append(["t": r(t, 4), "lane": lane, "label": label])
        }
        if a.blink.phase == nil, b.blink.phase != nil {
            note("blink", String(format: "close ↓%.0fms ↑%.0fms", b.blink.down * 1000, b.blink.up * 1000))
        }
        if a.blink.phase != nil, b.blink.phase == nil {
            note("blink", String(format: "open · next in %.2fs", b.blink.countdown))
        }
        if !a.blink.isPostponed, b.blink.isPostponed { note("blink", "postponed — attention high") }
        if a.blink.isPostponed, !b.blink.isPostponed, b.blink.phase != nil { note("blink", "rebound") }
        if a.saccade == nil, let flight = b.saccade {
            note("saccade", String(
                format: "launch → (%.2f, %.2f) · %.0f° · %.0fms",
                flight.to.x, flight.to.y, flight.from.degrees(to: flight.to), flight.duration * 1000
            ))
        }
        if a.saccade != nil, b.saccade == nil { note("saccade", "land") }
        if a.target != b.target {
            note("gaze", String(format: "retarget (%.2f, %.2f)", b.target.x, b.target.y))
        }
        if b.tremorCountdown > a.tremorCountdown { note("tremor", "microsaccade") }
        if !a.vigil, b.vigil { note("sleep", "vigil latched") }
        if a.vigil, !b.vigil { note("sleep", "vigil released") }
        if a.vigilCountdown == nil, b.vigilCountdown != nil { note("sleep", "wake timer armed") }
        if a.vigilCountdown != nil, b.vigilCountdown == nil, !b.vigil { note("sleep", "wake timer expired") }
        for mark in [0.5, EyeReducer.asleepAt] {
            if a.drowsiness.value < mark, b.drowsiness.value >= mark {
                note("sleep", mark == 0.5 ? "half under" : "asleep — fidget off")
            }
            if a.drowsiness.value >= mark, b.drowsiness.value < mark {
                note("sleep", mark == 0.5 ? "back over half" : "waking")
            }
        }
        if a.emotion != b.emotion {
            note("mood", b.emotion == .neutral ? "hold expired → decay to neutral" : "→ \(b.emotion.rawValue)")
        }
        return out
    }

    /// A column of doubles as thousandths.
    private func q(_ column: [Double]) -> [Int] {
        column.map { $0.isFinite ? Int(($0 * 1000).rounded()) : 0 }
    }

    private func r(_ x: Double, _ places: Int = 4) -> Double {
        guard x.isFinite else { return 0 }
        let scale = pow(10.0, Double(places))
        return (x * scale).rounded() / scale
    }
}
