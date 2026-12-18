import AppKit
import Foundation
import Testing

@testable import Ochi

/// Not `Mode.pasteAsFile` itself: it would post a real ⌘V and restore the clipboard before the test
/// could read it.
@Suite struct PasteAsFileTests {
    private static let asFileNoPaste = PasteService.Mode(
        plainOnly: false,
        autoPaste: false,
        restoresPasteboard: false,
        asFile: true
    )

    /// Never `.general`: these run alongside a real clipboard.
    private func scratchPasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("NotchClipboardTests.asfile.\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    /// Never the real `ClipFile.directory`: other suites write there at the same time.
    private func scratchFileDirectory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-asfile-out-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @MainActor
    private func service(
        blobs: BlobStore?,
        pasteboard: NSPasteboard,
        fileDirectory: URL? = nil
    ) -> PasteService {
        PasteService(
            blobs: blobs,
            pasteboard: pasteboard,
            fileDirectory: fileDirectory ?? scratchFileDirectory(),
            markOwnWrite: { _ in }
        )
    }

    private static func removeScratch(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    private func pastedURLs(_ pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
    }

    private func clip(_ kind: ClipKind, text: String? = nil, language: String? = nil) -> Clip {
        Clip(
            id: UUID(),
            kind: kind,
            createdAt: Date(timeIntervalSince1970: 10),
            isFavorite: false,
            sourceBundleID: "com.apple.TextEdit",
            text: text,
            codeLanguage: language
        )
    }

    @MainActor
    private func withBlobs(_ body: (BlobStore, String, Data) async throws -> Void) async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-asfile-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let blobs = try BlobStore(root: root)
        let png = try #require(TestImage.png())
        try await body(blobs, try await blobs.store(imageData: png, type: "public.png"), png)
    }

    // MARK: - The image case, which is the one the chord was asked for

    @MainActor
    @Test func anImageBecomesAPNGOfTheImage() async throws {
        try await withBlobs { blobs, blob, png in
            let pasteboard = self.scratchPasteboard()
            var clip = self.clip(.image)
            clip.blobFilename = blob
            clip.imageText = "words in the screenshot"

            let outcome = await self.service(blobs: blobs, pasteboard: pasteboard)
                .deliver(clip, mode: Self.asFileNoPaste, to: nil)

            let urls = self.pastedURLs(pasteboard)
            defer { Self.removeScratch(urls) }

            #expect(outcome == .copied)
            #expect(urls.count == 1)
            let url = try #require(urls.first)
            #expect(url.pathExtension == "png")
            #expect(try Data(contentsOf: url) == png)
            #expect(pasteboard.data(forType: .png) == nil)
            #expect(pasteboard.string(forType: .string) != "words in the screenshot")
        }
    }

    // MARK: - The string kinds

    @MainActor
    @Test func textBecomesATxtOfTheText() async throws {
        let pasteboard = scratchPasteboard()
        let outcome = await service(blobs: nil, pasteboard: pasteboard)
            .deliver(clip(.text, text: "just some text"), mode: Self.asFileNoPaste, to: nil)

        let urls = pastedURLs(pasteboard)
        defer { Self.removeScratch(urls) }

        #expect(outcome == .copied)
        let url = try #require(urls.first)
        #expect(url.pathExtension == "txt")
        #expect(try String(contentsOf: url, encoding: .utf8) == "just some text")
    }

    @MainActor
    @Test func codeKeepsItsLanguagesExtension() async throws {
        let pasteboard = scratchPasteboard()
        let source = "struct Clip { let id: UUID }"
        let outcome = await service(blobs: nil, pasteboard: pasteboard)
            .deliver(clip(.code, text: source, language: "swift"), mode: Self.asFileNoPaste, to: nil)

        let urls = pastedURLs(pasteboard)
        defer { Self.removeScratch(urls) }

        #expect(outcome == .copied)
        let url = try #require(urls.first)
        #expect(url.pathExtension == "swift")
        #expect(try String(contentsOf: url, encoding: .utf8) == source)
    }

    // MARK: - The kind that is already a file

    @MainActor
    @Test func aFileClipPastesItsOwnFilesAndWritesNothingNew() async throws {
        let original = FileManager.default.temporaryDirectory
            .appending(path: "notch-asfile-original-\(UUID().uuidString).md")
        try Data("# already a file".utf8).write(to: original)
        defer { try? FileManager.default.removeItem(at: original) }

        // This suite's own directory: `ClipFile.directory` is shared, so another suite's paste
        // would change the count.
        let output = scratchFileDirectory()
        defer { try? FileManager.default.removeItem(at: output) }

        let pasteboard = scratchPasteboard()
        var clip = self.clip(.file)
        clip.filePaths = [original.path]
        clip.fileName = original.lastPathComponent

        let outcome = await service(blobs: nil, pasteboard: pasteboard, fileDirectory: output)
            .deliver(clip, mode: Self.asFileNoPaste, to: nil)

        #expect(outcome == .copied)
        #expect(pastedURLs(pasteboard).map(\.path) == [original.path])

        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    // MARK: - Nothing left to write

    @MainActor
    @Test func aClipWithNoContentIsUnavailableAndWritesNoFile() async {
        let pasteboard = scratchPasteboard()
        var clip = self.clip(.image)
        clip.blobFilename = nil
        clip.imageText = ""

        let outcome = await service(blobs: nil, pasteboard: pasteboard)
            .deliver(clip, mode: Self.asFileNoPaste, to: nil)

        #expect(outcome == .unavailable)
        #expect(pastedURLs(pasteboard).isEmpty)
    }

    @MainActor
    @Test func aMissingFileIsUnavailable() async {
        let pasteboard = scratchPasteboard()
        var clip = self.clip(.file)
        clip.filePaths = ["/tmp/notch-asfile-does-not-exist-\(UUID().uuidString)"]

        let outcome = await service(blobs: nil, pasteboard: pasteboard)
            .deliver(clip, mode: Self.asFileNoPaste, to: nil)

        #expect(outcome == .unavailable)
        #expect(pastedURLs(pasteboard).isEmpty)
    }

    // MARK: - The mode itself

    @Test func theChordsModeIsRichAndDeliveredAndNonDestructive() {
        let mode = PasteService.Mode.pasteAsFile
        #expect(mode.asFile)
        #expect(mode.plainOnly == false)
        #expect(mode.autoPaste)
        #expect(mode.restoresPasteboard)
    }

    @Test func noOtherModeWritesAFile() {
        #expect(PasteService.Mode.auto.asFile == false)
        #expect(PasteService.Mode.plainCopyOnly.asFile == false)
        #expect(PasteService.Mode.plainPaste.asFile == false)
    }

    @MainActor
    @Test func aVaultedClipIsRefusedAndWritesNoFile() async {
        let pasteboard = scratchPasteboard()
        let directory = scratchFileDirectory()
        var clip = self.clip(.text, text: "••••••")
        clip.isVaulted = true

        let outcome = await service(blobs: nil, pasteboard: pasteboard, fileDirectory: directory)
            .deliver(clip, mode: Self.asFileNoPaste, to: nil)

        #expect(outcome == .unavailable)
        #expect(pasteboard.types?.isEmpty ?? true)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @MainActor
    @Test func theFileAndItsDirectoryAreOwnerOnly() async throws {
        let pasteboard = scratchPasteboard()
        _ = await service(blobs: nil, pasteboard: pasteboard)
            .deliver(clip(.text, text: "private"), mode: Self.asFileNoPaste, to: nil)

        let urls = pastedURLs(pasteboard)
        defer { Self.removeScratch(urls) }
        let url = try #require(urls.first)
        let manager = FileManager.default
        let file = try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        let directory = try manager.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int
        #expect(file == 0o600)
        #expect(directory == 0o700)
    }

    /// Driven without the ⌘V so nothing is restored, and the board holds exactly what the transfer
    /// produced.
    @MainActor
    @Test func aRestoringWriteLandsOnTheBoardWhole() async throws {
        let pasteboard = scratchPasteboard()
        var marked: [Int] = []
        let service = PasteService(
            blobs: nil,
            pasteboard: pasteboard,
            fileDirectory: scratchFileDirectory(),
            markOwnWrite: { marked.append($0) }
        )
        let staged = PasteService.Mode(plainOnly: false, autoPaste: false, restoresPasteboard: true)

        let text = await service.deliver(clip(.text, text: "staged"), mode: staged, to: nil)
        #expect(text == .copied)
        #expect(pasteboard.string(forType: .string) == "staged")
        #expect(marked == [pasteboard.changeCount])

        var asFile = staged
        asFile.asFile = true
        let file = await service.deliver(clip(.text, text: "staged file"), mode: asFile, to: nil)
        let urls = pastedURLs(pasteboard)
        defer { Self.removeScratch(urls) }
        #expect(file == .copied)
        let url = try #require(urls.first)
        #expect(try String(contentsOf: url, encoding: .utf8) == "staged file")
    }
}
