import AppKit
import Foundation
import Testing

@testable import Ochi

@MainActor
struct ShelfInvalidationTests {
    private func clips(_ count: Int = 4) -> [Clip] {
        (0..<count).map { index in
            Clip(
                id: UUID(),
                kind: .text,
                createdAt: Date(timeIntervalSince1970: 10_000 - Double(index)),
                isFavorite: false,
                sourceBundleID: "com.apple.dt.Xcode",
                text: "clip \(index)"
            )
        }
    }

    // MARK: - the ungated mirrors

    @Test func theExpandedMirrorTracksThePanel() {
        let model = AppModel(clips: clips())
        #expect(model.isExpanded == false)

        model.send(.hotkey)
        #expect(model.isExpanded == model.state.isExpanded)
        #expect(model.isExpanded)

        model.send(.dismiss)
        #expect(model.isExpanded == model.state.isExpanded)
        #expect(model.isExpanded == false)
    }

    @Test func theCaretMirrorsAgreeWithTheReducer() {
        let model = AppModel(clips: clips())
        model.send(.hotkey)

        model.send(.moveSelection(.next))
        #expect(model.cursorClipID == model.state.cursorClipID)
        #expect(model.lastInput == model.state.lastInput)
        #expect(model.lastInput == .keyboard)

        let hovered = try? #require(model.visibleClips.last?.id)
        model.send(.hover(hovered))
        #expect(model.lastInput == model.state.lastInput)
        #expect(model.lastInput == .pointer)
        #expect(model.cursorClipID == model.state.cursorClipID)
        #expect(model.cursorClipID == hovered)
    }

    @Test func hoveringChangesNoMirrorButTheCaret() {
        let model = AppModel(clips: clips())
        model.send(.hotkey)
        // The hotkey seeds the caret, so the first hover flips `lastInput`; take that flip before
        // measuring.
        model.send(.hover(model.visibleClips.first?.id))
        let expanded = model.isExpanded
        let input = model.lastInput
        let gathered = model.gatheredIDs

        for clip in model.visibleClips {
            model.send(.hover(clip.id))
        }
        let last = model.visibleClips.last?.id

        #expect(model.isExpanded == expanded)
        #expect(model.lastInput == input)
        #expect(model.lastInput == .pointer)
        #expect(model.gatheredIDs == gathered)
        #expect(model.cursorClipID == last, "the caret follows the pointer — that is its job")
    }

    // MARK: - tile equality

    @Test func twoTilesForTheSameClipAreEqualHoweverMuchTimeHasPassed() {
        let model = AppModel(clips: clips())
        let clip = try? #require(model.visibleClips.first)
        let shelf = ShelfSettings()

        let tile = ClipTile(clip: clip!, shelf: shelf, model: model)
        let later = ClipTile(clip: clip!, shelf: shelf, model: model)

        #expect(tile == later)
    }

    @Test func aTileWhoseClipChangedIsUnequal() {
        let model = AppModel(clips: clips())
        let clip = try? #require(model.visibleClips.first)
        let shelf = ShelfSettings()
        var edited = clip!
        edited.text = "something else entirely"

        #expect(ClipTile(clip: clip!, shelf: shelf, model: model)
            != ClipTile(clip: edited, shelf: shelf, model: model))
    }

    @Test func activeFilterMirrorTracksFilterWithoutHoverChurn() {
        let model = AppModel(clips: clips())
        #expect(model.activeFilter == .recent)
        model.send(.hotkey)
        model.send(.hover(model.visibleClips.first?.id))
        #expect(model.activeFilter == .recent)

        model.send(.select(.favorites))
        #expect(model.activeFilter == .favorites)
    }

    @Test func thumbnailCacheEvictsLeastRecentlyUsedPastLimit() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "ochi-thumb-lru-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let blobs = try BlobStore(root: dir)
        let cache = ThumbnailCache(blobs: blobs, maxEntries: 3, maxBytes: 100 * 1_048_576)

        // 1x1 valid PNG
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 4, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 32, bitsPerPixel: 32
        )!
        let png = rep.representation(using: .png, properties: [:])!

        var names: [String] = []
        for _ in 0..<5 {
            names.append(try await blobs.store(imageData: png, type: "public.png"))
        }

        for name in names {
            _ = await cache.load(name)
        }
        #expect(cache.cachedCount == 3)
        #expect(cache.cached(names[0]) == nil)
        #expect(cache.cached(names[1]) == nil)
        #expect(cache.cached(names[4]) != nil)
        // Aspect ratio survives eviction so card layout never jumps.
        #expect(cache.aspect(names[0]) == 2.0)
    }
}
