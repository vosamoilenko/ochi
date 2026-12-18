import MetalKit
import SwiftUI

/// `ExposureShader` on screen. The view draws only when SwiftUI hands it a new tape, which the
/// strip's frame clock does once per frame while recording.
struct ExposureStrip: NSViewRepresentable {
    /// Taller and wider than the eyes alone, so the trace has room to swing and to fade out before the far end.
    static let size = CGSize(width: 264, height: 40)

    let shader: ExposureShader
    var tape: VizTape
    var seam: CGFloat
    var corner: CGFloat
    var isRecording: Bool

    func makeCoordinator() -> Painter { Painter(strip: self) }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: shader.device)
        view.colorPixelFormat = ExposureShader.pixelFormat
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.layer?.isOpaque = false
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.strip = self
        view.needsDisplay = true
    }

    @MainActor
    final class Painter: NSObject, MTKViewDelegate {
        var strip: ExposureStrip

        init(strip: ExposureStrip) { self.strip = strip }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard view.bounds.width > 0, let pass = view.currentRenderPassDescriptor,
                let drawable = view.currentDrawable
            else { return }
            let tape = strip.tape
            // The shader's random walk repeats every 16384 ticks, so the count wraps there without a jump.
            // The second period keeps `count - age` positive for the oldest sample.
            let count = tape.count % 16384 + 16384
            let frame = ExposureShader.Frame(
                size: SIMD2(Float(view.bounds.width), Float(view.bounds.height)),
                scale: Float(view.drawableSize.width / view.bounds.width),
                seam: Float(strip.seam),
                corner: Float(strip.corner),
                count: Float(count),
                frac: Float(tape.frac),
                time: Float((Double(count) + tape.frac) * VizTape.tick / 2),
                presence: strip.isRecording ? 1 : 0)
            strip.shader.draw(
                frame, history: tape.env, pass: pass, present: drawable)
        }
    }
}
