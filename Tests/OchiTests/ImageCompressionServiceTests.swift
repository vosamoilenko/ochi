import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Ochi

/// Each case builds its own service rather than `.shared`, because these run concurrently in one
/// process.
@MainActor
@Suite("Image compression")
struct ImageCompressionServiceTests {
    private func withBlobs(_ body: (BlobStore, URL) async throws -> Void) async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-compress-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(try BlobStore(root: root), root)
    }

    private func withImage(
        size: Int = 64,
        _ body: (ImageCompressionService, Clip, Data) async throws -> Void
    ) async throws {
        try await withBlobs { blobs, _ in
            let png = try #require(TestImage.png(size: size))
            let name = try await blobs.store(imageData: png, type: "public.png")
            let service = ImageCompressionService()
            service.blobs = blobs
            try await body(service, Self.clip(blob: name), png)
        }
    }

    private static func clip(blob: String?) -> Clip {
        Clip(
            id: UUID(),
            kind: .image,
            createdAt: Date(timeIntervalSince1970: 10),
            isFavorite: false,
            sourceBundleID: "com.apple.Preview",
            blobFilename: blob
        )
    }

    /// An encode is a detached task with no completion to await, so this polls.
    private func wait(
        upTo limit: Duration = .milliseconds(4000),
        for condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func settle(
        _ service: ImageCompressionService, _ clip: Clip, _ optimization: ImageOptimization
    ) async -> ImageCompressionService.State? {
        _ = await wait { service.state(clip: clip, optimization: optimization)?.isSettled == true }
        return service.state(clip: clip, optimization: optimization)
    }

    private func decoded(_ data: Data) -> (type: String?, size: CGSize)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = ImageCompressionService.info(of: data)
        else { return nil }
        return (CGImageSourceGetType(source) as String?, info.pixelSize)
    }

    // MARK: The round trip

    @Test func aJpegEncodeRoundTripsAtTheOriginalPixelSize() async throws {
        try await withImage { service, clip, png in
            let jpeg = ImageOptimization(format: .jpeg, quality: 0.5)

            #expect(service.compress(clip: clip, optimization: jpeg) == .running)
            let state = await settle(service, clip, jpeg)

            let data = try #require(state?.data)
            #expect(!data.isEmpty)
            #expect(state?.byteCount == data.count)
            let image = try #require(decoded(data))
            #expect(image.type == UTType.jpeg.identifier)
            #expect(image.size == CGSize(width: 64, height: 64))
            // Not compared with `png.count`: for a 64×64 gradient PNG is smaller than JPEG.
            #expect(!png.isEmpty)
        }
    }

    @Test func aHeicEncodeRoundTripsAtTheOriginalPixelSize() async throws {
        try await withImage { service, clip, _ in
            let heic = ImageOptimization(format: .heic, quality: 0.5)
            service.compress(clip: clip, optimization: heic)

            let data = try #require(await settle(service, clip, heic)?.data)
            let image = try #require(decoded(data))
            #expect(image.type == UTType.heic.identifier)
            #expect(image.size == CGSize(width: 64, height: 64))
        }
    }

    /// Skipped rather than failed where `cwebp` is absent, which is a supported configuration.
    @Test(.enabled(if: CwebpLocator.isAvailable))
    func aWebPEncodeShellsOutToCwebp() async throws {
        try await withImage { service, clip, _ in
            let webp = ImageOptimization(format: .webp, quality: 0.5)
            service.compress(clip: clip, optimization: webp)

            let data = try #require(await settle(service, clip, webp)?.data)
            let image = try #require(decoded(data))
            #expect(image.type == UTType.webP.identifier)
            #expect(image.size == CGSize(width: 64, height: 64))
        }
    }

    @Test func webPAvailabilityIsTheLocatorsAnswer() {
        #expect(ImageCompressionService().isWebPAvailable == (CwebpLocator.url != nil))
        #expect(CwebpLocator.isAvailable == (CwebpLocator.url != nil))
    }

    @Test func aLowerQualityProducesFewerBytes() async throws {
        try await withImage(size: 256) { service, clip, _ in
            let low = ImageOptimization(format: .jpeg, quality: 0.1)
            let high = ImageOptimization(format: .jpeg, quality: 1.0)
            service.compress(clip: clip, optimization: low)
            service.compress(clip: clip, optimization: high)

            let small = try #require(await settle(service, clip, low)?.data)
            let large = try #require(await settle(service, clip, high)?.data)
            #expect(small.count < large.count)
        }
    }

    // MARK: The cache

    @Test func aSecondCompressIsTheCachedAnswer() async throws {
        try await withImage { service, clip, _ in
            let jpeg = ImageOptimization(format: .jpeg, quality: 0.8)
            service.compress(clip: clip, optimization: jpeg)
            let first = try #require(await settle(service, clip, jpeg)?.data)

            let again = service.compress(clip: clip, optimization: jpeg)

            #expect(again == .done(first))
            #expect(service.compressions.count == 1)
            #expect(service.data(clip: clip, optimization: jpeg) == first)
        }
    }

    @Test func aSecondCompressWhileRunningStartsNothingNew() async throws {
        try await withImage { service, clip, _ in
            let jpeg = ImageOptimization(format: .jpeg, quality: 0.8)
            #expect(service.compress(clip: clip, optimization: jpeg) == .running)
            #expect(service.compress(clip: clip, optimization: jpeg) == .running)
            #expect(service.compressions.count == 1)

            #expect(await settle(service, clip, jpeg)?.data != nil)
            #expect(service.compressions.count == 1)
        }
    }

    @Test func eachRowIsItsOwnReading() async throws {
        try await withImage { service, clip, _ in
            let low = ImageOptimization(format: .jpeg, quality: 0.2)
            let high = ImageOptimization(format: .jpeg, quality: 0.9)
            service.compress(clip: clip, optimization: low)
            service.compress(clip: clip, optimization: high)

            #expect(await settle(service, clip, low)?.data != nil)
            #expect(await settle(service, clip, high)?.data != nil)
            #expect(service.compressions.count == 2)
            #expect(
                service.data(clip: clip, optimization: low)
                    != service.data(clip: clip, optimization: high)
            )
        }
    }

    // MARK: Failing

    @Test func nothingToReadIsAFailureRatherThanAHang() async {
        let jpeg = ImageOptimization(format: .jpeg, quality: 0.8)

        let blobless = ImageCompressionService()
        #expect(blobless.compress(clip: Self.clip(blob: nil), optimization: jpeg) == .failed)

        let storeless = ImageCompressionService()
        let orphan = Self.clip(blob: "shot.png")
        #expect(storeless.compress(clip: orphan, optimization: jpeg) == .failed)
        #expect(storeless.data(clip: orphan, optimization: jpeg) == nil)
    }

    @Test func anUndecodableBlobSettlesFailed() async throws {
        try await withBlobs { blobs, _ in
            let name = try await blobs.store(imageData: Data("not an image".utf8), type: "public.png")
            let service = ImageCompressionService()
            service.blobs = blobs
            let clip = Self.clip(blob: name)
            let jpeg = ImageOptimization(format: .jpeg, quality: 0.8)

            service.compress(clip: clip, optimization: jpeg)

            #expect(await settle(service, clip, jpeg) == .failed)
            #expect(service.data(clip: clip, optimization: jpeg) == nil)
        }
    }

    // MARK: The original

    @Test func originalInfoLandsWithTheHeadersSizeAndTheFilesBytes() async throws {
        try await withImage { service, clip, png in
            #expect(service.originalInfo(clip: clip) == nil)

            #expect(await wait { service.originalInfo(clip: clip) != nil })
            let info = try #require(service.originalInfo(clip: clip))
            #expect(info.pixelSize == CGSize(width: 64, height: 64))
            #expect(info.byteCount == png.count)
            #expect(service.originals.count == 1)
        }
    }

    @Test func aMissingBlobIsCachedAsAMiss() async throws {
        try await withBlobs { blobs, _ in
            let service = ImageCompressionService()
            service.blobs = blobs
            let clip = Self.clip(blob: "ghost.png")
            #expect(service.originalInfo(clip: clip) == nil)
            #expect(await wait { service.originals.count == 1 })
            #expect(service.originalInfo(clip: clip) == nil)
            #expect(service.originals.count == 1)
        }
    }

    @Test func originalInfoOfAClipWithNoBlobIsNil() {
        let service = ImageCompressionService()
        #expect(service.originalInfo(clip: Self.clip(blob: nil)) == nil)
        #expect(service.originals.isEmpty)
    }

    // MARK: Lifecycle

    @Test func pruningThroughDerivedReadingsDropsTheDeletedClipsReadings() async throws {
        try await withImage { service, kept, _ in
            let jpeg = ImageOptimization(format: .jpeg, quality: 0.8)
            let gone = Self.clip(blob: kept.blobFilename)
            service.compress(clip: kept, optimization: jpeg)
            service.compress(clip: gone, optimization: jpeg)
            #expect(await settle(service, kept, jpeg)?.data != nil)
            #expect(await settle(service, gone, jpeg)?.data != nil)
            #expect(service.originalInfo(clip: kept) == nil)
            #expect(await wait { service.originalInfo(clip: kept) != nil })

            let derived = DerivedReadings(
                translations: TranslationService(),
                reveals: RevealState(
                    vault: StubSecretVault(), requiresAuth: { false }, authenticate: { _ in true }
                ),
                compressions: service
            )
            derived.prune(keeping: [kept.id])

            #expect(service.data(clip: kept, optimization: jpeg) != nil)
            #expect(service.data(clip: gone, optimization: jpeg) == nil)
            #expect(service.compressions.count == 1)
            #expect(service.originals.count == 1)

            derived.removeAll()

            #expect(service.compressions.isEmpty)
            #expect(service.originals.isEmpty)
        }
    }
}
