import SwiftUI

struct BloomSpring: Sendable {
    var x: Double
    var v: Double = 0
    var target: Double

    init(_ value: Double) {
        self.x = value
        self.target = value
    }

    mutating func step(stiffness: Double, damping: Double, dt: Double) {
        let accel = stiffness * (target - x) - damping * v
        v += accel * dt
        x += v * dt
    }
}

@MainActor
@Observable
final class BloomEyesModel {
    static let stageWidth: CGFloat = 720
    static let stageHeight: CGFloat = 648
    static let eyeWidth: Double = 58
    static let eyeHeight: Double = 54
    static let eyeGap: Double = 22
    static let restY: Double = 102
    static let wakeYFraction: Double = 0.44
    static let wakeScale: Double = 1.45
    static let smileAmount: Double = 0.64

    var open = BloomSpring(0)
    var smile = BloomSpring(0)
    var squash = BloomSpring(1)
    var gx = BloomSpring(0)
    var gy = BloomSpring(0)
    var roll = BloomSpring(0)
    var glow = BloomSpring(0)
    var wake = BloomSpring(0)
    var posY = BloomSpring(Double(stageHeight) * wakeYFraction)
    var scale = BloomSpring(wakeScale)
    var bounce = BloomSpring(0)

    var clock: Double = 0
    var isUIRevealed = false
    var isAwake = false

    private var scheduled: [(time: Double, action: @MainActor () -> Void)] = []
    private var happyUntil: Double = 0
    private var blinkAt: Double = -1
    private var nextBlink: Double = 3.0
    private var wanderIn: Double = 2.0
    private var pointer: CGPoint?
    private var overEyes = false
    private var lastTickDate: Date?

    init() {
        replayWakeUp()
    }

    func replayWakeUp() {
        clock = 0
        isUIRevealed = false
        isAwake = false
        happyUntil = 0
        blinkAt = -1
        nextBlink = 3.0
        wanderIn = 2.0
        lastTickDate = nil

        let wakeY = Double(Self.stageHeight) * Self.wakeYFraction
        open = BloomSpring(0)
        smile = BloomSpring(0)
        squash = BloomSpring(1)
        gx = BloomSpring(0)
        gy = BloomSpring(0)
        roll = BloomSpring(0)
        glow = BloomSpring(0)
        wake = BloomSpring(0)
        posY = BloomSpring(wakeY)
        scale = BloomSpring(Self.wakeScale)
        bounce = BloomSpring(0)

        scheduled = [
            (0.20, { [weak self] in self?.glow.target = 0.34 }),
            (1.15, { [weak self] in
                guard let self else { return }
                self.glow.target = 0.75
                self.wake.target = 0.30
                self.open.target = 0.13
            }),
            (1.60, { [weak self] in self?.open.target = 0.02 }),
            (2.00, { [weak self] in
                guard let self else { return }
                self.open.target = 1.0
                self.wake.target = 1.0
                self.glow.target = 1.0
                self.glow.v += 5.0
                self.squash.v += 2.2
                self.scale.v += 0.9
            }),
            (2.70, { [weak self] in self?.triggerBlink() }),
            (2.90, { [weak self] in self?.triggerHappy(duration: 0.8) }),
            (3.55, { [weak self] in
                guard let self else { return }
                self.gx.target = -0.85
                self.gy.target = 0.10
            }),
            (3.95, { [weak self] in self?.gx.target = 0.85 }),
            (4.35, { [weak self] in
                guard let self else { return }
                self.gx.target = 0
                self.gy.target = 0.20
                self.posY.target = Self.restY
                self.scale.target = 1.0
                self.isUIRevealed = true
            }),
            (4.90, { [weak self] in
                guard let self else { return }
                self.isAwake = true
                self.triggerHappy(duration: 0.7, kick: false)
            }),
        ]
    }

    /// Called as the frames stop, so a pause never freezes the eyes mid-blink.
    func rest() {
        blinkAt = -1
    }

    func triggerBlink() {
        if blinkAt < 0 { blinkAt = clock }
    }

    func triggerHappy(duration: Double = 1.0, kick: Bool = true) {
        happyUntil = clock + duration
        smile.target = Self.smileAmount
        squash.target = 0.94
        if kick {
            bounce.v -= 85
            glow.v += 1.5
        }
    }

    func updatePointer(_ point: CGPoint?, in size: CGSize) {
        pointer = point
        guard let point, isAwake else {
            overEyes = false
            return
        }
        let center = pairCenter(in: size)
        overEyes = abs(point.x - center.x) < CGFloat(Self.eyeWidth * 1.5 + Self.eyeGap)
            && abs(point.y - center.y) < CGFloat(Self.eyeHeight * 1.1)
    }

