import AVFoundation
import XCTest

@testable import CaptureCore

final class MovieTests: XCTestCase {
    override func setUp() {
        Output.root = FileManager.default.temporaryDirectory.appendingPathComponent("capture-movie-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: Output.root)
    }

    func testPauseTrimAndPointer() async throws {
        guard let ffmpeg = Shrink.findFFmpeg() else { throw XCTSkip("ffmpeg required to generate test media") }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: source) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: ffmpeg)
        task.arguments = [
            "-loglevel", "error", "-f", "lavfi", "-i", "color=c=black:s=320x240:r=30:d=1", "-f", "lavfi", "-i",
            "sine=frequency=700:duration=1", "-c:v", "libx264", "-c:a", "aac", source.path,
        ]
        try task.run()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
        try Folders.ensureDirectory(Output.staging)
        let joined = try await Movie.join([source, source])
        defer { try? FileManager.default.removeItem(at: joined) }
        let asset = AVURLAsset(url: joined)
        let d = try await asset.load(.duration).seconds
        XCTAssertEqual(d, 2, accuracy: 0.08)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 1)
        let samples = [
            PointerSample(time: 0, point: .init(x: 0.25, y: 0.25)),
            PointerSample(time: 0.9, point: .init(x: 0.5, y: 0.5), click: true),
        ]
        var style = CursorAppearance()
        style.shape = .dot
        style.color = 5
        let comp = try await Movie.composition(asset, samples: samples, style: style)
        let clip = try await Movie.trim(joined, from: 0.5, to: 1.75, mute: true, composition: comp)
        defer { try? FileManager.default.removeItem(at: clip) }
        let trimmed = AVURLAsset(url: clip)
        let duration = try await trimmed.load(.duration).seconds
        XCTAssertEqual(duration, 1.25, accuracy: 0.05)
        let audioProbe = Process()
        audioProbe.executableURL = URL(fileURLWithPath: ffmpeg)
        audioProbe.arguments = [
            "-loglevel", "error", "-i", clip.path, "-vn", "-ac", "1", "-ar", "8000", "-f", "s16le", "-",
        ]
        let pipe = Pipe()
        audioProbe.standardOutput = pipe
        try audioProbe.run()
        let pcm = pipe.fileHandleForReading.readDataToEndOfFile()
        audioProbe.waitUntilExit()
        XCTAssertEqual(audioProbe.terminationStatus, 0)
        XCTAssertFalse(pcm.isEmpty)
        XCTAssertFalse(pcm.contains { $0 != 0 })
        let generator = AVAssetImageGenerator(asset: trimmed)
        generator.requestedTimeToleranceAfter = .zero
        generator.requestedTimeToleranceBefore = .zero
        let frame = try await generator.image(at: .init(seconds: 0.65, preferredTimescale: 600)).image
        let pixel = frame.cropping(to: CGRect(x: 160, y: 120, width: 1, height: 1))!
        var brightness: UInt8 = 0
        let context = CGContext(
            data: &brightness, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        context.draw(pixel, in: .init(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(brightness, 180)
    }
}
