import AppKit
import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite("Merge selected clips") struct MergeTests {
    /// Never `.general`: these run alongside a real clipboard.
    private func service() -> PasteService {
        let pasteboard = NSPasteboard(name: .init("NotchClipboardTests.merge.\(UUID().uuidString)"))
        pasteboard.clearContents()
        return PasteService(blobs: nil, pasteboard: pasteboard, markOwnWrite: { _ in })
    }

    private func model(_ texts: [String], store: ClipStore) async throws -> AppModel {
        let base = Date(timeIntervalSince1970: 1_000_000)
        for (offset, text) in texts.enumerated() {
            try await store.upsert(.text(text), source: "test", now: base + Double(offset))
        }
        let model = AppModel(store: store, startExpanded: true)
        model.attach(paste: service())
        await model.refresh()
        return model
    }

    private func shelfTexts(_ model: AppModel) -> [String] {
        model.clips.compactMap(\.text)
    }

    private func gather(_ model: AppModel, _ clips: [Clip]) {
        for clip in clips { model.send(.toggleSelection(clip.id)) }
    }

    // MARK: The blob

    @Test func theMergedTextIsWhatTheSameSetWouldPaste() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two", "three"], store: store)
        gather(model, model.clips)

        model.mergeSelected()
        await model.settleMergeWork()

        #expect(shelfTexts(model).first == "one\ntwo\nthree")
    }

    @Test func aSetWithNoReadableTextWritesNothing() async {
        #expect(await service().text(batch: []) == nil)
    }

    // MARK: What happens to the sources

    @Test func theSourcesAreConsumedByDefault() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)
        gather(model, model.clips)

        model.mergeSelected()
        await model.settleMergeWork()

        #expect(shelfTexts(model) == ["one\ntwo"])
    }

    @Test func theKeepingReadingLeavesTheSourcesOnTheShelf() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)
        gather(model, model.clips)

        model.mergeSelected(keepingSources: true)
        await model.settleMergeWork()

        #expect(shelfTexts(model) == ["one\ntwo", "two", "one"])
    }

    @Test func undoBringsConsumedSourcesBack() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)
        gather(model, model.clips)

        model.mergeSelected()
        await model.settleMergeWork()

        model.undo()
        await model.settleUndoWork()

        #expect(Set(shelfTexts(model)) == ["one\ntwo", "one", "two"])
    }

    @Test func theSelectionIsReleasedAfterwards() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)
        gather(model, model.clips)

        model.mergeSelected()
        await model.settleMergeWork()

        #expect(model.state.selection.isEmpty)
    }

    // MARK: Declining

    @Test func fewerThanTwoIsRefusedOutLoud() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)

        model.mergeSelected()
        await model.settleMergeWork()
        #expect(model.selectionNotice == AppModel.mergeNoticeText)
        #expect(shelfTexts(model) == ["two", "one"])

        gather(model, [model.clips[0]])
        model.mergeSelected()
        await model.settleMergeWork()
        #expect(model.selectionNotice == AppModel.mergeNoticeText)
        #expect(shelfTexts(model) == ["two", "one"])
    }

    @Test func theNoticeDoesNotOutliveTheNextAction() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)

        model.mergeSelected()
        await model.settleMergeWork()
        #expect(model.selectionNotice != nil)

        model.send(.toggleSelection(model.clips[0].id))
        #expect(model.selectionNotice == nil)
    }

    @Test func mergingTheSameSetTwiceKeepsOneMergedClip() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)

        gather(model, model.clips.filter { $0.text != "one\ntwo" })
        model.mergeSelected(keepingSources: true)
        await model.settleMergeWork()

        gather(model, model.clips.filter { $0.text != "one\ntwo" })
        model.mergeSelected(keepingSources: true)
        await model.settleMergeWork()

        #expect(shelfTexts(model).filter { $0 == "one\ntwo" }.count == 1)
    }

    @Test func aMergeThatLandsOnASourceKeepsIt() async throws {
        let store = try ClipStore.inMemory()
        let base = Date(timeIntervalSince1970: 1_000_000)
        try await store.upsert(.image(data: Data([1, 2, 3]), type: "public.png"), source: "test", now: base)
        let model = try await model(["hello"], store: store)
        gather(model, model.clips)
        #expect(model.state.selection.count == 2)

        model.mergeSelected()
        await model.settleMergeWork()

        #expect(model.clips.map(\.text) == ["hello"])
        #expect(try await store.records().map(\.previewText) == ["hello"])
    }
}
