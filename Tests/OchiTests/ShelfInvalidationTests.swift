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

    @Test func searchNeedleUnicodePrefilterPreservesExactSemantics() {
        let mixed = Clip.SearchNeedle("café_résumé")!
        #expect(mixed.matches("Draft CAFÉ_RÉSUMÉ v2"))
        #expect(mixed.matches("Draft cafe\u{0301}_re\u{0301}sume\u{0301} v2"))
        #expect(!mixed.matches("Screenshot — 1920x1080"))
        #expect(!mixed.matches("plain ascii text"))

        let cjk = Clip.SearchNeedle("日本語")!
        #expect(cjk.matches("hello 日本語 world"))
        #expect(!cjk.matches("hello world"))

        // Kelvin sign (U+212A) and long s (U+017F) fold to ASCII k/s under Foundation caseInsensitive;
        // ensure the prefilter never skips them.
        let withK = Clip.SearchNeedle("k\u{00E9}")!
        #expect(withK.matches("\u{212A}\u{00E9}"))
    }

    @Test func clipStoreWarmCachePendingMatchesColdBehaviour() async throws {
        let store = try ClipStore.inMemory()
        let t0 = Date(timeIntervalSince1970: 1_000)
        for i in 0..<6 {
            _ = try await store.capture(
                .text("clip \(i)"),
                source: "test",
                now: t0.addingTimeInterval(Double(i))
            )
        }
        // Warm recordCache via records().
        let all = try await store.records()
        #expect(all.count == 6)

        let first = try await store.pending(kinds: [.text], key: "k1", blockedBy: [], limit: 2)
        #expect(first.count == 2)
        #expect(first.map(\.previewText) == ["clip 5", "clip 4"])

        // Apply stamp to first batch; next pending must return the remaining unstamped rows.
        for rec in first {
            _ = try await store.apply(ClipPatch(id: rec.id), key: "k1", claimed: [.text])
        }
        let second = try await store.pending(kinds: [.text], key: "k1", blockedBy: [], limit: 10)
        #expect(second.count == 4)
        #expect(second.map(\.previewText) == ["clip 3", "clip 2", "clip 1", "clip 0"])
    }
}
