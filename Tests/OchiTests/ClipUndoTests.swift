import Foundation
import Testing

@testable import Ochi

/// `AppModel.delete` updates the shelf locally and the store catches up asynchronously, so every
/// assertion runs after `settleUndoWork()`.
@MainActor
@Suite("Undo a clip delete") struct ClipUndoTests {
    private func model(_ texts: [String], store: ClipStore) async throws -> AppModel {
        let base = Date(timeIntervalSince1970: 1_000_000)
        for (offset, text) in texts.enumerated() {
            try await store.upsert(.text(text), source: "test", now: base + Double(offset))
        }
        let model = AppModel(store: store, startExpanded: true)
        await model.refresh()
        return model
    }

    private func shelfTexts(_ model: AppModel) -> [String] {
        model.clips.compactMap(\.text)
    }

    // MARK: One card

    @Test func undoBringsADeletedClipBack() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two", "three"], store: store)
        let doomed = try #require(model.clips.first { $0.text == "two" })

        model.delete(doomed.id)
        await model.settleUndoWork()
        #expect(shelfTexts(model) == ["three", "one"])

        model.undo()
        await model.settleUndoWork()
        #expect(shelfTexts(model) == ["three", "two", "one"])
    }

    @Test func restoredClipKeepsItsShelfPositionAndItsIdentity() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two", "three"], store: store)
        let doomed = try #require(model.clips.first { $0.text == "two" })

        model.delete(doomed.id)
        await model.settleUndoWork()
        model.undo()
        await model.settleUndoWork()

        #expect(model.clips.map(\.id).firstIndex(of: doomed.id) == 1)
        #expect(model.clips.first?.text == "three")
    }

    // MARK: A batch

    @Test func undoBringsAWholeBatchBack() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two", "three", "four"], store: store)
        let doomed = model.clips.filter { $0.text != "four" }.map(\.id)

        model.delete(doomed)
        await model.settleUndoWork()
        #expect(shelfTexts(model) == ["four"])
        #expect(model.undoStack.entries.count == 1)

        model.undo()
        await model.settleUndoWork()
        #expect(shelfTexts(model) == ["four", "three", "two", "one"])
        #expect(model.undoStack.isEmpty)
    }

    // MARK: What never reaches the stack

    @Test func aFavoriteFilteredOutOfTheDeleteIsNotCaptured() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)
        let starred = try #require(model.clips.first { $0.text == "two" })
        model.toggleFavorite(starred.id)

        model.delete(model.clips.map(\.id))
        await model.settleUndoWork()

        #expect(shelfTexts(model) == ["two"])
        let entry = try #require(model.undoStack.entries.first)
        #expect(model.undoStack.entries.count == 1)
        #expect(entry.snapshots.map(\.previewText) == ["one"])
    }

    @Test func deletingOnlyFavoritesCapturesNothing() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one"], store: store)
        let starred = try #require(model.clips.first)
        model.toggleFavorite(starred.id)

        model.delete([starred.id])
        await model.settleUndoWork()

        #expect(model.undoStack.isEmpty)
        #expect(shelfTexts(model) == ["one"])
    }

    // MARK: Nothing to undo

    @Test func undoOnAnEmptyStackIsANoOp() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)

        model.undo()
        await model.settleUndoWork()

        #expect(model.undoStack.isEmpty)
        #expect(shelfTexts(model) == ["two", "one"])
    }

    @Test func undoingTwiceStopsAtTheBottomOfTheStack() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)
        let doomed = try #require(model.clips.first { $0.text == "one" })

        model.delete(doomed.id)
        await model.settleUndoWork()
        model.undo()
        await model.settleUndoWork()
        model.undo()
        await model.settleUndoWork()

        #expect(shelfTexts(model) == ["two", "one"])
    }

    // MARK: The blob keep set

    @Test func theUndoStackHoldsTheDeletedImagesBlob() async throws {
        let store = try ClipStore.inMemory()
        let stamp = Date(timeIntervalSince1970: 1_000_000)
        try await store.upsert(
            .image(data: Data(repeating: 7, count: 64), type: "png"),
            source: "test",
            blobFilename: "shot.png",
            now: stamp
        )
        let model = AppModel(store: store, startExpanded: true)
        await model.refresh()
        let doomed = try #require(model.clips.first)

        model.delete(doomed.id)
        await model.settleUndoWork()

        #expect(model.undoStack.blobFilenames == ["shot.png"])
        #expect(model.undoStack.heldBytes == 64)
        #expect(try await store.liveBlobFilenames().isEmpty)
    }

    @Test func wipeAllDataDropsTheUndoHistory() async throws {
        let store = try ClipStore.inMemory()
        let model = try await model(["one", "two"], store: store)
        let doomed = try #require(model.clips.first { $0.text == "one" })

        model.delete(doomed.id)
        await model.settleUndoWork()
        #expect(!model.undoStack.isEmpty)

        await model.wipeAllData()
        #expect(model.undoStack.isEmpty)
        #expect(model.clips.isEmpty)
    }
}
