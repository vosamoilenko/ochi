import Foundation
import Testing

@testable import Ochi

@Suite("Clip editing")
struct ClipEditTests {
    private func store(vault: any SecretVaulting = StubSecretVault()) throws -> ClipStore {
        try ClipStore.inMemory(vault: vault)
    }

    @Test func unchangedTextIsANoOp() async throws {
        let store = try store()
        try await store.upsert(.text("hello"), source: "test")
        let before = try #require(await store.records().first)

        let outcome = try await store.setText(before.id, "hello")

        #expect(outcome == .unchanged)
        #expect(try await store.records().first == before)
    }

    @Test func editedHashMatchesAFreshTextPayload() async throws {
        let store = try store()
        try await store.upsert(.text("hello"), source: "test")
        let id = try #require(await store.records().first?.id)

        let outcome = try await store.setText(id, "goodbye")
        let edited = try #require(await store.records().first)

        #expect(outcome == .updated)
        #expect(edited.contentHash == ClipPayload.text("goodbye").contentHash)
    }

    @Test func aHashCollisionFoldsTheOtherRowIntoTheEditedOne() async throws {
        let store = try store()
        let alphaDate = Date(timeIntervalSince1970: 100)
        let betaDate = Date(timeIntervalSince1970: 200)
        try await store.upsert(.text("alpha"), source: "test", now: alphaDate)
        try await store.upsert(.text("beta"), source: "test", now: betaDate)
        let original = try await store.records()
        let alpha = try #require(original.first { $0.previewText == "alpha" })
        let beta = try #require(original.first { $0.previewText == "beta" })
        try await store.setFavorite(beta.id, true)

        let outcome = try await store.setText(alpha.id, "beta")
        let records = try await store.records()
        let survivor = try #require(records.first)

        #expect(outcome == .mergedWith(beta.id))
        #expect(records.count == 1)
        #expect(survivor.id == alpha.id)
        #expect(survivor.createdAt == alpha.createdAt)
        #expect(survivor.lastCopiedAt == alpha.lastCopiedAt)
        #expect(survivor.createdAt != beta.createdAt)
        #expect(survivor.lastCopiedAt != beta.lastCopiedAt)
        #expect(survivor.isFavorite)
        #expect(survivor.previewText == "beta")
    }

    @Test func aVaultedClipCannotBeEdited() async throws {
        let store = try store()
        try await store.upsert(.text("secret"), source: "test")
        let id = try #require(await store.records().first?.id)
        #expect(try await store.vault(id))
        let vaulted = try #require(await store.records().first)

        await #expect(throws: ClipStoreError.self) {
            try await store.setText(id, "anything")
        }

        let after = try #require(await store.records().first)
        #expect(after == vaulted)
        #expect(after.previewText == vaulted.previewText)
    }

    @Test func editingClearsEveryDerivedReading() async throws {
        let store = try store()
        try await store.upsert(.text("git rebase -i main"), source: "test")
        let id = try #require(await store.records().first?.id)
        let drain = RefinementDrain(
            refiner: CodeDetectRefiner(tuning: CodeSettings().tuning),
            store: store,
            isEnabled: true
        )
        await drain.kick()
        await drain.settle()
        let refined = try #require(await store.records().first)
        #expect(refined.kind == .code)
        #expect(refined.isRefined(by: CodeDetectRefiner.stampKey))

        #expect(try await store.setText(id, "totally different plain sentence") == .updated)
        let edited = try #require(await store.records().first)

        #expect(!edited.isRefined(by: CodeDetectRefiner.stampKey))
        #expect(edited.refinedAt.isEmpty)
        #expect(edited.codeLanguage == nil)
    }

    @Test func anEditedCodeClipStaysACodeCardUntilTheRefinerSaysOtherwise() async throws {
        let store = try store()
        try await store.upsert(.text("git rebase -i main"), source: "test")
        let id = try #require(await store.records().first?.id)
        try await drain(store).settle()
        #expect(try await store.records().first?.kind == .code)

        #expect(try await store.setText(id, "let updated = 1\nprint(updated)") == .updated)

        #expect(try await store.records().first?.kind == .code)
    }

    @Test func aCodeClipEditedIntoProseIsDemotedOnTheReRun() async throws {
        let store = try store()
        try await store.upsert(.text("git rebase -i main"), source: "test")
        let id = try #require(await store.records().first?.id)
        try await drain(store).settle()
        #expect(try await store.records().first?.kind == .code)

        _ = try await store.setText(id, "A perfectly ordinary sentence about nothing at all.")
        try await drain(store).settle()

        let corrected = try #require(await store.records().first)
        #expect(corrected.kind == .text)
        #expect(corrected.codeLanguage == nil)
        #expect(corrected.isRefined(by: CodeDetectRefiner.stampKey))
    }

    private func drain(_ store: ClipStore) async -> RefinementDrain {
        let drain = RefinementDrain(
            refiner: CodeDetectRefiner(tuning: CodeSettings().tuning),
            store: store,
            isEnabled: true
        )
        await drain.kick()
        return drain
    }
}

