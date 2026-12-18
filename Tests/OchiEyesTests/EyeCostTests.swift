import Foundation
import SwiftUI
import Testing

@testable import OchiEyes

/// What the face costs, measured without touching the machine.
///
/// The face's price is one multiplication: **frames per second × cost per frame**. Both halves
/// can be had offline, because the reducer is pure and `EyeClock` takes `drive: .manual` — so a
/// minute of face is a millisecond of test, and nobody has to sit still for thirty seconds while
/// `powermetrics` watches (`docs/commands/2026-08-04_idle-cost.md`, which measures whole-machine
/// power and can therefore never answer a per-process question anyway).
///
/// The frame counts here are the *real* ones. Simulated time arrives in 1/60 slices, exactly as a
/// display link would deliver it, and `EyeClock` decides which of those slices reach the reducer:
/// while running every slice is a frame, while parked they are swallowed until the park is up and
/// then exactly one frame lands. That is the same arithmetic the shipped clock does, driven by a
/// different source of time.
///
/// What is *not* real is the wall clock. `swift test` is a debug build with bounds checks and no
/// inlining, so the per-frame milliseconds below run several times over what ships. Read them as
/// an upper bound, and run `swift test -c release --filter EyeCost` for the number to quote.
@MainActor
struct EyeCostTests {

    // MARK: - The rig

    /// One thing the face could be doing for a while: how long, how idle the machine is, and what
    /// arrives at the sink each simulated second.
    private struct Scenario {
        var name: String
        /// Simulated seconds that are measured.
        var seconds: Double = 60
        /// Simulated seconds run before measuring, for states the face has to *reach* — the sink
        /// under is a spring and a ramp, not a flag.
        var warmup: Double = 0
        /// Seconds since the human last touched anything, as the model's `idleSeconds` would
        /// answer it. Takes simulated now, so a scenario can be idle from a point onward.
        var idle: (Double) -> TimeInterval = { _ in 0 }
        /// Events at this simulated instant. Called once per 1/60 slice.
        var events: (Double) -> [EyesEvent] = { _ in [] }
        var settings = EyesSettings()
    }

    /// Why a frame was drawn, as far as the state can say. Not the parker's own reason — that is
    /// private and there are fifteen of them — but the four that account for nearly all of it, so
    /// a frame count that looks too high can be attributed rather than merely disbelieved.
    private enum Cause: String, CaseIterable {
        case blink
        case saccade
        case pursuit
        /// The neck. Sprung, and it outlasts by half a second the saccade that started it.
        case neck
        /// The lids, the squash, the roll or a mood morph still travelling.
        case springs
        /// Nothing above is moving and the clock still ran: the microsaccade and the drift, which
        /// move the gaze off its aim by enough to count as a retarget every time they fire.
        case fidget
    }

    /// What one scenario cost.
    private struct Cost {
        var name: String
        var seconds: Double
        var frames: Int
        /// Wall time spent inside `EyeReducer.step` plus the render that follows it, per frame.
        /// The drawing is not in here — see `theDrawIsMeasuredSeparately`.
        var msPerFrame: Double
        var causes: [Cause: Int] = [:]

        var framesPerSecond: Double { Double(frames) / seconds }
        /// Model work only, as a share of one core. The floor under the real cost.
        var msPerSecond: Double { framesPerSecond * msPerFrame }

        func share(_ cause: Cause) -> Double {
            frames > 0 ? Double(causes[cause] ?? 0) / Double(frames) : 0
        }
    }

    /// Simulated now, in a box the model's `idleSeconds` closure can read.
    private final class Wall {
        var now: Double = 0
    }

