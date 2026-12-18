import AppKit
import Foundation
import Testing

@testable import Ochi

/// `Mode.plainCopyOnly`, because `.plainPaste` would post a real ⌘V into the frontmost app when the
/// runner holds Accessibility trust.
@Suite struct PlainPasteFallbackTests {
    /// Never `.general`: these run alongside a real clipboard.
    private func scratchPasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("NotchClipboardTests.fallback.\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    @MainActor
    private func service(blobs: BlobStore?, pasteboard: NSPasteboard) -> PasteService {
        PasteService(blobs: blobs, pasteboard: pasteboard, markOwnWrite: { _ in })
    }

    private func imageClip(text: String?, blob: String?) -> Clip {
        Clip(
            id: UUID(),
            kind: .image,
            createdAt: Date(timeIntervalSince1970: 10),
            isFavorite: false,
            sourceBundleID: "com.apple.Preview",
            blobFilename: blob,
            imageText: text
        )
    }

    @MainActor
    private func withBlobs(_ body: (BlobStore, String) async throws -> Void) async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-fallback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let blobs = try BlobStore(root: root)
        let png = try #require(TestImage.png())
        try await body(blobs, try await blobs.store(imageData: png, type: "public.png"))
    }

    // MARK: - The fallback

    @MainActor
    @Test func anImageWithNoTextFallsBackToTheImage() async throws {
        try await withBlobs { blobs, blob in
            let pasteboard = self.scratchPasteboard()
            let outcome = await self.service(blobs: blobs, pasteboard: pasteboard).deliver(
                self.imageClip(text: "", blob: blob),
                mode: .plainCopyOnly,
                to: nil
            )

            #expect(outcome == .copied)
            #expect(pasteboard.data(forType: .png) != nil)
            #expect(pasteboard.string(forType: .string) == nil)
        }
    }

    @MainActor
    @Test func textInTheImageStillWinsOverTheImage() async throws {
        try await withBlobs { blobs, blob in
            let pasteboard = self.scratchPasteboard()
            let outcome = await self.service(blobs: blobs, pasteboard: pasteboard).deliver(
                self.imageClip(text: "words in the screenshot", blob: blob),
                mode: .plainCopyOnly,
                to: nil
            )

            #expect(outcome == .copied)
            #expect(pasteboard.string(forType: .string) == "words in the screenshot")
            #expect(pasteboard.data(forType: .png) == nil)
        }
    }

    @MainActor
    @Test func aClipWithNothingLeftIsStillUnavailable() async {
        let pasteboard = scratchPasteboard()
        let outcome = await service(blobs: nil, pasteboard: pasteboard).deliver(
            imageClip(text: "", blob: nil),
            mode: .plainCopyOnly,
            to: nil
        )

        #expect(outcome == .unavailable)
        #expect(pasteboard.string(forType: .string) == nil)
        #expect(pasteboard.data(forType: .png) == nil)
    }

    // MARK: - The kinds that always have a plain reading

    @MainActor
    @Test func textPastesAsTextWithNoSecondWrite() async {
        let pasteboard = scratchPasteboard()
        let clip = Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10),
            isFavorite: false,
            sourceBundleID: "com.apple.TextEdit",
            text: "just some text"
        )

        let before = pasteboard.changeCount
        let outcome = await service(blobs: nil, pasteboard: pasteboard).deliver(
            clip,
            mode: .plainCopyOnly,
            to: nil
        )

        #expect(outcome == .copied)
        #expect(pasteboard.string(forType: .string) == "just some text")
        #expect(pasteboard.changeCount == before + 1)
    }
}
