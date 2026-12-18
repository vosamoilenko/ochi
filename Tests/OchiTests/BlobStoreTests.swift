import CoreGraphics
import Foundation
import Testing

@testable import Ochi

@Suite struct BlobStoreTests {
    private func withStore(_ body: (BlobStore, URL) async throws -> Void) async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-blobs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(try BlobStore(root: root), root)
    }

    @Test func storedImageRoundTrips() async throws {
        try await withStore { blobs, _ in
            let png = try #require(TestImage.png())
            let name = try await blobs.store(imageData: png, type: "public.png")

            #expect(await blobs.blobData(name) == png)
            #expect(name.hasSuffix(".png"))
        }
    }

    @Test func thumbnailFallsBackToTheOriginalBlob() async throws {
        try await withStore { blobs, root in
            let png = try #require(TestImage.png())
            let name = try await blobs.store(imageData: png, type: "public.png")

            try FileManager.default.removeItem(at: root.appending(path: "thumbs/\(name)"))
            #expect(await blobs.thumbnailData(name) == png)
        }
    }

    @Test func thumbnailIsSmallerThanTheOriginal() async throws {
        try await withStore { blobs, root in
            let png = try #require(TestImage.png(size: 1200))
            let name = try await blobs.store(imageData: png, type: "public.png")

            let thumb = try Data(contentsOf: root.appending(path: "thumbs/\(name)"))
            #expect(thumb.count < png.count)
        }
    }

    @Test func garbageCollectionKeepsReferencedBlobsAndDropsTheRest() async throws {
        try await withStore { blobs, _ in
            let png = try #require(TestImage.png())
            let kept = try await blobs.store(imageData: png, type: "public.png")
            let orphan = try await blobs.store(imageData: png, type: "public.png")

            #expect(await blobs.collectGarbage(keeping: [kept]) == 2)
            #expect(await blobs.blobData(kept) == png)
            #expect(await blobs.blobData(orphan) == nil)
        }
    }

    @Test func garbageCollectionOfAnEmptyStoreRemovesNothing() async throws {
        try await withStore { blobs, _ in
            #expect(await blobs.collectGarbage(keeping: []) == 0)
        }
    }
}

/// A real PNG, because `Thumbnailer` goes through ImageIO and random bytes are not an image.
enum TestImage {
    static func png(size: Int = 64) -> Data? {
        let width = size, height = size
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // A gradient, not a flat fill: a solid colour compresses to almost nothing and would make
        // the size assertion meaningless.
        for y in 0..<height {
            context.setFillColor(red: Double(y) / Double(height), green: 0.3, blue: 0.7, alpha: 1)
            context.fill(CGRect(x: 0, y: y, width: width, height: 1))
        }
        guard let image = context.makeImage() else { return nil }
        return Thumbnailer.pngData(from: image)
    }
}
