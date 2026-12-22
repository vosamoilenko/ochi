import Foundation
import Metal
import os

/// The recording face and its voice as a long exposure of a tube: the eyes at the right, the red
/// dot at the left, and a white trace drawn out of one eye into the dot, smeared and under grain.
///
/// The source is compiled off the main actor via `prewarm()` at launch (falling back to synchronous
/// compilation only if accessed before prewarm completes). `nil` when there is no GPU or the source
/// does not compile, and the strip then draws the eyes.
@MainActor
final class ExposureShader {
    private struct Compiled: @unchecked Sendable {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState
    }

    private enum CacheState: @unchecked Sendable {
        case empty
        case ready(Compiled?)
    }

    private nonisolated static let cache = OSAllocatedUnfairLock<CacheState>(initialState: .empty)
    private nonisolated static let prewarmStarted = OSAllocatedUnfairLock<Bool>(initialState: false)

    static let shared: ExposureShader? = {
        guard let compiled = cachedOrCompile() else { return nil }
        return ExposureShader(compiled: compiled)
    }()

    /// Compiles the Metal library on a utility queue so first dictation never stalls `@MainActor`.
    nonisolated static func prewarm() {
        let shouldStart = prewarmStarted.withLock { started -> Bool in
            if started { return false }
            started = true
            return true
        }
        guard shouldStart else { return }
        DispatchQueue.global(qos: .utility).async {
            let compiled = compilePipeline()
            cache.withLock { state in
                if case .empty = state { state = .ready(compiled) }
            }
        }
    }

    private nonisolated static func cachedOrCompile() -> Compiled? {
        if case .ready(let compiled) = cache.withLock({ $0 }) {
            return compiled
        }
        let compiled = compilePipeline()
        return cache.withLock { state in
            if case .ready(let existing) = state { return existing }
            state = .ready(compiled)
            return compiled
        }
    }

