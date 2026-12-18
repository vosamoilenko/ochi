import XCTest

@testable import CaptureCore

final class OutputTests: XCTestCase {
    func testRecoverableMoveAndRestore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Folders.ensureDirectory(dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("recording.mp4")
        try Data([42]).write(to: file)
        XCTAssertThrowsError(try Output.publish(file, to: file.appendingPathComponent("bad"), tag: "test"))
        let copy = try Output.publish(file, to: file, tag: "restore", copy: true)
        XCTAssertNotEqual(file, copy)
        XCTAssertTrue(Shrink.isProcessed(copy))
        XCTAssertEqual(try Data(contentsOf: file), Data([42]))
    }

    func testSizeCeiling() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Folders.ensureDirectory(dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.png")
        try TestMedia.writePNG(width: 3000, height: 1900, dpi: 144, to: source)
        let bytes = Shrink.fileSize(source)
        let file = try await Output.fit(source, bytes: bytes / 2, into: dir, preset: .medium)
        XCTAssertLessThanOrEqual(Shrink.fileSize(file), bytes / 2)
        XCTAssertEqual(Shrink.fileSize(source), bytes)
    }
}