    func handleTap(at point: CGPoint, in size: CGSize) {
        updatePointer(point, in: size)
        if overEyes {
            triggerBlink()
            triggerHappy(duration: 1.2)
        }
    }

    func advance(to date: Date, canvasSize: CGSize) {
        let dt: Double
        if let last = lastTickDate {
            dt = min(0.05, max(0, date.timeIntervalSince(last)))
        } else {
            dt = 1.0 / 60.0
        }
        lastTickDate = date
        let substeps = max(1, Int((dt * 240).rounded()))
        let subDt = dt / Double(substeps)
        for _ in 0..<substeps {
            tick(dt: subDt, canvasSize: canvasSize)
        }
    }

    func tick(dt: Double, canvasSize: CGSize = CGSize(width: stageWidth, height: stageHeight)) {
        clock += dt
        while let first = scheduled.first, first.time <= clock {
            scheduled.removeFirst()
            first.action()
        }
        if happyUntil > 0, clock > happyUntil {
            happyUntil = 0
            smile.target = 0
            squash.target = 1
        }
        if isAwake {
            nextBlink -= dt
            if nextBlink <= 0 {
                triggerBlink()
                nextBlink = Double.random(in: 0...1) < 0.18 ? 0.32 : Double.random(in: 2.4...6.0)
            }
            if let pointer {
                let w = max(1.0, Double(canvasSize.width))
                let h = max(1.0, Double(canvasSize.height))
                gx.target = max(-1, min(1, (Double(pointer.x) - w / 2) / (w * 0.36)))
                gy.target = max(-0.6, min(1, (Double(pointer.y) - posY.x) / (h * 0.5)))
            } else {
                wanderIn -= dt
                if wanderIn <= 0 {
                    wanderIn = Double.random(in: 1.4...4.0)
                    gx.target = Double.random(in: -0.55...0.55)
                    gy.target = Double.random(in: 0.15...0.75)
                }
            }
            open.target = overEyes ? 1.08 : (happyUntil > 0 ? 0.90 : 1.0)
            scale.target = overEyes ? 1.05 : 1.0
        }
        roll.target = gx.x * 0.05

        open.step(stiffness: 210, damping: 13, dt: dt)
        smile.step(stiffness: 240, damping: 22, dt: dt)
        squash.step(stiffness: 300, damping: 13, dt: dt)
        gx.step(stiffness: 110, damping: 17, dt: dt)
        gy.step(stiffness: 110, damping: 17, dt: dt)
        roll.step(stiffness: 150, damping: 12, dt: dt)
        glow.step(stiffness: 46, damping: 9, dt: dt)
        wake.step(stiffness: 60, damping: 14, dt: dt)
        posY.step(stiffness: 42, damping: 12, dt: dt)
        scale.step(stiffness: 70, damping: 11, dt: dt)
        bounce.step(stiffness: 330, damping: 13, dt: dt)
    }

    var blinkMultiplier: Double {
        guard blinkAt >= 0 else { return 1 }
        let p = clock - blinkAt
        if p < 0.075 {
            let u = p / 0.075
            return 1 - 0.97 * u * u
        }
        if p < 0.10 { return 0.03 }
        if p < 0.25 {
            let u = (p - 0.10) / 0.15
            return 0.03 + 0.97 * (1 - pow(1 - u, 3))
        }
        blinkAt = -1
        return 1
    }

    func pairCenter(in size: CGSize) -> CGPoint {
        let s = scale.x
        let x = Double(size.width) / 2 + gx.x * Self.eyeWidth * s * 0.40
        let y = posY.x + gy.x * Self.eyeHeight * s * 0.30 + bounce.x
        return CGPoint(x: x, y: y)
    }
}

