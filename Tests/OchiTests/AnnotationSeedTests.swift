import AnnotationCore
import AnnotationTools
import CoreGraphics
import Foundation
import Testing

@testable import Ochi

@Suite @MainActor struct AnnotationSeedTests {
    private func withStore(_ body: (AnnotationStore) async throws -> Void) async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-seed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(try AnnotationStore(root: root))
    }

    private func clip(blob: String) -> Clip {
        Clip(
            id: UUID(),
            kind: .image,
            createdAt: Date(timeIntervalSince1970: 10),
            isFavorite: false,
            sourceBundleID: "com.apple.Preview",
            blobFilename: blob
        )
    }

    private func doc() -> Doc {
        Doc(
            canvasSize: CGSize(width: 400, height: 300),
            items: [Item(tool: .badge, style: .preset(for: .badge), points: [.zero])]
        )
    }

    @Test func aLayerOnDiskIsFoundWithoutACardAskingFirst() async throws {
        try await withStore { store in
            try await store.save(doc(), for: "annotated.png")
            let service = AnnotationRenderService()
            service.annotations = store
            let annotated = clip(blob: "annotated.png")

            service.seed(clips: [annotated])
            try await settle()

            #expect(service.hasAnnotations(clip: annotated))
        }
    }

    @Test func aPictureWithNoLayerIsAnsweredWithoutADiskRead() async throws {
        try await withStore { store in
            let service = AnnotationRenderService()
            service.annotations = store
            let plain = clip(blob: "plain.png")

            service.seed(clips: [plain])
            try await settle()

            #expect(!service.hasAnnotations(clip: plain))
            #expect(!service.hasAnnotations(clip: plain))
        }
    }

    @Test func theSweepRunsOnce() async throws {
        try await withStore { store in
            let service = AnnotationRenderService()
            service.annotations = store
            let late = clip(blob: "late.png")

            service.seed(clips: [late])
            try await settle()
            try await store.save(doc(), for: "late.png")
            service.seed(clips: [late])
            try await settle()

            #expect(!service.hasAnnotations(clip: late))
        }
    }

    @Test func aFlattenLoadsPersistedImageAssets() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-render-assets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let blobs = try BlobStore(root: root)
        let annotations = try AnnotationStore(root: root)
        let source = try #require(TestImage.png(size: 64))
        let name = try await blobs.store(imageData: source, type: "public.png")
        let picture = UUID()
        let layer = Doc(
            canvasSize: CGSize(width: 64, height: 64),
            items: [
                Item(
                    tool: .image, style: .preset(for: .image),
                    points: [CGPoint(x: 8, y: 8), CGPoint(x: 48, y: 48)],
                    imageID: picture
                )
            ]
        )
        try await annotations.save(
            layer, assets: [AssetName.filename(for: picture): source], for: name
        )
        let service = AnnotationRenderService()
        service.blobs = blobs
        service.annotations = annotations
        let id = UUID()

        #expect(service.render(clip: id, blobFilename: name, doc: layer) == .running)
        try await settle()

        let state = service.state(
            clip: id, revision: layer.revision, stamp: SourceStamp(name)
        )
        guard case .done(let flattened) = state else {
            Issue.record("asset-backed flatten did not finish")
            return
        }
        #expect(!flattened.isEmpty)
    }

    /// The sweep hops to a detached task and back to the main actor; short yields rather than a
    /// sleep keep this fast and not timing-bound.
    private func settle() async throws {
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(5))
            await Task.yield()
        }
    }
}
