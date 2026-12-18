import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import CaptureCore

final class ShrinkTests: XCTestCase {
    private var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("capture-shrink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    func testOutputURLAndFormatting() {
        let dir = URL(fileURLWithPath: "/tmp/out")
        XCTAssertEqual(Shrink.outputURL(for: URL(fileURLWithPath: "/a/Screen Recording 1.mov"), in: dir).path, "/tmp/out/Screen Recording 1.mp4")
        XCTAssertEqual(Shrink.outputURL(for: URL(fileURLWithPath: "/a/Screen Recording 1.MOV"), in: dir).path, "/tmp/out/Screen Recording 1.mp4")
        XCTAssertEqual(Shrink.outputURL(for: URL(fileURLWithPath: "/a/Screenshot 1.png"), in: dir).path, "/tmp/out/Screenshot 1.png")
        XCTAssertEqual(Shrink.outputURL(for: URL(fileURLWithPath: "/a/Photo.JPG"), in: dir).path, "/tmp/out/Photo.JPG")

        XCTAssertEqual(Shrink.formatBytes(512), "512 B")
        XCTAssertEqual(Shrink.formatBytes(153_600), "150 KB")
        XCTAssertEqual(Shrink.formatBytes(17_616_076), "16.8 MB")
    }

    func testProcessedExtendedAttributeRoundTrip() throws {
        let file = tmpDir.appendingPathComponent("sample.png")
        try Data("hello".utf8).write(to: file)
        XCTAssertFalse(Shrink.isProcessed(file))
        Shrink.markProcessed(file, tag: "medium")
        XCTAssertTrue(Shrink.isProcessed(file))
    }