    private func run(_ scenario: Scenario) -> Cost {
        let wall = Wall()
        let clock = EyeClock(drive: .manual)
        let model = EyesModel(
            settings: scenario.settings,
            clock: clock,
            idleSeconds: { [wall] in scenario.idle(wall.now) }
        )
        clock.start()

        let dt = 1.0 / 60
        let total = scenario.warmup + scenario.seconds
        var spent: TimeInterval = 0
        var framesAtWarmup = 0
        var measuring = scenario.warmup <= 0
        var causes: [Cause: Int] = [:]

        while wall.now < total {
            wall.now += dt
            if !measuring, wall.now >= scenario.warmup {
                framesAtWarmup = clock.framesDrawn
                spent = 0
                measuring = true
            }
            for event in scenario.events(wall.now) { model.send(event) }
            // Only the ticks are timed. Everything else in this loop is the harness, and a
            // harness that counted itself would report the test's cost as the face's.
            let before = clock.framesDrawn
            let started = ProcessInfo.processInfo.systemUptime
            clock.tick(dt: dt)
            spent += ProcessInfo.processInfo.systemUptime - started
            if measuring, clock.framesDrawn > before {
                causes[cause(of: model.state), default: 0] += 1
            }
        }

        let frames = clock.framesDrawn - framesAtWarmup
        return Cost(
            name: scenario.name,
            seconds: scenario.seconds,
            frames: frames,
            msPerFrame: frames > 0 ? spent * 1000 / Double(frames) : 0,
            causes: causes
        )
    }

    /// Read after the frame, so this is what the frame *left behind* rather than what triggered
    /// it. Ordered by how expensive the thing is to hold open: pursuit keeps the clock running for
    /// a quarter second past every sample, a blink for its whole 150ms, a saccade for its 50.
    private func cause(of state: EyesState) -> Cause {
        if state.pursuit > 0 { return .pursuit }
        if state.blink.phase != nil { return .blink }
        if state.saccade != nil { return .saccade }
        // A spring in motion, target unknown and unneeded: `isSettled` wants one, but a velocity
        // above its own epsilon is a spring that is going somewhere whatever the target is.
        let moving = 0.016
        if abs(state.headX.velocity) > moving || abs(state.headY.velocity) > moving { return .neck }
        for spring in [state.lid, state.squash, state.roll, state.shake, state.emotionWeight]
        where abs(spring.velocity) > moving {
            return .springs
        }
        return .fidget
    }

    /// Everything the face is ever doing, at the frame rate each one costs.
    private var scenarios: [Scenario] {
        // A pointer that keeps moving. 20Hz because that is the hardest the channel will push —
        // `EyesPointerChannel.minimumInterval` — so a hand on the mouse cannot cost more than this
        // however many samples the OS emits.
        let sample = EyesPointerChannel.minimumInterval
        func moving(_ t: Double) -> [EyesEvent] {
            guard Int(t / sample) != Int((t - 1.0 / 60) / sample) else { return [] }
            let phase = t * 0.7
            return [.pointer(GazePoint(x: Foundation.sin(phase), y: Foundation.cos(phase) * 0.4),
                             speed: 1.2)]
        }

        var still = EyesSettings()
        still.followsPointer = false

        // The liveliness slider is the one preference that is also a cost knob, so it gets two
        // rows: it scales the wander and blink clocks, and those clocks are what an awake face's
        // floor is made of.
        var dull = still
        dull.liveliness = 0
        var lively = still
        lively.liveliness = 1

        // The head off. Two thirds of the awake floor's frames end with the neck spring in motion,
        // and this row is what says the neck is not the *reason*: switching it off moves 13.3
        // frames a second to 11.3 and the blame to the roll spring instead. What actually drives
        // the floor is the fidget — every microsaccade and wander sets a target, and whatever
        // sprung thing chases it holds the clock open for its own settling time. The `liveliness 0`
        // row is the same claim from the other side.
        var flat = still
        flat.headTurn = 0

        return [
            Scenario(name: "awake, nothing happening", settings: still),
            Scenario(name: "awake, liveliness 0", settings: dull),
            Scenario(name: "awake, liveliness 1", settings: lively),
            Scenario(name: "awake, headTurn 0", settings: flat),
            Scenario(
                name: "awake, reduceMotion",
                settings: still
            ),
            Scenario(name: "pointer moving", seconds: 20, events: moving),
            Scenario(
                name: "pointer stopped 1s ago",
                seconds: 20,
                events: { $0 < 1 ? moving($0) : [] }
            ),
            Scenario(
                name: "one emote every 5s",
                events: { t in
                    Int(t / 5) != Int((t - 1.0 / 60) / 5) ? [.emote(.happy, intensity: 1, hold: nil)] : []
                },
                settings: still
            ),
            Scenario(
                name: "sinking (drowsy, not under)",
                seconds: 60,
                warmup: 5,
                idle: { _ in 200 },
                settings: still
            ),
            Scenario(
                name: "asleep",
                seconds: 120,
                // Long enough for the drowsiness spring to actually arrive. The ramp is minutes by
                // design, and measuring during it would price the sink, not the sleep.
                warmup: 600,
                idle: { _ in 3600 },
                settings: still
            ),
            Scenario(
                name: "asleep, then one keystroke",
                seconds: 20,
                warmup: 600,
                idle: { $0 < 610 ? 3600 : 0 },
                settings: still
            ),
        ]
    }

