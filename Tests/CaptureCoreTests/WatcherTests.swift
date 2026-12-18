import Foundation
import XCTest
@testable import CaptureCore

final class WatcherTests: XCTestCase {
    private var watchDir: URL!
    private var trashDir: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("capture-watcher-\(UUID().uuidString)")
        watchDir = base.appendingPathComponent("watch", isDirectory: true)
        trashDir = base.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let base = watchDir?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private func makeWatcher(
        preset: Preset = .medium,
        onEvent: @escaping (String) -> Void
    ) -> Watcher {
        let trashDir = self.trashDir!
        return Watcher(
            folderProvider: { self.watchDir },
            presetProvider: { preset },
            prefixesProvider: { ["Screenshot ", "Screen Recording "] },
            removeOriginal: { url in
                let dst = Folders.uniqueURL(for: trashDir.appendingPathComponent(url.lastPathComponent))
                try FileManager.default.moveItem(at: url, to: dst)
            },
            pollInterval: 0.05,
            imageStableChecks: 2,
            videoStableChecks: 2,
            maxWaitSeconds: 10,
            onEvent: onEvent
        )
    }

    func testIgnoresPreExistingUnrelatedAndHiddenFilesThenShrinksNewScreenshot() throws {
        // Pre-existing screenshot must never be touched.
        let existing = watchDir.appendingPathComponent("Screenshot 2026-01-01 at 00.00.00.png")
        try TestMedia.writePNG(width: 2400, height: 1600, dpi: 144, to: existing)

        let shrunkExpectation = expectation(description: "New screenshot shrunk")
        let lock = NSLock()
        var events: [String] = []

        let watcher = makeWatcher { event in
            lock.lock()
            events.append(event)
            lock.unlock()
            if event.contains("Screenshot 2026-12-12 at 10.00.00.png:") {
                shrunkExpectation.fulfill()
            }
        }
        XCTAssertTrue(watcher.start())
        defer { watcher.stop() }

        // Unrelated file & hidden dotfile (simulating macOS floating thumbnail state) must be ignored.
        let unrelated = watchDir.appendingPathComponent("notes.png")
        try TestMedia.writePNG(width: 2400, height: 1600, dpi: 144, to: unrelated)

        let hidden = watchDir.appendingPathComponent(".Screenshot 2026-12-12 at 10.00.00.png")
        try TestMedia.writePNG(width: 3000, height: 2000, dpi: 144, to: hidden)
        Thread.sleep(forTimeInterval: 0.25)
        XCTAssertTrue(FileManager.default.fileExists(atPath: hidden.path), "Hidden dotfile should not be processed")

        // Rename hidden -> visible (exact flow when macOS dismisses the floating screenshot thumbnail).
        let visible = watchDir.appendingPathComponent("Screenshot 2026-12-12 at 10.00.00.png")
        try FileManager.default.moveItem(at: hidden, to: visible)

        wait(for: [shrunkExpectation], timeout: 5)

        // Verify visible screenshot was downscaled & tagged, original moved to trashDir.
        let newSize = try XCTUnwrap(Shrink.imagePixelSize(visible))
        XCTAssertEqual(Int(newSize.width), 1920)
        XCTAssertEqual(Int(newSize.height), 1280)
        XCTAssertTrue(Shrink.isProcessed(visible))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashDir.appendingPathComponent(visible.lastPathComponent).path))

        // Pre-existing and unrelated files remain untouched at original 2400px.
        XCTAssertEqual(Int(Shrink.imagePixelSize(existing)?.width ?? 0), 2400)
        XCTAssertEqual(Int(Shrink.imagePixelSize(unrelated)?.width ?? 0), 2400)
    }

    func testShrinksNewVideoAndAvoidsDestinationCollision() throws {
        let ffmpeg = try XCTUnwrap(Shrink.findFFmpeg(), "ffmpeg required")

        // Existing mp4 with the same stem simulates a filename collision.
        let collidingMP4 = watchDir.appendingPathComponent("Screen Recording 2026-12-12 at 11.00.00.mp4")
        try Data("existing-mp4-must-stay".utf8).write(to: collidingMP4)

        let shrunkExpectation = expectation(description: "Video shrunk without overwriting colliding mp4")
        let watcher = makeWatcher(preset: .small) { event in
            if event.contains("Screen Recording 2026-12-12 at 11.00.00 2.mp4:") {
                shrunkExpectation.fulfill()
            }
        }
        XCTAssertTrue(watcher.start())
        defer { watcher.stop() }

        let mov = watchDir.appendingPathComponent("Screen Recording 2026-12-12 at 11.00.00.mov")
        try TestMedia.writeMOV(ffmpeg: ffmpeg, width: 1920, height: 1080, fps: 60, duration: 1, withAudio: false, to: mov)

        wait(for: [shrunkExpectation], timeout: 10)

        let output = watchDir.appendingPathComponent("Screen Recording 2026-12-12 at 11.00.00 2.mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertTrue(Shrink.isProcessed(output))
        XCTAssertTrue(Shrink.isVideoReadable(output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mov.path), "Original .mov should be moved to trash")
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashDir.appendingPathComponent(mov.lastPathComponent).path))
        XCTAssertEqual(try String(contentsOf: collidingMP4, encoding: .utf8), "existing-mp4-must-stay")
    }

    func testDoesNotReShrinkAlreadyProcessedFileAfterRestart() throws {
        let watcher = makeWatcher { _ in }
        XCTAssertTrue(watcher.start())
        defer { watcher.stop() }

        let marked = watchDir.appendingPathComponent("Screenshot 2026-12-12 at 12.00.00.png")
        let tmp = watchDir.deletingLastPathComponent().appendingPathComponent("pre-marked.png")
        try TestMedia.writePNG(width: 2400, height: 1600, dpi: 144, to: tmp)
        Shrink.markProcessed(tmp, tag: "medium")
        try FileManager.default.moveItem(at: tmp, to: marked)

        Thread.sleep(forTimeInterval: 0.35)

        // Because the file already carries com.ochi.processed, it must not be re-shrunk.
        XCTAssertEqual(Int(Shrink.imagePixelSize(marked)?.width ?? 0), 2400)
        XCTAssertFalse(FileManager.default.fileExists(atPath: trashDir.appendingPathComponent(marked.lastPathComponent).path))
    }

    func testWaitsForIncompleteVideoUntilFinalized() throws {
        let ffmpeg = try XCTUnwrap(Shrink.findFFmpeg(), "ffmpeg required")

        let readyMov = watchDir.deletingLastPathComponent().appendingPathComponent("finalized.mov")
        try TestMedia.writeMOV(ffmpeg: ffmpeg, width: 1920, height: 1080, fps: 30, duration: 1, withAudio: false, to: readyMov)

        let done = expectation(description: "Video shrunk only after container finalized")
        let watcher = makeWatcher(preset: .small) { event in
            if event.contains("Screen Recording writing.mp4:") {
                done.fulfill()
            }
        }
        XCTAssertTrue(watcher.start())
        defer { watcher.stop() }

        // Write partial/unfinalized bytes (no moov atom) first; watcher must wait rather than failing early.
        let target = watchDir.appendingPathComponent("Screen Recording writing.mov")
        try Data(repeating: 0x42, count: 4096).write(to: target)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path), "Unfinalized recording must not be trashed early")

        // Now finalize the file with a valid MOV container.
        let validData = try Data(contentsOf: readyMov)
        try validData.write(to: target, options: .atomic)

        wait(for: [done], timeout: 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: watchDir.appendingPathComponent("Screen Recording writing.mp4").path))
    }

    func testCorruptImageFailsFastAndReportsError() throws {
        let errExp = expectation(description: "Corrupt image emits error event quickly")
        let watcher = makeWatcher { event in
            if event.contains("Screenshot broken.png:") && event.contains("Cannot read") {
                errExp.fulfill()
            }
        }
        XCTAssertTrue(watcher.start())
        defer { watcher.stop() }

        let broken = watchDir.appendingPathComponent("Screenshot broken.png")
        try Data("not a png".utf8).write(to: broken)

        wait(for: [errExp], timeout: 3)
    }

    func testDisappearingFileAbortsCleanly() throws {
        let watcher = makeWatcher { _ in }
        XCTAssertTrue(watcher.start())
        defer { watcher.stop() }

        let fleeting = watchDir.appendingPathComponent("Screenshot fleeting.png")
        try Data("partial".utf8).write(to: fleeting)
        Thread.sleep(forTimeInterval: 0.05)
        try FileManager.default.removeItem(at: fleeting)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertTrue(watcher.isRunning)
    }

    func testScreenshotIsNotBlockedByWaitingVideo() throws {
        let screenshotDone = expectation(description: "Screenshot finishes while video is still waiting")
        let watcher = makeWatcher { event in
            if event.contains("Screenshot fast.png:") {
                screenshotDone.fulfill()
            }
        }
        XCTAssertTrue(watcher.start())
        defer { watcher.stop() }

        // Start a video that never finalizes during this test (simulating a long screen recording).
        let recording = watchDir.appendingPathComponent("Screen Recording long.mov")
        try Data(repeating: 0x01, count: 2048).write(to: recording)
        Thread.sleep(forTimeInterval: 0.1)

        // Now drop a screenshot; it must finish promptly on a second worker without waiting for the video.
        let shot = watchDir.appendingPathComponent("Screenshot fast.png")
        try TestMedia.writePNG(width: 2400, height: 1600, dpi: 144, to: shot)

        wait(for: [screenshotDone], timeout: 3)
        XCTAssertEqual(Int(Shrink.imagePixelSize(shot)?.width ?? 0), 1920)
    }
}