@MainActor
@Suite("Editing a clip in the pane")
struct PaneEditTests {
    private func clip(
        _ text: String = "let x = 1",
        kind: ClipKind = .code,
        vaulted: Bool = false
    ) -> Clip {
        Clip(
            id: UUID(),
            kind: kind,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.apple.dt.Xcode",
            text: text,
            isVaulted: vaulted
        )
    }

    private func reading(_ clip: Clip) -> AppModel {
        let model = AppModel(clips: [clip], startExpanded: true)
        model.send(.hover(clip.id))
        return model
    }

    // MARK: Getting in

    @Test func enteringEditModeSeedsTheDraftFromTheClipsText() {
        let clip = clip("let x = 1")
        let model = reading(clip)

        model.beginEditing()

        #expect(model.state.isEditing)
        #expect(model.editSession?.clipID == clip.id)
        #expect(model.editSession?.baseline == "let x = 1")
        #expect(model.editSession?.draft == "let x = 1")
        #expect(!model.state.isEditDirty)
    }

    @Test func aVaultedClipCannotEnterEditMode() {
        let clip = clip("••••••", kind: .text, vaulted: true)
        let model = reading(clip)

        model.beginEditing()

        #expect(!model.state.isEditing)
        #expect(model.editSession == nil)
    }

    @Test func editingOpensTheContentPane() {
        let clip = clip()
        let model = AppModel(clips: [clip], startExpanded: true)
        model.send(.hover(clip.id))

        model.beginEditing()

        #expect(model.state.isEditing)
        #expect(model.state.bottomPane == .content)
        #expect(model.editSession?.clipID == clip.id)
    }

    @Test func aClipWithNoEditorOpensNothing() {
        let clip = clip("••••••", kind: .text, vaulted: true)
        let model = AppModel(clips: [clip], startExpanded: true)
        model.send(.hover(clip.id))

        model.beginEditing()

        #expect(model.state.bottomPane == nil)
        #expect(!model.state.isEditing)
    }

    // MARK: Getting out

    @Test func commandSPersistsTheDraft() {
        let clip = clip("let x = 1")
        let model = reading(clip)
        model.beginEditing()
        model.typed("let x = 2")

        model.saveEdit()

        #expect(model.clips.first?.text == "let x = 2")
        #expect(!model.state.isEditing)
        #expect(model.editSession == nil)
    }

    @Test func escapeTwiceOnADirtyDraftDiscardsIt() {
        let clip = clip("let x = 1")
        let model = reading(clip)
        model.beginEditing()
        model.typed("let x = 2")
        #expect(model.state.isEditDirty)

        model.send(.escape)
        #expect(model.state.isConfirmingDiscard)
        #expect(model.state.isEditing)
        #expect(model.clips.first?.text == "let x = 1")

        model.send(.escape)
        #expect(!model.state.isEditing)
        #expect(model.editSession == nil)
        #expect(model.clips.first?.text == "let x = 1")
        #expect(model.state.bottomPane == nil)
    }

    @Test func escapeOnACleanDraftLeavesImmediately() {
        let model = reading(clip())
        model.beginEditing()

        model.send(.escape)

        #expect(!model.state.isEditing)
        #expect(!model.state.isConfirmingDiscard)
    }

