import Foundation
import SwiftData
import Testing

@testable import Ochi

extension ClipStore {
    @discardableResult
    func captureAndVault(_ text: String, source: String = "test", now: Date = Date()) async throws -> UUID {
        try await upsert(.text(text), source: source, now: now)
        let id = try #require(try records().first { $0.previewText == text }?.id)
        try await vault(id)
        return id
    }
}

@Suite struct RetentionTests {
    private func image(secondsAgo: TimeInterval, bytes: Int64 = 100, favorite: Bool = false) -> Retention.Row {
        Retention.Row(
            id: UUID(),
            isFavorite: favorite,
            lastCopiedAt: Date(timeIntervalSince1970: 1_000_000 - secondsAgo),
            byteSize: bytes
        )
    }

    @Test func keepsEverythingWithinTheBudget() {
        let rows = (0..<3).map { image(secondsAgo: Double($0)) }
        #expect(Retention.idsToPrune(rows, budget: 300).isEmpty)
    }

    @Test func prunesOldestPastTheBudget() {
        let rows = (0..<5).map { image(secondsAgo: Double($0)) }
        #expect(Retention.idsToPrune(rows.shuffled(), budget: 300) == Set(rows.suffix(2).map(\.id)))
    }

    @Test func favoritesAreExemptAndUseNoBudget() {
        let starred = (0..<4).map { image(secondsAgo: Double($0), favorite: true) }
        let rolling = (0..<3).map { image(secondsAgo: Double($0) + 100) }
        #expect(Retention.idsToPrune(starred + rolling, budget: 300).isEmpty)
    }

    @Test func theNewestImageSurvivesEvenOverBudget() {
        let rows = [image(secondsAgo: 0, bytes: 900), image(secondsAgo: 1)]
        #expect(Retention.idsToPrune(rows, budget: 300) == [rows[1].id])
    }
}

@Suite struct ClipStoreTests {
    @Test func captureNeverVaults() async throws {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        let secret = ("sk-proj-" + "3kryFMT07elszGNU18fmtAHOV29gnuBIPW3")

        try await store.upsert(.text(secret), source: "test")
        try await store.upsert(.text(secret), source: "test")

        let records = try await store.records()
        #expect(records.count == 1)
        #expect(records.first?.vaultRef == nil)
        #expect(records.first?.previewText == secret)
        #expect(await vault.storeCallCount == 0)
    }

    @Test func vaultingByHandTakesThePlaintextOffTheRow() async throws {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        let passphrase = "correct horse battery staple"
        try await store.upsert(.text(passphrase), source: "test")
        let id = try #require(try await store.records().first?.id)

        #expect(try await store.vault(id))

        let record = try #require(try await store.records().first)
        #expect(record.previewText == ClipStore.vaultMask)
        #expect(try await vault.read(try #require(record.vaultRef)) == passphrase)
    }

    @Test func vaultingAnAlreadyVaultedRowDoesNothing() async throws {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        let id = try await store.captureAndVault(("sk-proj-" + "3kryFMT07elszGNU18fmtAHOV29gnuBIPW3"))

        #expect(try await store.vault(id) == false)
        #expect(await vault.storeCallCount == 1)
    }

    @Test func repeatCopyBumpsRecencyInsteadOfDuplicating() async throws {
        let store = try ClipStore.inMemory()
        let payload = ClipPayload.text("same")
        let first = Date(timeIntervalSince1970: 1_000)
        let second = Date(timeIntervalSince1970: 2_000)

        #expect(try await store.upsert(payload, source: "a", now: first) == true)
        #expect(try await store.upsert(payload, source: "a", now: second) == false)

        let records = try await store.records()
        #expect(records.count == 1)
        #expect(records[0].createdAt == first)
        #expect(records[0].lastCopiedAt == second)
    }

