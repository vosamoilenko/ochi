import Foundation
import XCTest
@testable import CaptureCore

final class FoldersTests: XCTestCase {
    func testResolveDirectoryHandlesEmptyAndTilde() {
        XCTAssertNil(Folders.resolveDirectory(nil))
        XCTAssertNil(Folders.resolveDirectory(""))
        XCTAssertNil(Folders.resolveDirectory("   \n "))

        let resolved = Folders.resolveDirectory("~/Movies/Captures")
        XCTAssertEqual(resolved?.path, NSHomeDirectory() + "/Movies/Captures")
    }

    func testUniqueURLAvoidsOverwritingExistingFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("capture-folders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let base = dir.appendingPathComponent("Capture 2026-12-12 at 10.00.00.mp4")
        XCTAssertEqual(Folders.uniqueURL(for: base), base)

        FileManager.default.createFile(atPath: base.path, contents: Data("1".utf8))
        let second = Folders.uniqueURL(for: base)
        XCTAssertEqual(second.lastPathComponent, "Capture 2026-12-12 at 10.00.00 2.mp4")

        FileManager.default.createFile(atPath: second.path, contents: Data("2".utf8))
        let third = Folders.uniqueURL(for: base)
        XCTAssertEqual(third.lastPathComponent, "Capture 2026-12-12 at 10.00.00 3.mp4")
    }

    func testEnsureDirectoryCreatesNestedPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("capture-nested-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("a/b/c", isDirectory: true)
        try Folders.ensureDirectory(nested)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }

    func testTimestampUsesPOSIXFormat() {
        let date = Date(timeIntervalSince1970: 1_765_555_200)
        let ts = Folders.timestamp(for: date)
        XCTAssertTrue(ts.contains(" at "))
        XCTAssertEqual(ts.count, 22)
    }

    func testRecordingsDefaultToMoviesAndFollowTheChosenFolder() {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: CaptureKey.folder)
        defer { defaults.set(saved, forKey: CaptureKey.folder) }

        defaults.removeObject(forKey: CaptureKey.folder)
        XCTAssertEqual(Folders.recordings.path, NSHomeDirectory() + "/Movies")
        XCTAssertEqual(Folders.output, Folders.apple)

        defaults.set("~/Captures", forKey: CaptureKey.folder)
        XCTAssertEqual(Folders.recordings.path, NSHomeDirectory() + "/Captures")
        XCTAssertEqual(Folders.output, Folders.recordings)
    }
}