    private nonisolated static func compilePipeline() -> Compiled? {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: Self.source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "exposureVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "exposureFragment")
            descriptor.colorAttachments[0].pixelFormat = Self.pixelFormat
            let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            return Compiled(device: device, queue: queue, pipeline: pipeline)
        } catch {
            NSLog("ExposureShader: %@", String(describing: error))
            return nil
        }
    }

    static let samples = 256

    struct Frame {
        /// The strip in points, and the pixels per point it is drawn at.
        var size: SIMD2<Float>
        var scale: Float
        /// Points at the top left black, behind the hardware notch.
        var seam: Float
        var corner: Float
        /// Ticks pushed so far and the part of the next one, as `VizTape` counts them.
        var count: Float
        var frac: Float
        var time: Float
        /// 1 while recording. Lower dims the trace and takes the voice out of it.
        var presence: Float
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var scratch = [Float](repeating: 0, count: ExposureShader.samples)

    private init(compiled: Compiled) {
        self.device = compiled.device
        self.queue = compiled.queue
        self.pipeline = compiled.pipeline
    }

    nonisolated static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    /// One frame into `pass`. `history` is the level per tick, newest first.
    @discardableResult
    func draw<C: Collection>(
        _ frame: Frame,
        history: C,
        pass: MTLRenderPassDescriptor,
        present: MTLDrawable? = nil
    ) -> MTLCommandBuffer? where C.Element == Float {
        var filled = 0
        for sample in history.prefix(Self.samples) {
            scratch[filled] = sample
            filled += 1
        }
        while filled < Self.samples {
            scratch[filled] = 0
            filled += 1
        }
        guard let buffer = queue.makeCommandBuffer(),
            let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        var frame = frame
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
        // 256 floats = 1024 bytes, well under Metal's 4096-byte inline limit; avoids a shared mutable texture and `waitUntilScheduled`.
        encoder.setFragmentBytes(scratch, length: Self.samples * MemoryLayout<Float>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if let present { buffer.present(present) }
        buffer.commit()
        return buffer
    }

    private nonisolated static let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct Frame {
            float2 size;
            float scale;
            float seam;
            float corner;
            float count;
            float frac;
            float time;
            float presence;
        };

        struct Vertex { float4 position [[position]]; };

        vertex Vertex exposureVertex(uint id [[vertex_id]]) {
            float2 corner = float2((id << 1) & 2, id & 2);
            Vertex out;
            out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
            return out;
        }

        static float hash(float2 p) {
            p = fract(p * float2(123.34, 456.21));
            p += dot(p, p + 45.32);
            return fract(p.x * p.y);
        }

        static float noise(float2 p) {
            float2 i = floor(p), f = fract(p);
            f = f * f * (3.0 - 2.0 * f);
            return mix(mix(hash(i), hash(i + float2(1, 0)), f.x),
                       mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
        }

        // Which way the trace leans at a sample: a slow random walk tied to the sample, so it
        // scrolls with the trace instead of sliding under it.
        static float lean(float sample) {
            float at = sample / 4.0, i = floor(at), f = at - i;
            f = f * f * (3.0 - 2.0 * f);
            float a = hash(float2(fmod(i, 4096.0), 1.7)), b = hash(float2(fmod(i + 1.0, 4096.0), 1.7));
            return mix(a, b, f) * 2.0 - 1.0;
        }

        // The face sits at the right end and the red dot at the left. The trace leaves the face's
        // right eye, the one nearer the dot, crosses the pill and is drawn into the dot.
        constant float eyeGap = 6.7;
        constant float faceInset = 30.0;
        constant float dotX = 24.0;
        constant float dotRadius = 4.0;
        constant float3 dotColor = float3(1.0, 0.23, 0.19);

        // Points travelled from the eye towards the dot.
        static float along(float x, Frame u) { return (u.size.x - faceInset) - eyeGap - x; }

        static float sampleLevel(constant float *levels, float age) {
            float clamped = clamp(age, 0.0, 255.0);
            uint i0 = uint(floor(clamped));
            uint i1 = min(i0 + 1u, 255u);
            return mix(levels[i0], levels[i1], clamped - float(i0));
        }

        static float loudness(float x, Frame u, constant float *levels) {
            float age = max(0.0, along(x, u) - u.frac);
            return sampleLevel(levels, age) * u.presence;
        }

        static float wave(float x, float reach, float eyeLift, Frame u, constant float *levels) {
            float from = along(x, u);
            float b = lean(u.count - (from - u.frac));
            float swing = sign(b) * pow(abs(b), 0.55) * pow(loudness(x, u, levels), 1.1) * reach;
            // Flat while the body is still eye or dot: a swing there would show as a hard spike.
            float open = smoothstep(14.0, 46.0, from) * smoothstep(dotX + 16.0, dotX + 48.0, x);
            return swing * open + eyeLift * (1.0 - smoothstep(0.0, 22.0, from));
        }

        static float eye(float2 q, float tall, float scale) {
            float2 box = float2(3.8, tall + 0.44);
            float r = min(box.x, box.y);
            float2 d = abs(q) - box + r;
            float sd = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r;
            return clamp(0.5 - sd * scale, 0.0, 1.0) + exp(-max(sd, 0.0) * 0.9) * 0.18;
        }

        static float ease(float v) {
            float x = clamp(v, 0.0, 1.0);
            return x * x * (3.0 - 2.0 * x);
        }

        fragment float4 exposureFragment(Vertex in [[stage_in]], constant Frame &u [[buffer(0)]],
                                         constant float *levels [[buffer(1)]]) {
            float2 p = in.position.xy / u.scale;

            // The two bottom corners, cut in alpha: a clip on the hosting view does not reach a Metal layer.
            float2 q = float2(max(u.corner - p.x, p.x - (u.size.x - u.corner)), p.y - (u.size.y - u.corner));
            float outside = (q.x > 0.0 && q.y > 0.0) ? length(q) - u.corner : -1.0;
            float alpha = clamp(0.5 - outside * u.scale, 0.0, 1.0);

            // Pixels above the seam sit behind the hardware notch and are always flat black.
            if (p.y < u.seam) {
                return float4(float3(0.02) * alpha, alpha);
            }

            float span = (u.size.y - u.seam) / 2.0;
            float y = u.seam + span - p.y;
            float origin = (u.size.x - faceInset) - eyeGap;
            float reach = span - 10.5;

            float newest = levels[0] * u.presence;
            // How far the eyes ride up with the voice; the trace starts at that height and settles to the middle.
            float eyeLift = 3.0 * newest - 0.8 * u.presence;
            float phase = fmod(u.time + 2.26, 4.8);
            float blink = ease(phase / 0.045) * (1.0 - ease((phase - 0.045) / 0.1)) * u.presence;
            float tall = mix(1.5, 3.55 + 0.86 * newest, u.presence) * (1.0 - blink);
            float dotSize = dotRadius + 0.5 * newest;

            // One body from eye to dot instead of a line laid between two shapes. `leaving` is 0 at
            // the eye and 1 once the trace is itself; `arriving` is 1 at the dot. The body is as
            // thick and as crisp as the eye where it leaves, thins and softens into the trace, and
            // swells and sharpens again into the dot. Glow, smear and grain come in over the same run.
            float arriving = (1.0 - smoothstep(0.0, 36.0, p.x - dotX)) * u.presence;
            float grain = hash(in.position.xy + fmod(floor(u.time * 24.0), 1024.0) * 7.13);

            float light = 0.0;
            if (p.x > dotX - 3.0 && p.x < origin + 3.0 && abs(y) < span - 4.0) {
                float leaving = smoothstep(0.0, 34.0, origin - p.x);
                float body = 1.25 + (tall + 0.26 - 1.25) * pow(1.0 - leaving, 2.4)
                    + (dotSize - 1.25) * pow(arriving, 2.4);
                float soft = mix(0.4, 1.9, leaving) * mix(1.0, 0.3, pow(arriving, 2.0));
                float haze = leaving * (1.0 - pow(arriving, 1.5));

                for (int k = -2; k <= 2; k++) {
                    float x = p.x + float(k) * 1.4 * haze;
                    float w = wave(x, reach, eyeLift, u, levels);
                    float slope = wave(x + 0.5, reach, eyeLift, u, levels) - wave(x - 0.5, reach, eyeLift, u, levels);
                    float d = abs(y - w) / sqrt(1.0 + slope * slope);
                    float weight = 1.0 - abs(float(k)) * 0.26;
                    light += weight * ((1.0 - smoothstep(body - soft, body + soft, d)) * 0.95
                        + exp(-d * d * 0.05) * 0.26 * haze);
                    float trail = (w - y) * sign(w);
                    light += weight * step(0.0, trail) * exp(-trail * 0.2) * smoothstep(0.0, 2.0, abs(w))
                        * 0.5 * loudness(x, u, levels) * haze;
                }
                light *= 0.55;
                light *= mix(1.0, (0.75 + 0.5 * noise(float2(p.x * 2.2, y * 0.12 + u.time * 0.4))) * (0.75 + 0.5 * grain), haze);
                // Nothing past the eye's or the dot's own middle. The swing stops well short of the top and bottom and the
                // smear is faded out over a long run before them, so the trace never looks cut off by the pill.
                light *= smoothstep(origin + 3.0, origin, p.x) * smoothstep(dotX - 3.0, dotX, p.x)
                    * (1.0 - smoothstep(span - 12.0, span - 4.0, abs(y)));
                light = (1.0 - exp(-light * 1.8)) * mix(0.3, 1.0, u.presence);
            }
            float3 color = light * mix(float3(1.0), dotColor, smoothstep(0.0, 1.0, arriving * 1.25));

            float2 face = float2(p.x - (u.size.x - faceInset), y - eyeLift);
            float eyes = max(eye(face + float2(eyeGap, 0.0), tall - 0.18, u.scale),
                             eye(face - float2(eyeGap, 0.0), tall + 0.18, u.scale));
            color = max(color, float3(min(1.0, eyes) * mix(0.55, 1.0, u.presence)));

            // The dot is there while the mic is open, and swells a little with the voice it takes in.
            float sd = length(float2(p.x - dotX, y)) - dotSize;
            float dot = clamp(0.5 - sd * u.scale, 0.0, 1.0) + exp(-max(sd, 0.0) * 0.55) * (0.35 + 0.3 * newest);
            color = max(color, dotColor * min(1.0, dot) * u.presence);
            color += 0.02 * grain;

            return float4((float3(0.02) + color) * alpha, alpha);
        }
        """
}