    // MARK: - The budget

    /// The whole claim, in one table.
    ///
    /// The assertions are budgets rather than expected values: this is a regression fence, and a
    /// test that pinned the exact frame count would go red every time a spring's stiffness moved.
    @Test func theFaceStaysInsideItsFrameBudget() {
        var costs: [Cost] = []
        for var scenario in scenarios {
            if scenario.name == "awake, reduceMotion" {
                // Not a settings switch — it comes from the system, and the model reads it per
                // frame. The scenario exists to be reported, so it runs with what this machine
                // says and is labelled accordingly.
                scenario.name += Motion.reduceMotion ? " [on here]" : " [off here — same as above]"
            }
            costs.append(run(scenario))
        }

        report(costs)

        func cost(_ prefix: String) -> Cost {
            costs.first { $0.name.hasPrefix(prefix) }!
        }

        // A sleeping face is the one that has to be nearly free: it is where the app spends its
        // nights, and the only thing it does is look at the clock often enough to notice a
        // keystroke. One frame a second, plus the slack a 1/60 quantisation of a 1s park costs.
        #expect(cost("asleep").framesPerSecond <= 1.1)

        // Awake and still is ~13 — **not** the "one to two frames a second" ADR 0051 claims, which
        // was reasoned from the parker's schedule and never measured. The schedule is right and the
        // reasoning skipped a step: the fidget sets a gaze target every second or so, a sprung
        // thing chases each one for half a second, and a chase in progress is `.running`. Budgeted
        // at 20 rather than at the measured number, because this is a fence and not a pin.
        #expect(cost("awake, nothing").framesPerSecond <= 20)

        // And the fidget is what pays for it: the slider that switches it off has to take the floor
        // down with it, or the attribution above is wrong.
        #expect(cost("awake, liveliness 0").framesPerSecond < cost("awake, nothing").framesPerSecond)

        // The expensive case, and the only one: a hand on the mouse with `followsPointer` on is a
        // continuous display-rate redraw. The budget is "not more than the display", which is
        // worth asserting because pursuit is what holds the clock open and a bug there would show
        // up as a face drawing more frames than there are.
        #expect(cost("pointer moving").framesPerSecond <= 61)
        #expect(cost("pointer moving").framesPerSecond > 20, "pursuit is not holding the clock")

        // And it has to *stop* costing that. Pursuit outlives the last sample by a quarter second
        // and fixation holds the gaze a while longer, so the test is not "it drops to zero" but "it
        // comes back to the floor a face with no pointer would be sitting at anyway".
        #expect(
            cost("pointer stopped").framesPerSecond
                < cost("awake, nothing").framesPerSecond * 1.5
        )
    }

    /// The drawing half, which the loop above cannot see: the reducer hands `EyesModel` a render,
    /// and SwiftUI turns that into paths some time later on its own schedule.
    ///
    /// `ImageRenderer` is the closest offline stand-in — it runs the same `Canvas` body into a real
    /// bitmap — but it is an **upper bound and a loose one**: it builds a view graph and allocates a
    /// buffer per call, neither of which the shipped path does per frame.
    ///
    /// It turns out to be a bound and nothing more: the three rows below come out identical to
    /// three decimal places whether the glow filter is on or the eyes are twice the size, which
    /// means what is being timed is `ImageRenderer` itself and the face's own drawing is somewhere
    /// underneath it. That is the useful finding — an upper bound of ~0.04ms a frame, glow included,
    /// is 2.4ms a second at 60fps — and the honest limit of what an offline measurement can say.
    /// Anything finer needs the drawing measured where it actually happens, which is `xctrace`.
    @Test func theDrawIsMeasuredSeparately() {
        var settings = EyesSettings()
        let size = CGSize(width: 286, height: 38)

        func draw(_ render: EyesRender, times: Int = 200) -> Double {
            let band = EyeBand(
                render: render,
                settings: settings,
                cutoutWidth: 200,
                metrics: NotchMetrics()
            )
            let renderer = ImageRenderer(content: band.frame(width: size.width, height: size.height))
            _ = renderer.cgImage  // warm: the first call builds the graph
            let started = ProcessInfo.processInfo.systemUptime
            for _ in 0..<times { _ = ImageRenderer(content: band.frame(width: size.width, height: size.height)).cgImage }
            return (ProcessInfo.processInfo.systemUptime - started) * 1000 / Double(times)
        }

        var random = SeededRandom(seed: 0x5EED_FACE)
        let curve = settings.sleepCurve
        func render(_ events: [EyesEvent], frames: Int) -> EyesRender {
            var state = EyesState()
            for _ in 0..<frames {
                (state, _) = EyeReducer.step(
                    state,
                    input: EyesInput(dt: 1.0 / 60, events: events, headTurn: settings.headTurn),
                    random: &random
                )
            }
            return EyeReducer.render(
                state,
                sleep: curve,
                palette: settings.palette,
                headTurn: settings.headTurn,
                head: settings.headPose
            )
        }

        let resting = render([], frames: 1)
        let alert = render([.emote(.alert, intensity: 1, hold: nil)], frames: 8)

        var lines = ["", "── one drawn frame, ImageRenderer upper bound ──"]
        lines.append(pad("state", 34) + pad("ms/frame", 10))
        lines.append(pad("resting, glow \(fmt(resting.glow))", 34) + pad(fmt(draw(resting)), 10))
        lines.append(pad("alert, glow \(fmt(alert.glow))", 34) + pad(fmt(draw(alert)), 10))
        settings.eyeSize = 0.9
        lines.append(pad("resting, eyeSize 0.9", 34) + pad(fmt(draw(resting)), 10))
        print(lines.joined(separator: "\n"))
    }

    // MARK: - Output

    private func report(_ costs: [Cost]) {
        var lines = ["", "── the face's cost, by what it is doing ──"]
        lines.append(
            pad("state", 34) + pad("frames/s", 10) + pad("ms/frame", 10) + pad("ms/s", 8)
                + pad("% core", 8) + "frames spent on"
        )
        for cost in costs {
            let spent = Cause.allCases
                .filter { cost.share($0) >= 0.01 }
                .sorted { cost.share($0) > cost.share($1) }
                .map { "\($0.rawValue) \(Int((cost.share($0) * 100).rounded()))%" }
                .joined(separator: ", ")
            lines.append(
                pad(cost.name, 34)
                    + pad(fmt(cost.framesPerSecond), 10)
                    + pad(fmt(cost.msPerFrame), 10)
                    + pad(fmt(cost.msPerSecond), 8)
                    + pad(fmt(cost.msPerSecond / 10), 8)
                    + spent
            )
        }
        lines.append("")
        lines.append("frames/s is real. ms/frame is model work only — step plus render, no drawing —")
        #if DEBUG
        lines.append("and this is a DEBUG build, so it runs several times over what ships. Re-run with")
        lines.append("-c release for the number to quote.")
        #else
        lines.append("from a release build, which is the number to quote.")
        #endif
        lines.append("Zero frames is the state not in the table: a hidden face stops the clock.")
        print(lines.joined(separator: "\n"))
    }

    private func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text + " " : text + String(repeating: " ", count: width - text.count)
    }

    private func fmt(_ value: Double) -> String {
        String(format: value < 10 ? "%.3f" : "%.2f", value)
    }
}
