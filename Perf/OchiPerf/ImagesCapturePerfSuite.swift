import CaptureCore
import Foundation
import Metal
import Testing
@testable import Ochi

@Suite("OchiPerf: Images & Capture", .serialized)
struct ImagesCapturePerfSuite {
    @Test(.enabled(if: PerfConfig.suiteEnabled("images")))
    func imagePipelineAndOCRPerf() async throws {
        let dir = try PerfFixtures.tempDirectory(prefix: "images")
        defer { try? FileManager.default.removeItem(at: dir) }

        let png4K = PerfFixtures.makeTextScreenshotPNG(width: 3840, height: 2160)
        let png1080 = PerfFixtures.makeTextScreenshotPNG(width: 1920, height: 1080)

        // 1) 4K Thumbnail generation
        _ = PerfMeasure.sync(
            id: "images.thumbnail.4k_to_400px",
            suite: "images",
            warmup: 2,
            iterations: PerfConfig.scale.scaled(15, min: 5),
            bytesPerOp: png4K.count,
            meta: ["srcKB": "\(png4K.count / 1024)"]
        ) {
            let thumb = Thumbnailer.png(from: png4K, maxPixel: BlobStore.thumbnailMaxPixel)
            PerfMeasure.blackHole(thumb?.count ?? 0)
        }

        // 2) BlobStore write + thumbnail + read
        let blobStore = try BlobStore(root: dir)
        var lastBlob = ""
        _ = try await PerfMeasure.async(
            id: "images.blobstore.store_1080p",
            suite: "images",
            warmup: 2,
            iterations: PerfConfig.scale.scaled(15, min: 5),
            bytesPerOp: png1080.count
        ) {
            lastBlob = try await blobStore.store(imageData: png1080, type: "public.png")
        }

        _ = await PerfMeasure.async(
            id: "images.blobstore.read_thumb",
            suite: "images",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(80, min: 20)
        ) {
            let data = await blobStore.thumbnailData(lastBlob)
            PerfMeasure.blackHole(data?.count ?? 0)
        }

        // 3) JPEG & HEIC compression of 4K screenshot
        var jpegBytes = 0
        _ = try await PerfMeasure.async(
            id: "images.compress.jpeg_4k",
            suite: "images",
            warmup: 1,
            iterations: PerfConfig.scale.scaled(8, min: 3),
            bytesPerOp: png4K.count,
            meta: ["srcKB": "\(png4K.count / 1024)"]
        ) {
            let out = try await ImageCompressionService.encode(
                png4K,
                as: ImageOptimization(format: .jpeg, quality: 0.8)
            )
            jpegBytes = out.count
            PerfMeasure.blackHole(jpegBytes)
        }

        var heicBytes = 0
        _ = try await PerfMeasure.async(
            id: "images.compress.heic_4k",
            suite: "images",
            warmup: 1,
            iterations: PerfConfig.scale.scaled(6, min: 3),
            bytesPerOp: png4K.count,
            meta: ["srcKB": "\(png4K.count / 1024)"]
        ) {
            let out = try await ImageCompressionService.encode(
                png4K,
                as: ImageOptimization(format: .heic, quality: 0.8)
            )
            heicBytes = out.count
            PerfMeasure.blackHole(heicBytes)
        }

        // 4) CaptureCore Shrink.image on 4K PNG
        let srcURL = dir.appending(path: "src-4k.png")
        try png4K.write(to: srcURL)
        _ = try PerfMeasure.sync(
            id: "images.shrink.4k_medium",
            suite: "images",
            warmup: 1,
            iterations: PerfConfig.scale.scaled(8, min: 3),
            bytesPerOp: png4K.count
        ) {
            let dst = dir.appending(path: "shrunk-\(UUID().uuidString).png")
            try Shrink.image(srcURL, to: dst, preset: .medium)
            try? FileManager.default.removeItem(at: dst)
        }

        // 5) Vision OCR (.fast and .accurate) on rendered 1080p text screenshot
        var fastChars = 0
        _ = try await PerfMeasure.async(
            id: "images.ocr.vision_fast_1080p",
            suite: "images",
            warmup: 1,
            iterations: PerfConfig.scale.scaled(8, min: 3),
            bytesPerOp: png1080.count
        ) {
            let text = try await TextRecognizer.text(in: png1080, level: .fast)
            fastChars = text.count
            PerfMeasure.blackHole(fastChars)
        }

        var accurateChars = 0
        _ = try await PerfMeasure.async(
            id: "images.ocr.vision_accurate_1080p",
            suite: "images",
            warmup: 1,
            iterations: PerfConfig.scale.scaled(5, min: 2),
            bytesPerOp: png1080.count
        ) {
            let text = try await TextRecognizer.text(in: png1080, level: .accurate)
            accurateChars = text.count
            PerfMeasure.blackHole(accurateChars)
        }
    }

