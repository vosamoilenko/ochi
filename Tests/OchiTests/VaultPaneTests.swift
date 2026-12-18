import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite struct VaultPaneTests {
    private let secret = ("sk-proj-" + "3kryFMT07elszGNU18fmtAHOV29gnuBIPW3")

    private func stored() async throws -> (ClipStore, StubSecretVault) {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        try await store.captureAndVault(secret, source: "com.apple.Terminal")
        return (store, vault)
    }

    // MARK: The listing

    @Test func aVaultedRowListsAttachedToItsClip() async throws {
        let (store, _) = try await stored()

        let inventory = try await store.vaultInventory()
        let entry = try #require(inventory.first)

        #expect(inventory.count == 1)
        #expect(entry.isOrphan == false)
        #expect(entry.clipID == (try #require(await store.records().first).id))
        #expect(entry.sourceBundleID == "com.apple.Terminal")
    }

    @Test func anItemNoRowNamesListsAsAnOrphan() async throws {
        let (store, vault) = try await stored()
        _ = try await vault.store("sk-orphaned-0000", for: UUID())

        let inventory = try await store.vaultInventory()
        let orphans = inventory.filter(\.isOrphan)

        #expect(inventory.count == 2)
        #expect(orphans.count == 1)
        #expect(orphans.first?.mask == nil)
        #expect(orphans.first?.clipID == nil)
    }

    @Test func theListingCarriesTheMaskAndNeverThePlaintext() async throws {
        let (store, _) = try await stored()

        let entry = try #require(try await store.vaultInventory().first)

        #expect(entry.mask == ClipStore.vaultMask)
    }

    @Test func anErasedVaultListsNothing() async throws {
        let (store, _) = try await stored()
        try await store.eraseVault()

        #expect(try await store.vaultInventory().isEmpty)
    }

    // MARK: Deleting a row

    @Test func deletingARowTakesItsKeychainItemAndItsClip() async throws {
        let (store, vault) = try await stored()
        let entry = try #require(try await store.vaultInventory().first)

        let deleted = try await store.deleteVaultEntry(ref: entry.entry.ref)

        let remaining = try await vault.count()
        #expect(deleted == entry.clipID)
        #expect(try await store.vaultInventory().isEmpty)
        #expect(remaining == 0)
        let rows = try await store.records()
        #expect(rows.isEmpty)
    }

    @Test func deletingAnOrphanTakesTheItemAndLeavesTheShelfAlone() async throws {
        let (store, vault) = try await stored()
        let ref = try await vault.store("sk-orphaned-0000", for: UUID())

        let deleted = try await store.deleteVaultEntry(ref: ref)

        #expect(deleted == nil)
        let inventory = try await store.vaultInventory()
        #expect(inventory.count == 1)
        #expect(inventory.contains { $0.isOrphan } == false)
        let rows = try await store.records()
        #expect(rows.count == 1)
    }

    // MARK: The question the trash asks

    @Test func theTrashArmsTheStripsQuestionAndDeletesNothing() async throws {
        let (store, vault) = try await stored()
        let model = AppModel(store: store, startExpanded: true)
        let entry = try #require(try await store.vaultInventory().first)

        model.requestVaultDelete(entry)

        #expect(model.isConfirmingDelete)
        #expect(model.pendingDeleteQuestion?.contains("clip") == true)
        #expect(model.isPendingVaultDelete(entry))
        let held = try await vault.count()
        #expect(held == 1)
    }

    @Test func anOrphansQuestionNamesNoClip() async throws {
        let (store, vault) = try await stored()
        let ref = try await vault.store("sk-orphaned-0000", for: UUID())
        let model = AppModel(store: store, startExpanded: true)
        let orphan = try #require(try await store.vaultInventory().first { $0.entry.ref == ref })

        model.requestVaultDelete(orphan)

        #expect(model.pendingDeleteQuestion == "Delete this orphaned secret?")
    }

    @Test func cancellingTheQuestionLeavesTheItemAlone() async throws {
        let (store, vault) = try await stored()
        let model = AppModel(store: store, startExpanded: true)
        let entry = try #require(try await store.vaultInventory().first)
        model.requestVaultDelete(entry)

        model.cancelPendingDelete()

        #expect(model.isConfirmingDelete == false)
        #expect(model.pendingDeleteQuestion == nil)
        let held = try await vault.count()
        #expect(held == 1)
    }

    @Test func theVaultsQuestionReplacesAClipBatchsQuestion() async throws {
        let (store, _) = try await stored()
        let model = AppModel(store: store, startExpanded: true)
        let clips = (0..<3).map {
            Clip(
                id: UUID(),
                kind: .text,
                createdAt: Date(),
                isFavorite: false,
                sourceBundleID: "com.apple.dt.Xcode",
                text: "clip \($0)"
            )
        }
        model.requestDelete(clips)
        #expect(model.pendingDeleteCount == 3)

        let entry = try #require(try await store.vaultInventory().first)
        model.requestVaultDelete(entry)

        #expect(model.pendingDeleteCount == nil)
        #expect(model.pendingDeleteQuestion?.contains("clips?") == false)
    }

    @Test func closingThePaneCancelsTheQuestion() async throws {
        let (store, _) = try await stored()
        let model = AppModel(store: store, startExpanded: true)
        let entry = try #require(try await store.vaultInventory().first)
        model.requestVaultDelete(entry)

        model.closeVault()

        #expect(model.isConfirmingDelete == false)
    }

    // MARK: Revealing a row

    @Test func aPaneRowRevealsThroughTheSameStateACardDoes() async throws {
        let vault = StubSecretVault()
        let ref = try await vault.store(secret, for: UUID())
        let id = try #require(RevealState.revealID(forVaultRef: ref))
        let state = RevealState(vault: vault, requiresAuth: { false }, authenticate: { _ in true })
        state.lifetime = .seconds(600)
        state.adopt(vaultReferences: [id: ref])

        await state.reveal(clipID: id)

        #expect(state.isRevealed(id))
        #expect(state.text(for: id) == secret)
    }

    @Test func aCancelledPromptLeavesAPaneRowBlurred() async throws {
        let vault = StubSecretVault()
        let ref = try await vault.store(secret, for: UUID())
        let id = try #require(RevealState.revealID(forVaultRef: ref))
        let state = RevealState(vault: vault, requiresAuth: { true }, authenticate: { _ in false })
        state.adopt(vaultReferences: [id: ref])

        await state.reveal(clipID: id)

        #expect(state.isRevealed(id) == false)
        #expect(state.text(for: id) == nil)
    }

    @Test func pruningTheHistoryLeavesAPaneRowRevealed() async throws {
        let vault = StubSecretVault()
        let ref = try await vault.store(secret, for: UUID())
        let id = try #require(RevealState.revealID(forVaultRef: ref))
        let state = RevealState(vault: vault, requiresAuth: { false }, authenticate: { _ in true })
        state.lifetime = .seconds(600)
        state.adopt(vaultReferences: [id: ref])
        await state.reveal(clipID: id)

        state.prune(keeping: [])

        #expect(state.isRevealed(id))
    }

    @Test func closingThePaneForgetsWhatItRevealed() async throws {
        let vault = StubSecretVault()
        let ref = try await vault.store(secret, for: UUID())
        let id = try #require(RevealState.revealID(forVaultRef: ref))
        let state = RevealState(vault: vault, requiresAuth: { false }, authenticate: { _ in true })
        state.lifetime = .seconds(600)
        state.adopt(vaultReferences: [id: ref])
        await state.reveal(clipID: id)

        state.clearVaultReferences()

        #expect(state.isRevealed(id) == false)
        await state.reveal(clipID: id)
        #expect(state.isRevealed(id) == false)
    }

    // MARK: The panel around it

    @Test func theLockOpensAndClosesThePane() {
        var state = PanelState(presentation: .expanded)

        state = reduce(state, .toggleVault)
        #expect(state.isShowingVault)

        state = reduce(state, .toggleVault)
        #expect(state.isShowingVault == false)
    }

    @Test func acollapsingPanelClosesTheVault() {
        var state = PanelState(presentation: .expanded)
        state = reduce(state, .toggleVault)

        state = reduce(state, .dismiss)

        #expect(state.isShowingVault == false)
    }

    @Test func theOpenSlabMakesTheWindowTallerButNotTheShell() {
        let preferences = Preferences.shared
        let closed = preferences.expandedHeight(showingBottomPane: false)
        let open = preferences.expandedHeight(showingBottomPane: true)

        #expect(
            open - closed == Token.Metric.shelfToBottomPane + Token.Metric.bottomPaneHeight
        )
        #expect(preferences.shellHeight == closed)
    }
}
