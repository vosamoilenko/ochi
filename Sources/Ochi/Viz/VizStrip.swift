import CaptureStudio
import SwiftUI

enum VizStripContent: Equatable {
    case audio
    case working
    case progress(String, Double)
    case message(String)
}

struct VizStrip: View {
    var tape: VizTape
    var env: Float
    var settings: VizSettings
    var content: VizStripContent = .audio
    var seam: CGFloat = 0
    var corner: CGFloat = Token.Metric.notchRadius

    static func size(settings: VizSettings, stripWidth: CGFloat) -> CGSize {
        switch settings.indicator {
        case .exposure: return ExposureStrip.size
        case .eyes: return RecordingFace.size
        case .waveform: break
        }
        return CGSize(width: stripWidth, height: VizSettings.heightRange.clamp(settings.height))
    }

    static func corner(settings: VizSettings, metrics: NotchMetrics) -> CGFloat {
        switch settings.indicator {
        case .exposure: 16
        case .eyes: 14
        case .waveform: metrics.stripRadius
        }
    }

    /// Ticks per `VizTape.tick`. The exposure moves one point per tick, so it takes two to keep the waveform's pace.
    static func tapeSpeed(_ settings: VizSettings) -> Double {
        switch settings.indicator {
        case .exposure: 2
        case .eyes: 1
        case .waveform: settings.speed
        }
    }

    var body: some View {
        let live = content == .audio || content == .working
        if live, settings.indicator == .exposure, let shader = ExposureShader.shared {
            ExposureStrip(shader: shader, tape: tape, seam: seam, corner: corner, isRecording: content == .audio)
                .allowsHitTesting(false)
        } else if live, settings.indicator != .waveform {
            let time = (Double(tape.count) + tape.frac) * VizTape.tick
            let listening = RecordingFace.Mode.listening(level: Double(env), onset: Double(env - tape.env[5]))
            RecordingFace(content == .working ? .processing : listening, time: time)
                .padding(.top, seam)
                .background(.black, in: shell)
                .allowsHitTesting(false)
        } else {
            waveform
        }
    }

    private var waveform: some View {
        ZStack {
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
                let rect = CGRect(
                    x: corner,
                    y: seam,
                    width: size.width - corner * 2,
                    height: size.height - seam
                )
                guard rect.width > 2, rect.height > 2 else { return }
                switch content {
                case .audio, .working:
                    drawScope(in: rect, context: &context)
                    VizGrain.apply(
                        settings.grain,
                        in: CGRect(
                            x: 0, y: seam, width: size.width, height: size.height - seam
                        ),
                        step: tape.count,
                        context: &context
                    )
                case .progress(_, let fraction):
                    drawProgress(fraction, in: rect, context: &context)
                case .message:
                    break
                }
            }
            .opacity(content == .working ? 0.4 : 1)
            label
                .padding(.top, seam)
        }
        .background { shell.fill(palette.ink(.ground, 1)) }
        .clipShape(shell)
        .allowsHitTesting(false)
    }

    private var shell: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            bottomLeadingRadius: corner,
            bottomTrailingRadius: corner,
            style: .continuous
        )
    }

    // MARK: Words

    @ViewBuilder
    private var label: some View {
        switch content {
        case .message(let text):
            Text(text)
                .font(Token.Typo.detail)
                .foregroundStyle(Token.Palette.error)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, Token.Metric.base * 2)
        case .progress(let what, let fraction):
            Text("Downloading \(what) — \(Int(fraction * 100))%")
                .font(Token.Typo.meta)
                .foregroundStyle(Token.Palette.ashMid)
                .lineLimit(1)
        default:
            EmptyView()
        }
    }

    // MARK: Geometry

    static let pitch: CGFloat = 2

    func x(_ k: Int, in rect: CGRect) -> CGFloat {
        rect.maxX - (CGFloat(k) + CGFloat(tape.frac)) * Self.pitch
    }

    func samples(in rect: CGRect) -> Int {
        min(VizTape.length - 1, Int((rect.width / Self.pitch).rounded(.up)) + 3)
    }

    var palette: VizPalette { settings.palette.palette }

    func ink(_ role: VizRole, _ alpha: Double) -> Color {
        palette.ink(role, alpha)
    }

    func ink(_ alpha: Double) -> Color { ink(.ink, alpha) }

    func accent(_ alpha: Double) -> Color { ink(.accent, alpha) }

    func dim(_ alpha: Double) -> Color { ink(.dim, alpha) }

    func fade(_ k: Int, of n: Int) -> Double {
        let age = Double(k) / Double(max(1, n))
        let depth = 0.8 - 0.72 * settings.glow
        return 1 - depth * pow(age, 1.4)
    }

    // MARK: Oscilloscope

    private func drawScope(in rect: CGRect, context: inout GraphicsContext) {
        let mid = rect.midY
        let n = samples(in: rect)
        let swing = rect.height / 2 * settings.amp

        var axis = Path()
        axis.move(to: CGPoint(x: rect.minX, y: mid.rounded() + 0.5))
        axis.addLine(to: CGPoint(x: rect.maxX, y: mid.rounded() + 0.5))
        context.stroke(axis, with: .color(dim(0.22)), lineWidth: 1)

        let points = (0..<n).map { k in
            CGPoint(x: x(k, in: rect), y: mid + CGFloat(tape.signal[k]) * swing)
        }
        let weight = 0.9 + settings.thickness * 1.6

        // Drawn in runs rather than one path: a stroke carries one colour, and the fade is per sample.
        let mid2 = { (i: Int) in
            CGPoint(
                x: (points[i].x + points[i + 1].x) / 2,
                y: (points[i].y + points[i + 1].y) / 2
            )
        }
        let step = 8
        var k = 0
        while k < points.count - 1 {
            let end = min(k + step, points.count - 2)
            var run = Path()
            // Each run starts where the last one ended; starting at the sample leaves a gap per run.
            run.move(to: k == 0 ? points[0] : mid2(k - 1))
            for i in k...end { run.addQuadCurve(to: mid2(i), control: points[i]) }
            context.stroke(
                run,
                with: .color(ink(0.92 * fade(k, of: n))),
                style: StrokeStyle(lineWidth: weight, lineCap: .butt, lineJoin: .round)
            )
            k = end + 1
        }

        guard let head = points.first else { return }
        let radius = 1.4 + 1.6 * CGFloat(env)
        context.fill(
            Path(ellipseIn: CGRect(
                x: head.x - radius, y: head.y - radius,
                width: radius * 2, height: radius * 2
            )),
            with: .color(accent(0.7 + 0.3 * Double(env)))
        )
    }

    // MARK: Downloading

    private func drawProgress(
        _ fraction: Double, in rect: CGRect, context: inout GraphicsContext
    ) {
        let y = rect.maxY - 4.5
        var track = Path()
        track.move(to: CGPoint(x: rect.minX + 12, y: y))
        track.addLine(to: CGPoint(x: rect.maxX - 12, y: y))
        context.stroke(track, with: .color(dim(0.2)), lineWidth: 2)

        let span = (rect.width - 24) * max(0, min(1, fraction))
        guard span > 0 else { return }
        var done = Path()
        done.move(to: CGPoint(x: rect.minX + 12, y: y))
        done.addLine(to: CGPoint(x: rect.minX + 12 + span, y: y))
        context.stroke(
            done,
            with: .color(ink(0.7)),
            style: StrokeStyle(lineWidth: 2, lineCap: .round)
        )
    }
}