    @MainActor
    @Test(.enabled(if: PerfConfig.suiteEnabled("capture")))
    func metalExposureShaderAndVideoShrinkPerf() throws {
        // 1) Metal ExposureShader compilation + offscreen GPU render pass timing
        var shader: ExposureShader?
        _ = PerfMeasure.sync(
            id: "capture.metal.exposure_compile",
            suite: "capture",
            warmup: 0,
            iterations: 1
        ) {
            shader = ExposureShader.shared
            PerfMeasure.blackHole(shader != nil)
        }

        if let shader {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: ExposureShader.pixelFormat,
                width: 600,
                height: 76,
                mipmapped: false
            )
            desc.usage = [.renderTarget]
            desc.storageMode = .private
            if let texture = shader.device.makeTexture(descriptor: desc) {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = texture
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

                let history = (0..<ExposureShader.samples).map { Float($0 % 20) / 20.0 }
                var tick: Float = 0
                _ = PerfMeasure.sync(
                    id: "capture.metal.exposure_frame_gpu",
                    suite: "capture",
                    warmup: 10,
                    iterations: PerfConfig.scale.scaled(120, min: 40),
                    meta: ["pixels": "600x76"]
                ) {
                    tick += 1
                    let frame = ExposureShader.Frame(
                        size: SIMD2<Float>(300, 38),
                        scale: 2.0,
                        seam: 2.0,
                        corner: 12.0,
                        count: tick,
                        frac: 0.5,
                        time: tick / 60.0,
                        presence: 1.0
                    )
                    if let cb = shader.draw(frame, history: history, pass: pass) {
                        cb.waitUntilCompleted()
                    }
                }
            }
        }

        // 2) Video shrink (if ffmpeg is installed)
        if let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) {
            let dir = try PerfFixtures.tempDirectory(prefix: "video")
            defer { try? FileManager.default.removeItem(at: dir) }
            let src = dir.appending(path: "sample-1080p60.mov")
            let gen = Process()
            gen.executableURL = URL(fileURLWithPath: ffmpeg)
            gen.arguments = [
                "-y", "-hide_banner", "-loglevel", "error",
                "-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=60:duration=4",
                "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
                src.path,
            ]
            try gen.run()
            gen.waitUntilExit()
            if gen.terminationStatus == 0 {
                let srcSize = (try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                var outSize = 0
                _ = try PerfMeasure.sync(
                    id: "capture.video_shrink.1080p60_4s",
                    suite: "capture",
                    warmup: 0,
                    iterations: PerfConfig.scale.scaled(2, min: 1),
                    bytesPerOp: srcSize,
                    meta: ["srcKB": "\(srcSize / 1024)"]
                ) {
                    let dst = dir.appending(path: "out-\(UUID().uuidString).mp4")
                    try Shrink.video(src, to: dst, preset: .medium, ffmpegPath: ffmpeg)
                    outSize = (try? dst.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    try? FileManager.default.removeItem(at: dst)
                }
                PerfMeasure.blackHole(outSize)
            }
        }
    }
}