struct BloomEyesCanvas: View {
    let model: BloomEyesModel
    let isPaused: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: isPaused)) { timeline in
            Canvas { context, size in
                drawScene(into: &context, size: size)
            }
            .onChange(of: timeline.date) { _, date in
                model.advance(to: date, canvasSize: CGSize(
                    width: BloomEyesModel.stageWidth,
                    height: BloomEyesModel.stageHeight
                ))
            }
        }
        .background(Color.black)
    }

    private func drawScene(into context: inout GraphicsContext, size: CGSize) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))

        let wake = min(1, max(0, model.wake.x))
        let breath = 1 + (1 - wake) * 0.30 * sin(model.clock * 1.5)
            + wake * 0.035 * sin(model.clock * 1.1)
        let glowLevel = min(1.45, max(0, model.glow.x) * breath * (1 + max(0, model.smile.x) * 0.30))
        let center = model.pairCenter(in: size)
        let lit = glowLevel
            * min(1.1, 0.3 + 0.7 * max(0, model.open.x) * model.blinkMultiplier)
            * (0.35 + 0.65 * wake)

        // Smooth analytic elliptical bloom halos + horizontal lens streak (zero hard seams)
        let halos: [(rx: CGFloat, ry: CGFloat, color: Color, alpha: Double)] = [
            (340, 270, Color(red: 224 / 255, green: 163 / 255, blue: 46 / 255), 0.16),
            (195, 168, Color(red: 1.0, green: 185 / 255, blue: 95 / 255), 0.36),
            (320, 52, Color(red: 1.0, green: 224 / 255, blue: 174 / 255), 0.24),
        ]

        for halo in halos {
            let a = halo.alpha * lit
            guard a > 0.003 else { continue }
            var haloCtx = context
            haloCtx.blendMode = .plusLighter
            haloCtx.translateBy(x: center.x, y: center.y)
            haloCtx.scaleBy(x: halo.rx, y: halo.ry)
            let gradient = Gradient(stops: [
                .init(color: halo.color.opacity(a), location: 0),
                .init(color: halo.color.opacity(a * 0.52), location: 0.22),
                .init(color: halo.color.opacity(a * 0.16), location: 0.50),
                .init(color: halo.color.opacity(a * 0.03), location: 0.78),
                .init(color: halo.color.opacity(0), location: 1.0),
            ])
            haloCtx.fill(
                Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: 1)
            )
        }

        // Layered optical blur bloom around the actual eye silhouettes
        let bloomPasses: [(radius: CGFloat, color: Color, alpha: Double, warmOnly: Bool)] = [
            (30, Color(red: 1.0, green: 190 / 255, blue: 100 / 255), 0.72, false),
            (16, Color(red: 1.0, green: 214 / 255, blue: 150 / 255), 0.54, false),
            (7, Color(red: 1.0, green: 238 / 255, blue: 205 / 255), 0.38, true),
        ]
        for pass in bloomPasses {
            let factor = pass.warmOnly ? (0.4 + 0.6 * wake) : 1.0
            let a = pass.alpha * glowLevel * factor
            guard a > 0.004 else { continue }
            var bloomCtx = context
            bloomCtx.blendMode = .plusLighter
            bloomCtx.addFilter(.blur(radius: pass.radius))
            drawEyes(into: &bloomCtx, center: center, color: pass.color.opacity(min(1, a)))
        }

        // Crisp foreground eyes: ember-warm while asleep, luminous pure white awake
        let hot = min(1, wake * 1.7)
        let eyeColor = Color(
            red: 1.0,
            green: (176.0 + (255.0 - 176.0) * hot) / 255.0,
            blue: (96.0 + (255.0 - 96.0) * hot) / 255.0
        ).opacity(0.5 + 0.5 * wake)
        drawEyes(into: &context, center: center, color: eyeColor)
    }

    private func drawEyes(into context: inout GraphicsContext, center: CGPoint, color: Color) {
        let s = model.scale.x
        let w0 = BloomEyesModel.eyeWidth * s
        let h0 = BloomEyesModel.eyeHeight * s
        let gap = BloomEyesModel.eyeGap * s
        let asleep = 1 - min(1, max(0, model.wake.x))
        let breath = 1 + asleep * 0.03 * sin(model.clock * 1.5)
        let open = max(0, model.open.x) * model.blinkMultiplier
        let smile = max(0, model.smile.x)
        let gx = model.gx.x

        var eyesCtx = context
        eyesCtx.translateBy(x: center.x, y: center.y)
        eyesCtx.rotate(by: .radians(model.roll.x))

        for side in [-1.0, 1.0] {
            let near = 1 + side * gx * 0.10
            let w = w0 * near * (1 + (1 - model.squash.x) * 0.60) * (1 + asleep * 0.06)
            let h = max(max(2, h0 * 0.045), h0 * near * model.squash.x * breath * open)
            let x = side * (gap / 2 + w0 / 2) - gx * w0 * 0.05
            let rect = CGRect(x: x - w / 2, y: -h / 2, width: w, height: h)
            let radius = min(w, h) * 0.37

            var single = eyesCtx
            single.clip(to: Path(roundedRect: rect, cornerRadius: radius, style: .continuous))

            var shape = Path()
            shape.addRect(CGRect(x: x - w, y: -h, width: w * 2, height: h * 2))
            if smile > 0.01 {
                let rise = h * 0.90 - smile * h * 0.55
                let ew = w * 0.72 * 2
                let eh = h * 0.60 * 2
                shape.addEllipse(in: CGRect(x: x - ew / 2, y: rise - eh / 2, width: ew, height: eh))
            }
            single.fill(shape, with: .color(color), style: FillStyle(eoFill: true))
        }
    }
}
