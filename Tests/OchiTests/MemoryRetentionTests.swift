import AnnotationCore
import AnnotationEditor
import AnnotationTools
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Ochi

struct MemoryRetentionTests {
    @MainActor
    @Test func annotationEditorReleasesCanvasModelOnWindowTeardown() async throws {
        weak var weakModel: CanvasModel?
        weak var weakPanel: NSPanel?

        do {
            let profile = HostProfile(
                tools: [.select, .pen],
                selectionTint: .purple,
                canvasSize: CGSize(width: 400, height: 300),
                surface: .overlay(toolbarTop: 8),
                commands: EditorCommand.everything,
                deliver: { _ in "" }
            )
            let model = CanvasModel(profile: profile)
            weakModel = model

            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            panel.isReleasedWhenClosed = false
            weakPanel = panel

            let host = NSHostingView(rootView: AnnotationEditorView(model: model, showsStatusBar: false))
            host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
            panel.contentView = host
            panel.layoutIfNeeded()
            // Yield to the main run loop so SwiftUI mounts LocalEventMonitorNSView and installs monitors.
            try await Task.sleep(for: .milliseconds(50))

            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }

        // Yield briefly for AppKit / SwiftUI deferred view teardown.
        for _ in 0..<10 {
            if weakModel == nil { break }
            try await Task.sleep(for: .milliseconds(30))
        }

        #expect(weakPanel == nil)
        #expect(weakModel == nil)
    }

    @MainActor
    @Test func thumbnailCacheBoundsAnnotatedEntries() throws {
        let pngData = try makeSolidPNG(width: 64, height: 64)
        let cache = ThumbnailCache(
            blobs: nil,
            maxEntries: 8,
            maxBytes: 1_048_576,
            maxAnnotatedEntries: 2,
            maxAnnotatedBytes: 1_048_576
        )

        cache.setAnnotated(pngData, for: "a.png")
        cache.setAnnotated(pngData, for: "b.png")
        // Touch a.png so b.png becomes the LRU victim.
        #expect(cache.cached("a.png") != nil)

        cache.setAnnotated(pngData, for: "c.png")

        #expect(cache.annotatedCount == 2)
        #expect(cache.annotatedByteCount > 0)
        #expect(cache.cached("a.png") != nil)
        #expect(cache.cached("c.png") != nil)
        #expect(cache.cached("b.png") == nil)

        cache.setAnnotated(nil, for: "a.png")
        #expect(cache.annotatedCount == 1)
    }

    /// Annotation keeps the blob name, so an evicted render must not be answered with the unmarked picture.
    @MainActor
    @Test func evictingAnAnnotatedThumbnailNeverShowsTheUnmarkedPicture() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "ochi-thumb-annotated-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let blobs = try BlobStore(root: dir)
        let name = try await blobs.store(imageData: makeSolidPNG(width: 64, height: 64), type: "public.png")
        let cache = ThumbnailCache(blobs: blobs, maxEntries: 8, maxAnnotatedEntries: 1)
        _ = await cache.load(name)

        cache.setAnnotated(try makeSolidPNG(width: 32, height: 64), for: name)
        cache.setAnnotated(try makeSolidPNG(width: 32, height: 64), for: "other.png")
        #expect(cache.annotatedCount == 1)
        #expect(cache.cached(name) == nil)

        // Removing the markup must still reach views that hold the evicted render.
        let revision = cache.annotatedRevision(name)
        cache.setAnnotated(nil, for: name)
        #expect(cache.annotatedRevision(name) > revision)
        #expect(cache.cached(name)?.size.width == 64)
    }

    @MainActor
    @Test func anEvictedAnnotatedThumbnailIsRenderedAgainOnLoad() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "ochi-thumb-again-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let blobs = try BlobStore(root: dir)
        let annotations = try AnnotationStore(root: dir)
        let name = try await blobs.store(imageData: makeSolidPNG(width: 64, height: 64), type: "public.png")
        try await annotations.save(
            Doc(
                canvasSize: CGSize(width: 64, height: 64),
                items: [Item(tool: .badge, style: .preset(for: .badge), points: [.zero])]
            ),
            for: name
        )
        let service = AnnotationRenderService()
        service.blobs = blobs
        service.annotations = annotations
        let cache = ThumbnailCache(blobs: blobs, maxEntries: 8, maxAnnotatedEntries: 1)
        cache.annotatedSource = { await service.flattened(blobFilename: $0) }

        cache.setAnnotated(try #require(await service.flattened(blobFilename: name)), for: name)
        cache.setAnnotated(try makeSolidPNG(width: 32, height: 64), for: "other.png")
        #expect(cache.cached(name) == nil)

        let again = await cache.load(name)
        #expect(again != nil)
        #expect(cache.annotatedCount == 1)
        #expect(cache.cached(name) === again)
    }

    @Test func highlightEngineUnloadsJSContextAfterIdleWindow() async throws {
        let engine = HighlightEngine(idleLimit: .milliseconds(80))
        #expect(await !engine.isLoaded)

        // Highlight a language not handled by FastSyntaxHighlighter so highlight.js loads.
        let spans = await engine.spans("SELECT id, name FROM users WHERE active = 1;", language: "haskell")
        #expect(!spans.isEmpty)
        #expect(await engine.isLoaded)

        let deadline = ContinuousClock.now + .seconds(2)
        while await engine.isLoaded && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await !engine.isLoaded)

        // Subsequent highlight transparently reloads the JS context.
        let reloaded = await engine.spans("data Maybe a = Nothing | Just a", language: "haskell")
        #expect(!reloaded.isEmpty)
        #expect(await engine.isLoaded)
    }

    private func makeSolidPNG(width: Int, height: Int) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let data = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }
}
