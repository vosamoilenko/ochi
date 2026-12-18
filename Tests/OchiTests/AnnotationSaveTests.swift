import AnnotationCore
import AnnotationEditor
import AnnotationTools
import AppKit
import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite(.serialized) struct AnnotationSaveTests {
    @Test func savingTheNewestClipPutsTheEditOnThePasteboard() async throws {
        let host = try await Host()
        try await host.copyOriginal(of: host.newest)
        host.model.publishAnnotation(Self.cropped(), blobFilename: host.newest.blobFilename!)

        try await host.poll { host.pastedWidth() == 200 }
        #expect(host.pastedWidth() == 200)
        #expect(host.ownWrites.contains(host.pasteboard.changeCount))
        #expect(host.model.clips.count == 2)
    }

    @Test func emptyingTheNewestClipsLayerPutsTheOriginalBack() async throws {
        let host = try await Host()
        let name = host.newest.blobFilename!
        host.model.publishAnnotation(Self.cropped(), blobFilename: name)
        try await host.poll { host.pastedWidth() == 200 }

        host.model.publishAnnotation(Self.empty(), blobFilename: name)
        try await host.poll { host.pastedWidth() == 400 }
        #expect(host.pastedWidth() == 400)
    }

    @Test func savingAnOlderClipLeavesThePasteboardAndRendersTheEdit() async throws {
        let host = try await Host()
        try await host.copyOriginal(of: host.newest)
        let before = host.pasteboard.changeCount
        host.model.publishAnnotation(Self.cropped(), blobFilename: host.older.blobFilename!)

        try await host.poll { host.service.data(clip: host.older) != nil }
        #expect(host.pasteboard.changeCount == before)
        #expect(Host.width(of: host.service.data(clip: host.older)) == 200)
    }

    /// On the shared service because `ImageClipType.variants` reads it; no suspension between
    /// filing the layer and removing it, so parallel suites never observe it.
    @Test func savingDropsALensSteppedToTheOriginal() async throws {
        let host = try await Host(service: .shared)
        let name = host.older.blobFilename!
        defer { AnnotationRenderService.shared.setDoc(nil, clip: host.older) }
        host.model.publishAnnotation(Self.cropped(), blobFilename: name)
        host.model.cycleVariant(host.older, .next)
        #expect(host.model.variant(for: host.older)?.id == ImageClipType.originalVariantID)

        host.model.publishAnnotation(Self.cropped(width: 100), blobFilename: name)
        #expect(host.model.variant(for: host.older)?.id == ImageClipType.annotatedVariantID)
    }

    // MARK: Ending an editing session

    @Test func closingThePanelSavesTheEditAndPastesIt() async throws {
        let host = try await Host.editing()
        try await host.open(host.newest)
        host.mark()

        host.model.send(.resignedKey)
        #expect(!host.model.state.isEditing)

        try await host.poll { host.pastedColor() == .blue }
        #expect(try await host.savedItems(host.newest) == 1)
        #expect(host.pastedColor() == .blue)
        #expect(host.ownWrites.contains(host.pasteboard.changeCount))
    }

    @Test func escapeClosesAndKeepsTheEdit() async throws {
        let host = try await Host.editing()
        try await host.open(host.newest)
        host.mark()

        host.model.send(.escape)
        #expect(!host.model.state.isEditing)
        #expect(!host.model.state.isConfirmingDiscard)

        try await host.poll { host.pastedColor() == .blue }
        #expect(try await host.savedItems(host.newest) == 1)
        #expect(host.pastedColor() == .blue)
    }

    @Test func openingAnotherClipSavesTheOneLeft() async throws {
        let host = try await Host.editing()
        try await host.open(host.newest)
        host.mark()

        host.model.send(.moveSelection(.next))
        try await host.open(host.older)

        try await host.poll { host.pastedColor() == .blue }
        #expect(try await host.savedItems(host.newest) == 1)
        #expect(host.model.isAnnotating(host.older))
    }

    @Test func aPauseSavesWhileTheCanvasStaysOpen() async throws {
        let host = try await Host.editing(autosave: .milliseconds(20))
        try await host.copyOriginal(of: host.newest)
        try await host.open(host.newest)
        host.mark()

        try await host.poll { (try? await host.annotations.load(host.newest.blobFilename!)) != nil }
        #expect(try await host.savedItems(host.newest) == 1)
        #expect(host.model.state.isEditing)
        #expect(host.pastedColor() == .red)

        host.mark(at: 220)
        try await host.poll { (try? await host.savedItems(host.newest)) == 2 }
        host.model.send(.escape)
        try await host.poll { host.pastedColor() == .blue }
        #expect(try await host.savedItems(host.newest) == 2)
        #expect(host.pastedColor() == .blue)
    }

    @Test func discardingThenClosingKeepsTheLayerAsOpened() async throws {
        let host = try await Host.editing()
        let name = host.newest.blobFilename!
        try await host.annotations.save(
            Doc(canvasSize: CGSize(width: 400, height: 300), items: [Host.box(x: 220)]),
            assets: [:], for: name
        )
        try await host.copyOriginal(of: host.newest)
        let before = host.pasteboard.changeCount
        try await host.open(host.newest)
        #expect(host.canvas.items.count == 1)
        host.mark()

        #expect(host.canvas.discard())
        host.model.send(.resignedKey)
        try await Task.sleep(for: .milliseconds(200))

        #expect(try await host.savedItems(host.newest) == 1)
        #expect(host.pasteboard.changeCount == before)
    }

    // MARK: Fixture

    private static func cropped(width: CGFloat = 200) -> Doc {
        Doc(
            canvasSize: CGSize(width: 400, height: 300),
            crop: CGRect(x: 0, y: 0, width: width, height: 300)
        )
    }

    private static func empty() -> Doc {
        Doc(canvasSize: CGSize(width: 400, height: 300))
    }

    @MainActor private final class Host {
        let blobs: BlobStore
        let annotations: AnnotationStore
        let service: AnnotationRenderService
        let model: AppModel
        let paste: PasteService
        let pasteboard = NSPasteboard(name: .init("AnnotationSaveTests.\(UUID().uuidString)"))
        let newest: Clip
        let older: Clip
        private let marks = Marks()
        var ownWrites: Set<Int> { marks.counts }

        private final class Marks {
            var counts: Set<Int> = []
        }

        /// A private render service by default, so another suite's model cannot prune it
        /// mid-render.
        init(
            service: AnnotationRenderService = AnnotationRenderService(),
            expanded: Bool = true
        ) async throws {
            let root = FileManager.default.temporaryDirectory
                .appending(path: "AnnotationSaveTests-\(UUID().uuidString)")
            blobs = try BlobStore(root: root)
            annotations = try AnnotationStore(root: root)
            newest = try await Self.clip(blobs, .systemRed, createdAt: 2_000)
            older = try await Self.clip(blobs, .systemBlue, createdAt: 1_000)
            self.service = service
            if service !== AnnotationRenderService.shared { service.blobs = blobs }
            model = AppModel(
                clips: [newest, older],
                blobs: blobs,
                annotationStore: annotations,
                derived: DerivedReadings(
                    translations: TranslationService(),
                    reveals: RevealState(
                        vault: StubSecretVault(), requiresAuth: { false }, authenticate: { _ in true }
                    ),
                    annotations: service
                ),
                startExpanded: expanded
            )
            pasteboard.clearContents()
            let marks = marks
            paste = PasteService(
                blobs: blobs,
                pasteboard: pasteboard,
                autoPasteEnabled: { false },
                annotations: service,
                markOwnWrite: { marks.counts.insert($0) }
            )
            model.attach(paste: paste)
        }

        /// Autosave waits a minute by default, so a close-path test cannot pass on the strength of
        /// an autosave.
        static func editing(autosave: Duration = .seconds(60)) async throws -> Host {
            let host = try await Host(expanded: false)
            host.model.annotationAutosaveDelay = autosave
            host.model.send(.hotkey)
            return host
        }

        var canvas: CanvasModel { model.annotationCanvas! }

        func open(_ clip: Clip) async throws {
            #expect(model.selectedClip?.id == clip.id)
            model.beginEditing()
            try await poll { model.isAnnotating(clip) }
            #expect(model.isAnnotating(clip))
        }

        func mark(at x: CGFloat = 100) {
            canvas.items.append(Self.box(x: x))
        }

        static func box(x: CGFloat) -> Item {
            var style = ToolStyle.preset(for: .rectangle)
            style.color = ToolColor(red: 0, green: 0, blue: 1)
            style.width = 20
            return Item(
                tool: .rectangle, style: style,
                points: [CGPoint(x: x, y: 100), CGPoint(x: x + 80, y: 200)]
            )
        }

        func savedItems(_ clip: Clip) async throws -> Int? {
            try await annotations.load(clip.blobFilename!)?.items.count
        }

        enum Hue { case red, blue, other }

        func pastedColor() -> Hue? {
            guard let data = pasteboard.data(forType: .png),
                  let rep = NSBitmapImageRep(data: data),
                  let color = rep.colorAt(x: 100, y: 150)?.usingColorSpace(.sRGB)
            else { return nil }
            if color.blueComponent > 0.8, color.redComponent < 0.3 { return .blue }
            if color.redComponent > 0.8, color.blueComponent < 0.4 { return .red }
            return .other
        }

        func copyOriginal(of clip: Clip) async throws {
            let data = try #require(await blobs.blobData(clip.blobFilename!))
            pasteboard.clearContents()
            pasteboard.setData(data, forType: .png)
        }

        func pastedWidth() -> Int? {
            Self.width(of: pasteboard.data(forType: .png))
        }

        static func width(of data: Data?) -> Int? {
            data.flatMap(NSBitmapImageRep.init(data:))?.pixelsWide
        }

        func poll(_ done: () async -> Bool) async throws {
            let deadline = Date().addingTimeInterval(5)
            while await !done(), Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        private static func clip(
            _ blobs: BlobStore, _ color: NSColor, createdAt: TimeInterval
        ) async throws -> Clip {
            Clip(
                id: UUID(),
                kind: .image,
                createdAt: Date(timeIntervalSince1970: createdAt),
                isFavorite: false,
                sourceBundleID: "com.apple.Preview",
                blobFilename: try await blobs.store(imageData: picture(color), type: "public.png")
            )
        }

        private static func picture(_ color: NSColor) -> Data {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            color.setFill()
            NSRect(x: 0, y: 0, width: 400, height: 300).fill()
            NSGraphicsContext.restoreGraphicsState()
            return rep.representation(using: .png, properties: [:])!
        }
    }
}
