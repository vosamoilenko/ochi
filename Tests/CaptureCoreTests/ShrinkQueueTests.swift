import Foundation
import XCTest
@testable import CaptureCore

final class ShrinkQueueTests: XCTestCase {
    private var workDir: URL!
    private var trashDir: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("capture-queue-\(UUID().uuidString)")
        workDir = base.appendingPathComponent("files", isDirectory: true)
        trashDir = base.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let base = workDir?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
        }
    }

    func testShrunkSiblingURLAndSavingsSummary() throws {
        let mov = workDir.appendingPathComponent("demo.mov")
        let first = Shrink.shrunkSiblingURL(for: mov)
        XCTAssertEqual(first.lastPathComponent, "demo (shrunk).mp4")

        try Data("x".utf8).write(to: first)
        let second = Shrink.shrunkSiblingURL(for: mov)
        XCTAssertEqual(second.lastPathComponent, "demo (shrunk) 2.mp4")

        let mkv = workDir.appendingPathComponent("clip.mkv")
        XCTAssertEqual(Shrink.shrunkSiblingURL(for: mkv).lastPathComponent, "clip (shrunk).mp4")

        let png = workDir.appendingPathComponent("shot.png")
        XCTAssertEqual(Shrink.shrunkSiblingURL(for: png).lastPathComponent, "shot (shrunk).png")

        XCTAssertEqual(Shrink.savingsSummary(before: 10_485_760, after: 1_048_576), "10.0 MB -> 1.0 MB (-90%)")
    }

    func testNonDestructiveBatchKeepsOriginalsAndHandlesEdgeCases() throws {
        let ffmpeg = try XCTUnwrap(Shrink.findFFmpeg(), "ffmpeg required")

        let mov = workDir.appendingPathComponent("talk.mov")
        try TestMedia.writeMOV(ffmpeg: ffmpeg, width: 2560, height: 1440, fps: 60, duration: 1, withAudio: false, to: mov)

        let png = workDir.appendingPathComponent("slide.png")
        try TestMedia.writePNG(width: 3000, height: 2000, dpi: 144, to: png)

        let folder = workDir.appendingPathComponent("subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let txt = workDir.appendingPathComponent("readme.txt")
        try Data("hello".utf8).write(to: txt)

        let missing = workDir.appendingPathComponent("ghost.mov")

        let lock = NSLock()
        var results: [ShrinkJobResult] = []
        var activeCounts: [Int] = []

        let queue = ShrinkQueue(
            presetProvider: { .small },
            replaceOriginalProvider: { false },
            onActiveCountChange: { count in
                lock.lock()
                activeCounts.append(count)
                lock.unlock()
            },
            onComplete: { result in
                lock.lock()
                results.append(result)
                lock.unlock()
            }
        )

        queue.enqueue([mov, png, folder, txt, missing])
        queue.waitUntilFinished()

        XCTAssertEqual(results.count, 5)
        XCTAssertEqual(queue.activeCount, 0)
        XCTAssertTrue(activeCounts.contains(where: { $0 > 0 }))
        XCTAssertEqual(activeCounts.last, 0)

        let movOut = workDir.appendingPathComponent("talk (shrunk).mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: mov.path), "Original video must stay untouched")
        XCTAssertTrue(FileManager.default.fileExists(atPath: movOut.path))
        XCTAssertTrue(Shrink.isProcessed(movOut))
        XCTAssertLessThan(Shrink.fileSize(movOut), Shrink.fileSize(mov))

        let pngOut = workDir.appendingPathComponent("slide (shrunk).png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: png.path), "Original image must stay untouched")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pngOut.path))
        XCTAssertEqual(Int(Shrink.imagePixelSize(pngOut)?.width ?? 0), 1280)
        XCTAssertTrue(Shrink.isProcessed(pngOut))

        let folderRes = try XCTUnwrap(results.first { $0.source.lastPathComponent == "subfolder" })
        XCTAssertTrue(folderRes.skipped && !folderRes.isError)

        let txtRes = try XCTUnwrap(results.first { $0.source.lastPathComponent == "readme.txt" })
        XCTAssertTrue(txtRes.isError)

        let missingRes = try XCTUnwrap(results.first { $0.source.lastPathComponent == "ghost.mov" })
        XCTAssertTrue(missingRes.isError)
    }

    func testReplaceOriginalModeMovesOriginalToTrashSafely() throws {
        let ffmpeg = try XCTUnwrap(Shrink.findFFmpeg(), "ffmpeg required")

        let mov = workDir.appendingPathComponent("capture.mov")
        try TestMedia.writeMOV(ffmpeg: ffmpeg, width: 1920, height: 1080, fps: 60, duration: 1, withAudio: false, to: mov)

        let lock = NSLock()
        var results: [ShrinkJobResult] = []
        let trashDir = self.trashDir!

        let queue = ShrinkQueue(
            presetProvider: { .small },
            replaceOriginalProvider: { true },
            removeOriginal: { url in
                try FileManager.default.moveItem(at: url, to: trashDir.appendingPathComponent(url.lastPathComponent))
            },
            onComplete: { result in
                lock.lock()
                results.append(result)
                lock.unlock()
            }
        )

        queue.enqueue([mov])
        queue.waitUntilFinished()

        let result = try XCTUnwrap(results.first)
        XCTAssertFalse(result.isError)
        let mp4 = workDir.appendingPathComponent("capture.mp4")
        XCTAssertEqual(result.output?.standardizedFileURL, mp4.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mp4.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mov.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashDir.appendingPathComponent("capture.mov").path))
    }
}
