import AnnotationCore
import AnnotationTools
import CoreGraphics
import Foundation
import Testing

@testable import Ochi

@Suite struct AnnotationStoreTests {
    private func withStore(_ body: (AnnotationStore, URL) async throws -> Void) async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-annotations-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(try AnnotationStore(root: root), root)
    }

    private func doc(items: Int = 1) -> Doc {
        Doc(
            canvasSize: CGSize(width: 800, height: 600),
            items: (0..<items).map { index in
                Item(
                    tool: .badge, style: .preset(for: .badge),
                    points: [CGPoint(x: index, y: index)], number: index + 1
                )
            }
        )
    }

    private func imageDoc(picture: UUID = UUID()) -> Doc {
        Doc(
            canvasSize: CGSize(width: 800, height: 600),
            items: [
                Item(
                    tool: .image, style: .preset(for: .image),
                    points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 40)],
                    imageID: picture
                )
            ]
        )
    }

    @Test func aLayerRoundTrips() async throws {
        try await withStore { store, _ in
            let layer = doc(items: 3)
            try await store.save(layer, for: "shot.png")
            let loaded = try await store.load("shot.png")
            #expect(loaded == layer)
        }
    }

    @Test func imageBytesLiveOutsideTheJSONAndRoundTripByReference() async throws {
        try await withStore { store, root in
            let bytes = Data([0, 1, 2, 3, 254, 255])
            let picture = UUID()
            let filename = AssetName.filename(for: picture)
            let layer = imageDoc(picture: picture)
            try await store.save(layer, assets: [filename: bytes], for: "shot.png")

            let loaded = try await store.load("shot.png")
            #expect(loaded == layer)
            #expect(await store.assetData(filename, for: "shot.png") == bytes)
            let json = try Data(contentsOf: root.appending(path: "annotations/shot.png.json"))
            #expect(String(decoding: json, as: UTF8.self).contains(picture.uuidString))
            #expect(json.range(of: bytes) == nil)
        }
    }

    @Test func aDocumentCannotReferenceAMissingAsset() async throws {
        try await withStore { store, _ in
            let picture = UUID()
            await #expect(throws: StorageError.missingAsset(AssetName.filename(for: picture))) {
                try await store.save(imageDoc(picture: picture), for: "shot.png")
            }
        }
    }

    @Test func aStagedAssetCannotEscapeTheDocumentsOwnDirectory() async throws {
        try await withStore { store, _ in
            await #expect(throws: StorageError.invalidAssetFilename("../asset.png")) {
                try await store.save(doc(), assets: ["../asset.png": Data([1])], for: "shot.png")
            }
        }
    }

    @Test func anUnannotatedBlobHasNoLayer() async throws {
        try await withStore { store, _ in
            let loaded = try await store.load("never-drawn-on.png")
            #expect(loaded == nil)
        }
    }

    @Test func twoBlobsWithTheSameStemKeepSeparateLayers() async throws {
        try await withStore { store, _ in
            try await store.save(doc(items: 1), for: "x.png")
            try await store.save(doc(items: 5), for: "x.tiff")

            #expect(try await store.load("x.png")?.items.count == 1)
            #expect(try await store.load("x.tiff")?.items.count == 5)
        }
    }

    @Test func savingAnEmptyLayerRemovesIt() async throws {
        try await withStore { store, _ in
            try await store.save(doc(items: 2), for: "shot.png")
            try await store.save(Doc(canvasSize: CGSize(width: 800, height: 600)),
                                 for: "shot.png")
            let loaded = try await store.load("shot.png")
            #expect(loaded == nil)
        }
    }

    @Test func removingIsIdempotent() async throws {
        try await withStore { store, _ in
            try await store.remove("never-existed.png")
            try await store.save(doc(), for: "shot.png")
            try await store.remove("shot.png")
            try await store.remove("shot.png")
            let loaded = try await store.load("shot.png")
            #expect(loaded == nil)
        }
    }

    @Test func anUnreadableLayerIsSurfacedRatherThanReadAsNone() async throws {
        try await withStore { store, root in
            let file = root
                .appending(path: "annotations", directoryHint: .isDirectory)
                .appending(path: "shot.png.json")
            try Data("{ not json".utf8).write(to: file)

            await #expect(throws: AnnotationStoreError.unreadableDocument("shot.png")) {
                try await store.load("shot.png")
            }
            #expect(try Data(contentsOf: file) == Data("{ not json".utf8))
        }
    }

    // MARK: Reading what the old app wrote

    @Test func aLayerFromTheOldAppIsMigratedInPlace() async throws {
        try await withStore { store, root in
            let legacy = """
            {"canvasSize":[800,600],"revision":7,"items":[{"id":"\(UUID().uuidString)",\
            "kind":{"rect":{"_0":[[10,20],[100,50]]}},"style":{"width":4,"fontSize":24,\
            "color":{"red":1,"green":0.72,"blue":0.18,"alpha":1},"opacity":1,"filled":false,\
            "redactionStrength":1,"arrowEnds":"end"}}]}
            """
            let file = root
                .appending(path: "annotations", directoryHint: .isDirectory)
                .appending(path: "shot.png.json")
            try Data(legacy.utf8).write(to: file)

            let migrated = try #require(try await store.load("shot.png"))
            #expect(migrated.canvasSize == CGSize(width: 800, height: 600))
            #expect(migrated.items.count == 1)
            #expect(migrated.items[0].tool == .rectangle)
            let rewritten = try Data(contentsOf: file)
            #expect(try JSONDecoder().decode(Doc.self, from: rewritten).items.count == 1)
            let loaded = try await store.load("shot.png")
            #expect(loaded == migrated)
        }
    }

    @Test func migrationCopiesAnImageAssetToTheNameTheNewDocumentPointsAt() async throws {
        try await withStore { store, root in
            let annotations = root.appending(path: "annotations", directoryHint: .isDirectory)
            let assets = annotations.appending(path: "shot.png.assets", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            let bytes = Data([9, 9, 4, 4, 1])
            try bytes.write(to: assets.appending(path: "pasted-1.png"))
            let legacy = """
            {"canvasSize":[800,600],"items":[{"id":"\(UUID().uuidString)","kind":{"image":\
            {"_0":{"assetFilename":"pasted-1.png","sourceSize":[40,30],\
            "frame":[[10,10],[40,30]],"imageRect":[[10,10],[40,30]]}}},\
            "style":{"width":4,"fontSize":24,"color":{"red":1,"green":1,"blue":1,"alpha":1},\
            "opacity":1,"filled":false,"redactionStrength":1,"arrowEnds":"end"}}]}
            """
            try Data(legacy.utf8).write(to: annotations.appending(path: "shot.png.json"))

            let migrated = try #require(try await store.load("shot.png"))
            let picture = try #require(migrated.items.first?.imageID)
            #expect(await store.assetData(AssetName.filename(for: picture), for: "shot.png") == bytes)
            #expect(await store.assetData("pasted-1.png", for: "shot.png") == bytes)
        }
    }

    // MARK: Garbage collection

    @Test func theSweepDropsLayersForBlobsThatAreGone() async throws {
        try await withStore { store, _ in
            try await store.save(doc(), for: "kept.png")
            try await store.save(doc(), for: "deleted.png")

            let removed = await store.collectGarbage(keeping: ["kept.png"])

            #expect(removed == 1)
            #expect(try await store.load("kept.png") != nil)
            #expect(try await store.load("deleted.png") == nil)
        }
    }

    @Test func theSweepKeepsEverythingStillLive() async throws {
        try await withStore { store, _ in
            try await store.save(doc(), for: "a.png")
            try await store.save(doc(), for: "b.png")

            #expect(await store.collectGarbage(keeping: ["a.png", "b.png"]) == 0)
        }
    }

    @Test func theSweepIgnoresFilesItDidNotWrite() async throws {
        try await withStore { store, root in
            let stranger = root
                .appending(path: "annotations", directoryHint: .isDirectory)
                .appending(path: "notes.txt")
            try Data("hello".utf8).write(to: stranger)

            #expect(await store.collectGarbage(keeping: []) == 0)
            #expect(FileManager.default.fileExists(atPath: stranger.path))
        }
    }

    @Test func aKeyThatIsNotOneFilenameIsRefused() async throws {
        try await withStore { store, _ in
            for key in ["", ".", "..", "../escape.png", "a/b.png", "a\\b.png"] {
                await #expect(throws: AnnotationStoreError.invalidDocumentKey(key)) {
                    try await store.save(doc(), for: key)
                }
                await #expect(throws: AnnotationStoreError.invalidDocumentKey(key)) {
                    try await store.load(key)
                }
                await #expect(throws: AnnotationStoreError.invalidDocumentKey(key)) {
                    try await store.remove(key)
                }
            }
        }
    }

    @Test func layerFilesResolveBackToTheirBlob() {
        #expect(AnnotationStore.blobFilename(fromFile: "shot.png.json") == "shot.png")
        #expect(AnnotationStore.blobFilename(fromFile: "shot.png") == nil)
        #expect(AnnotationStore.blobFilename(fromFile: ".json") == nil)
    }
}