    @Test func sameCharactersInDifferentKindsAreDistinctRows() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.text("#FFFFFF"), source: "a")
        try await store.upsert(.color(hex: "#FFFFFF"), source: "a")
        #expect(try await store.records().count == 2)
    }

    @Test func wipeAllTakesFavoritesToo() async throws {
        // A stub vault: `wipeAll` also empties the Keychain, and the real one fails with
        // `errSecMissingEntitlement` because the test binary is not signed for a keychain access
        // group.
        let store = try ClipStore.inMemory(vault: StubSecretVault())
        try await store.upsert(.text("starred"), source: "a")
        try await store.upsert(.text("plain"), source: "a")
        let starred = try #require(try await store.records().first { $0.previewText == "starred" })
        try await store.setFavorite(starred.id, true)

        try await store.wipeAll()
        #expect(try await store.records().isEmpty)
    }

    @Test func wipeAllPreservesVaultSecretsByDefault() async throws {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        let secretID = try await store.captureAndVault(("sk-proj-" + "3kryFMT07elszGNU18fmtAHOV29gnuBIPW3"), source: "a")
        try await store.upsert(.text("plain"), source: "a")
        #expect(try await vault.count() == 1)

        try await store.wipeAll()

        let remaining = try await store.records()
        #expect(remaining.map(\.id) == [secretID])
        #expect(try await vault.count() == 1)
        #expect(await vault.removeAllCallCount == 0)

        try await store.wipeAll(includeVault: true)

        #expect(try await store.records().isEmpty)
        #expect(try await vault.count() == 0)
        #expect(await vault.removeAllCallCount == 1)
    }

    @Test func expiredSecretsAreDroppedOnLaunch() async throws {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        let stale = ("sk-proj-" + "3kryFMT07elszGNU18fmtAHOV29gnuBIPW3")
        let fresh = ("sk-ant-" + "api03-Xf2Qb7LmZr4tNvKcW9sYdEuHgJpA6BoT")
        let now = Date(timeIntervalSince1970: 1_000_000)
        let doomedID = try await store.captureAndVault(
            stale,
            source: "a",
            now: now.addingTimeInterval(-25 * 3600)
        )
        try await store.captureAndVault(fresh, source: "a", now: now.addingTimeInterval(-3600))
        try await store.upsert(.text("plain"), source: "a", now: now.addingTimeInterval(-90 * 3600))
        let doomed = try #require(try await store.records().first { $0.id == doomedID })
        let doomedRef = try #require(doomed.vaultRef)

        let swept = try await store.sweepExpiredSecrets(now: now)

        #expect(swept == [doomed.id])
        #expect(try await vault.count() == 1)
        #expect(await vault.removedRefs == [doomedRef])
        let remaining = try await store.records()
        #expect(remaining.count == 2)
        #expect(remaining.contains { $0.id == doomed.id } == false)
        #expect(remaining.contains { $0.previewText == "plain" })
    }

    @Test func anExpiryOfZeroKeepsSecretsForever() async throws {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        let secret = ("sk-proj-" + "3kryFMT07elszGNU18fmtAHOV29gnuBIPW3")
        let now = Date(timeIntervalSince1970: 1_000_000)
        try await store.captureAndVault(secret, source: "a", now: now.addingTimeInterval(-8_760 * 3600))
        try await store.setVaultExpiryHours(0)

        #expect(try await store.sweepExpiredSecrets(now: now).isEmpty)
        #expect(try await store.records().count == 1)
        #expect(try await vault.count() == 1)
    }

    @Test func erasingTheVaultTakesTheCardsToo() async throws {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        try await store.captureAndVault(("sk-proj-" + "3kryFMT07elszGNU18fmtAHOV29gnuBIPW3"), source: "a")
        try await store.upsert(.text("plain"), source: "a")

        let erased = try await store.eraseVault()

        #expect(erased.count == 1)
        #expect(try await vault.count() == 0)
        #expect(try await store.records().map(\.previewText) == ["plain"])
    }

    // MARK: Targeted and batched writes

    @Test func captureReportsTheRowItLandedIn() async throws {
        let store = try ClipStore.inMemory()
        let first = try await store.capture(.text("same"), source: "test")
        let again = try await store.capture(.text("same"), source: "test")
        #expect(first.isNew)
        #expect(!again.isNew)
        #expect(again.id == first.id)
    }

    @Test func vaultRefAnswersForOneRow() async throws {
        let vault = StubSecretVault()
        let store = try ClipStore.inMemory(vault: vault)
        try await store.upsert(.text("plain"), source: "test")
        let plain = try #require(try await store.records().first?.id)
        let vaulted = try await store.captureAndVault("sk-live-1234567890abcdef")

        #expect(try await store.vaultRef(for: plain) == nil)
        #expect(try await store.vaultRef(for: vaulted) == store.records().first { $0.id == vaulted }?.vaultRef)
        #expect(try await store.vaultRef(for: vaulted) != nil)
        #expect(try await store.vaultRef(for: UUID()) == nil)
    }

    @Test func batchedDeleteAndFavoriteTouchEveryId() async throws {
        let store = try ClipStore.inMemory()
        for text in ["a", "b", "c"] { try await store.upsert(.text(text), source: "test") }
        let ids = try await store.records().map(\.id)

        try await store.setFavorite(Array(ids.prefix(2)), true)
        #expect(try await store.records().filter(\.isFavorite).count == 2)

        try await store.delete(Array(ids.suffix(2)) + [UUID()])
        #expect(try await store.records().map(\.id) == [ids[0]])
    }

    @Test func anImageClipKeepsItsByteSize() async throws {
        let store = try ClipStore.inMemory()
        try await store.upsert(.image(data: Data(count: 64), type: "public.png"), source: "test", blobFilename: "shot.png")
        try await store.upsert(.text("words"), source: "test")
        let clips = try await store.records().map(Clip.init)

        #expect(clips.first { $0.kind == .image }?.byteSize == 64)
        #expect(clips.first { $0.kind == .text }?.byteSize == nil)
    }
}