    func testImageDownscalesAndWrites72DPI() throws {
        let src = tmpDir.appendingPathComponent("large.png")
        let dst = tmpDir.appendingPathComponent("nested/out.png")
        try TestMedia.writePNG(width: 3456, height: 2234, dpi: 144, to: src)

        try Shrink.file(src, to: dst, preset: .medium)

        let size = try XCTUnwrap(Shrink.imagePixelSize(dst))
        XCTAssertEqual(Int(size.width), 1920)
        XCTAssertEqual(Int(size.height), 1241)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(dst as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let dpiW = try XCTUnwrap(props[kCGImagePropertyDPIWidth] as? Double)
        let dpiH = try XCTUnwrap(props[kCGImagePropertyDPIHeight] as? Double)
        XCTAssertEqual(dpiW, 72, accuracy: 1.0)
        XCTAssertEqual(dpiH, 72, accuracy: 1.0)
    }

    func testSmallOddImageIsNotUpscaledOrCropped() throws {
        let src = tmpDir.appendingPathComponent("small.png")
        let dst = tmpDir.appendingPathComponent("small-out.png")
        try TestMedia.writePNG(width: 801, height: 601, dpi: 144, to: src)

        try Shrink.image(src, to: dst, preset: .medium)

        let size = try XCTUnwrap(Shrink.imagePixelSize(dst))
        XCTAssertEqual(Int(size.width), 801)
        XCTAssertEqual(Int(size.height), 601)
    }

    func testUnsupportedAndCorruptFilesThrowCleanly() throws {
        let txt = tmpDir.appendingPathComponent("notes.txt")
        try Data("not media".utf8).write(to: txt)
        XCTAssertThrowsError(try Shrink.file(txt, to: tmpDir.appendingPathComponent("out.txt"), preset: .medium)) { error in
            guard case ShrinkError.unsupportedType = error else {
                return XCTFail("Expected unsupportedType, got \(error)")
            }
        }

        let badPNG = tmpDir.appendingPathComponent("broken.png")
        try Data("corrupt bytes".utf8).write(to: badPNG)
        let badOut = tmpDir.appendingPathComponent("broken-out.png")
        XCTAssertThrowsError(try Shrink.image(badPNG, to: badOut, preset: .medium))
        XCTAssertFalse(FileManager.default.fileExists(atPath: badOut.path))
    }

    func testVideoShrinkingWithAudioAndOddDimensions() async throws {
        let ffmpeg = try XCTUnwrap(Shrink.findFFmpeg(), "ffmpeg must be installed to run video tests")

        // Case 1: High-res 60fps MOV with audio -> Medium preset (1920x1080, 30 fps)
        let srcWithAudio = tmpDir.appendingPathComponent("recording.mov")
        let dstWithAudio = tmpDir.appendingPathComponent("recording.mp4")
        try TestMedia.writeMOV(ffmpeg: ffmpeg, width: 2560, height: 1440, fps: 60, duration: 2, withAudio: true, to: srcWithAudio)

        try Shrink.file(srcWithAudio, to: dstWithAudio, preset: .medium)
        XCTAssertTrue(Shrink.isVideoReadable(dstWithAudio))
        XCTAssertLessThan(Shrink.fileSize(dstWithAudio), Shrink.fileSize(srcWithAudio))

        let asset1 = AVURLAsset(url: dstWithAudio)
        let tracks1 = try await asset1.load(.tracks)
        let video1 = try XCTUnwrap(tracks1.first { $0.mediaType == .video })
        let audio1 = tracks1.first { $0.mediaType == .audio }
        let natural1 = try await video1.load(.naturalSize)
        let fps1 = try await video1.load(.nominalFrameRate)
        XCTAssertEqual(Int(natural1.width), 1920)
        XCTAssertEqual(Int(natural1.height), 1080)
        XCTAssertEqual(Double(fps1), 30.0, accuracy: 0.5)
        XCTAssertNotNil(audio1)

        // Case 2: Odd dimensions without audio -> Small preset (even <= 1280, 30 fps)
        let srcNoAudio = tmpDir.appendingPathComponent("odd.mov")
        let dstNoAudio = tmpDir.appendingPathComponent("odd.mp4")
        try TestMedia.writeMOV(ffmpeg: ffmpeg, width: 1922, height: 1082, fps: 60, duration: 1, withAudio: false, to: srcNoAudio)

        try Shrink.video(srcNoAudio, to: dstNoAudio, preset: .small)
        let asset2 = AVURLAsset(url: dstNoAudio)
        let tracks2 = try await asset2.load(.tracks)
        let video2 = try XCTUnwrap(tracks2.first { $0.mediaType == .video })
        let natural2 = try await video2.load(.naturalSize)
        XCTAssertLessThanOrEqual(Int(natural2.width), 1280)
        XCTAssertEqual(Int(natural2.width) % 2, 0)
        XCTAssertEqual(Int(natural2.height) % 2, 0)
    }

    func testVideoErrorsAndCleanup() throws {
        let src = tmpDir.appendingPathComponent("corrupt.mov")
        try Data("not a valid mov".utf8).write(to: src)
        let dst = tmpDir.appendingPathComponent("corrupt.mp4")

        XCTAssertThrowsError(try Shrink.video(src, to: dst, preset: .medium, ffmpegPath: "/nonexistent/ffmpeg")) { error in
            guard case ShrinkError.ffmpegFailed = error else {
                // Missing executable path throws POSIX error from Process.run or ffmpegNotFound if lookup fails.
                return
            }
        }

        XCTAssertNil(Shrink.findFFmpeg(searchPaths: ["/nonexistent/ffmpeg"]))

        if Shrink.findFFmpeg() != nil {
            XCTAssertThrowsError(try Shrink.video(src, to: dst, preset: .medium)) { error in
                guard case ShrinkError.ffmpegFailed = error else {
                    return XCTFail("Expected ffmpegFailed, got \(error)")
                }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path), "Partial output should be removed on failure")
        }
    }
}

enum TestMedia {
    static func writePNG(width: Int, height: Int, dpi: Int, to url: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ShrinkError.unreadable(url)
        }
        // Paint a colorful gradient so PNG compression has realistic pixel content.
        ctx.setFillColor(CGColor(red: 0.15, green: 0.25, blue: 0.45, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: width / 6, y: height / 6, width: width / 2, height: height / 2))

        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { throw ShrinkError.unreadable(url) }

        CGImageDestinationAddImage(dest, image, [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ShrinkError.unreadable(url)
        }
    }

    static func writeMOV(
        ffmpeg: String,
        width: Int,
        height: Int,
        fps: Int,
        duration: Int,
        withAudio: Bool,
        to url: URL
    ) throws {
        var args = [
            "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=\(width)x\(height):rate=\(fps):duration=\(duration)",
        ]
        if withAudio {
            args += ["-f", "lavfi", "-i", "sine=frequency=440:duration=\(duration)"]
        }
        args += ["-c:v", "libx264", "-preset", "ultrafast", "-b:v", "12M", "-pix_fmt", "yuv420p"]
        if withAudio {
            args += ["-c:a", "aac", "-b:a", "128k"]
        }
        args.append(url.path)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        let err = Pipe()
        p.standardError = err
        try p.run()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw ShrinkError.ffmpegFailed(String(decoding: errData, as: UTF8.self))
        }
    }
}
