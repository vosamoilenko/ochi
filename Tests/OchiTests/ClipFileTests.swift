import Foundation
import Testing

@testable import Ochi

@Suite struct ClipFileTests {
    private let fixed = Date(timeIntervalSince1970: 1_785_940_327)

    // MARK: - Naming

    @Test func theNameIsTheMacOSScreenshotConvention() {
        let name = ClipFile.name(at: fixed, extension: "png")
        #expect(name.hasPrefix("Clipboard 2026-08-0"))
        #expect(name.contains(" at "))
        #expect(name.hasSuffix(".png"))
        #expect(!name.contains("/"))
        #expect(!name.contains(":"))
    }

    @Test func acollidingNameCountsUp() {
        let first = ClipFile.name(at: fixed, extension: "png")
        let second = ClipFile.uniqueName(at: fixed, extension: "png") { $0 == first }
        #expect(second == first.replacingOccurrences(of: ".png", with: " (2).png"))
    }

    @Test func aFreeNameIsNotSuffixed() {
        let name = ClipFile.uniqueName(at: fixed, extension: "txt") { _ in false }
        #expect(name == ClipFile.name(at: fixed, extension: "txt"))
    }

    @Test func theSuffixKeepsCountingWhileNamesAreTaken() {
        var taken = Set([
            ClipFile.name(at: fixed, extension: "png"),
        ])
        let stem = ClipFile.name(at: fixed, extension: "png")
            .replacingOccurrences(of: ".png", with: "")
        taken.insert("\(stem) (2).png")
        let third = ClipFile.uniqueName(at: fixed, extension: "png") { taken.contains($0) }
        #expect(third == "\(stem) (3).png")
    }

    // MARK: - Extensions

    @Test func imageExtensionsComeFromThePasteboardType() {
        #expect(ClipFile.fileExtension(forPasteboardType: "public.png") == "png")
        #expect(ClipFile.fileExtension(forPasteboardType: "public.tiff") == "tiff")
        #expect(ClipFile.fileExtension(forPasteboardType: "public.jpeg") == "jpg")
        #expect(ClipFile.fileExtension(forPasteboardType: "public.heic") == "heic")
        #expect(ClipFile.fileExtension(forPasteboardType: "com.acme.unknown") == "bin")
    }

    @Test func codeExtensionsComeFromTheDetectedLanguage() {
        #expect(ClipFile.fileExtension(forCodeLanguage: "swift") == "swift")
        #expect(ClipFile.fileExtension(forCodeLanguage: "javascript") == "js")
        #expect(ClipFile.fileExtension(forCodeLanguage: "python") == "py")
        #expect(ClipFile.fileExtension(forCodeLanguage: "objectivec") == "m")
    }

    @Test func anUnmappedLanguageFallsBackToText() {
        #expect(ClipFile.fileExtension(forCodeLanguage: "brainfuck") == "txt")
        #expect(ClipFile.fileExtension(forCodeLanguage: nil) == "txt")
    }

    // MARK: - Writing

    @Test func writingProducesTheExactBytesUnderTheTempDirectory() throws {
        let data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let url = try #require(ClipFile.write(data, extension: "png", at: fixed))
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(try Data(contentsOf: url) == data)
        #expect(url.pathExtension == "png")
        #expect(url.deletingLastPathComponent().lastPathComponent == "Ochi")
        #expect(url.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }

    @Test func twoWritesAtTheSameInstantAreTwoFiles() throws {
        let first = try #require(ClipFile.write(Data("one".utf8), extension: "txt", at: fixed))
        let second = try #require(ClipFile.write(Data("two".utf8), extension: "txt", at: fixed))
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        #expect(first != second)
        #expect(try String(contentsOf: first, encoding: .utf8) == "one")
        #expect(try String(contentsOf: second, encoding: .utf8) == "two")
    }
}
