import AppKit
import Foundation
import Testing

@testable import Ochi

@Suite struct ClipboardServiceTests {
    private func reading(
        _ count: Int,
        text: String = "hello",
        source: String = "com.apple.Terminal"
    ) -> PasteboardReading {
        PasteboardReading(
            changeCount: count,
            snapshot: PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: text),
            sourceBundleID: source
        )
    }

    private func service() throws -> ClipboardService {
        ClipboardService(store: try ClipStore.inMemory(), initialChangeCount: 0)
    }

    @Test func capturesANewChange() async throws {
        let service = try service()
        #expect(await service.handle(reading(1)) == .text("hello"))
    }

    @Test func ignoresAnUnchangedChangeCount() async throws {
        let service = try service()
        await service.handle(reading(1))
        #expect(await service.handle(reading(1, text: "different")) == nil)
    }

    @Test func skipsOurOwnWrites() async throws {
        let service = try service()
        await service.markOwnWrite(changeCount: 7)
        #expect(await service.handle(reading(7)) == nil)
        #expect(await service.handle(reading(8)) != nil)
    }

    @Test func skipsIgnoredApps() async throws {
        let service = try service()
        await service.setIgnoredBundleIDs(["com.1password.1password"])
        #expect(await service.handle(reading(1, source: "com.1password.1password")) == nil)
    }

    private func imageReading(_ count: Int, data: Data) -> PasteboardReading {
        PasteboardReading(
            changeCount: count,
            snapshot: PasteboardSnapshot(
                types: ["public.png"],
                imageData: data,
                imageType: "public.png"
            ),
            sourceBundleID: "com.apple.Preview"
        )
    }

    @Test func dropsImagesWhenThereIsNoBlobStore() async throws {
        let service = try service()
        #expect(await service.handle(imageReading(1, data: Data([0x89]))) == nil)
    }

    @Test func storesImagesWithABlobWhenBlobStorageExists() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-svc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try ClipStore.inMemory()
        let blobs = try BlobStore(root: root)
        let service = ClipboardService(store: store, blobs: blobs, initialChangeCount: 0)
        let png = try #require(TestImage.png())

        #expect(await service.handle(imageReading(1, data: png)) == .image(data: png, type: "public.png"))

        let record = try #require(try await store.records().first)
        let name = try #require(record.blobFilename)
        #expect(await blobs.blobData(name) == png)
    }

    @Test func recopyingAnImageDoesNotWriteASecondBlob() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-svc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try ClipStore.inMemory()
        let blobs = try BlobStore(root: root)
        let service = ClipboardService(store: store, blobs: blobs, initialChangeCount: 0)
        let png = try #require(TestImage.png())

        await service.handle(imageReading(1, data: png))
        await service.handle(imageReading(2, data: png))

        let names = try await store.liveBlobFilenames()
        #expect(names.count == 1)
        #expect(await blobs.collectGarbage(keeping: names) == 0)
    }

    @Test func pausedMeansNoCapture() async throws {
        let service = try service()
        await service.setPaused(true)
        #expect(await service.handle(reading(1)) == nil)
    }

    // MARK: What the bench may see

    @MainActor
    @Test func aRedactedReadingCarriesTypeNamesOnly() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("hunter2", forType: .string)

        let open = try #require(PasteboardReading.current(ifChangedFrom: -1, pasteboard: pasteboard, debug: true))
        #expect(open.dump?.entries.contains { $0.preview == "hunter2" } == true)

        let ignored = try #require(PasteboardReading.current(
            ifChangedFrom: -1, pasteboard: pasteboard, debug: true, redactingDumpWhen: { _ in true }
        ))
        let entries = try #require(ignored.dump?.entries)
        #expect(!entries.isEmpty)
        #expect(entries.allSatisfy { $0.preview == nil && $0.byteCount == 0 })
        // Redacted/paused readings must not copy secret plaintext into the snapshot either.
        #expect(ignored.snapshot.plainText == nil)
        #expect(ignored.snapshot.copiedByteCount == 0)
    }

    @Test func applePasswordsIsAlwaysIgnored() {
        #expect(ClipboardService.alwaysIgnoredBundleIDs.contains("com.apple.Passwords"))
        #expect(ClipboardService.alwaysIgnoredBundleIDs.contains("com.keepassxc.keepassxc"))
    }

    @MainActor
    @Test func aConcealedPasteboardIsReadAsTypesOnly() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil)
        pasteboard.setString("hunter2", forType: .string)

        let reading = try #require(PasteboardReading.current(ifChangedFrom: -1, pasteboard: pasteboard, debug: true))
        #expect(reading.snapshot.isConcealed)
        #expect(reading.snapshot.plainText == nil)
        #expect(reading.dump?.entries.allSatisfy { $0.preview == nil } == true)
    }

    @Test func redactionKeepsTheTypesAndDropsTheContents() {
        var reading = reading(1, text: "secret")
        reading.dump = PasteboardDump(
            changeCount: 1,
            sourceBundleID: "com.test",
            capturedAt: Date(),
            entries: [.init(type: "public.utf8-plain-text", byteCount: 6, preview: "secret")]
        )
        let entries = reading.redacted.dump?.entries
        #expect(entries?.map(\.type) == ["public.utf8-plain-text"])
        #expect(entries?.allSatisfy { $0.preview == nil && $0.byteCount == 0 } == true)
    }
}