    @Test func typingBackToTheOriginalTakesTheQuestionAway() {
        let model = reading(clip("let x = 1"))
        model.beginEditing()
        model.typed("let x = 2")
        model.send(.escape)
        #expect(model.state.isConfirmingDiscard)

        model.typed("let x = 1")

        #expect(!model.state.isEditDirty)
        #expect(!model.state.isConfirmingDiscard)
    }

    @Test func cancellingDropsTheDraftAndLeavesTheClipAlone() {
        let model = reading(clip("let x = 1"))
        model.beginEditing()
        model.typed("let x = 2")

        model.send(.cancelEdit)

        #expect(!model.state.isEditing)
        #expect(model.editSession == nil)
        #expect(model.clips.first?.text == "let x = 1")
    }

    @Test func closingTheSlabOrThePanelDropsTheDraft() {
        for exit in [PanelAction.toggleVault, .dismiss] {
            let model = reading(clip("let x = 1"))
            model.beginEditing()
            model.typed("let x = 2")

            model.send(exit)

            #expect(!model.state.isEditing)
            #expect(model.editSession == nil)
            #expect(model.clips.first?.text == "let x = 1")
        }
    }

    // MARK: Which clip

    @Test func theSessionStaysOnItsClipWhenTheCursorMoves() {
        let first = clip("let x = 1")
        let second = clip("let y = 2")
        let model = AppModel(clips: [first, second], startExpanded: true)
        model.send(.hover(first.id))
        model.beginEditing()
        model.typed("let x = 3")

        model.send(.hover(second.id))
        model.saveEdit()

        #expect(model.clips.first { $0.id == first.id }?.text == "let x = 3")
        #expect(model.clips.first { $0.id == second.id }?.text == "let y = 2")
    }
}

@MainActor
@Suite("Editing a clip somewhere else")
struct PaneExternalEditTests {
    private func scratchDirectory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-paneedit-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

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

    private func clip(_ text: String) -> Clip {
        Clip(
            id: UUID(),
            kind: .code,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.apple.dt.Xcode",
            text: text
        )
    }

    @Test func aSaveInTheOtherEditorReachesTheClip() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = clip("let x = 1")
        let model = AppModel(clips: [clip], startExpanded: true)

        model.openInExternalEditor(clip, directory: directory, open: { _ in true })
        let url = try #require(model.externalEdit?.url)
        #expect(model.externalEditClipID == clip.id)

        try Data("let x = 2".utf8).write(to: url)

        #expect(await wait { model.clips.first?.text == "let x = 2" })
        model.endExternalEdit()
    }

    /// Asserted on identity, not URL: `ClipFile` names by the second, so two sessions opened in the
    /// same tick share a path.
    @Test func openingASecondSessionEndsTheFirst() throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = clip("let x = 1")
        let second = clip("let y = 2")
        let model = AppModel(clips: [first, second], startExpanded: true)

        model.openInExternalEditor(first, directory: directory, open: { _ in true })
        let firstSession = try #require(model.externalEdit)

        model.openInExternalEditor(second, directory: directory, open: { _ in true })

        #expect(model.externalEditClipID == second.id)
        #expect(model.externalEdit !== firstSession)
        model.endExternalEdit()
    }

    @Test func endingASessionTakesTheFileBack() throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = clip("let x = 1")
        let model = AppModel(clips: [clip], startExpanded: true)

        model.openInExternalEditor(clip, directory: directory, open: { _ in true })
        let url = try #require(model.externalEdit?.url)
        #expect(FileManager.default.fileExists(atPath: url.path))

        model.endExternalEdit()

        #expect(model.externalEdit == nil)
        #expect(model.externalEditClipID == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func deletingTheClipEndsTheSession() throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = clip("let x = 1")
        let model = AppModel(clips: [clip], startExpanded: true)
        model.openInExternalEditor(clip, directory: directory, open: { _ in true })
        let url = try #require(model.externalEdit?.url)

        model.delete(clip.id)

        #expect(model.externalEdit == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aVaultedClipIsNeverWrittenOut() {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var clip = clip("••••••")
        clip.isVaulted = true
        let model = AppModel(clips: [clip], startExpanded: true)

        model.openInExternalEditor(clip, directory: directory, open: { _ in true })

        #expect(model.externalEdit == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
