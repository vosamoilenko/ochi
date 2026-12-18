import Foundation
import Testing

@testable import Ochi

/// The test conformer, not the Keychain: an unsigned test binary changes identity between builds.
@Suite struct SecretVaultTests {
    @Test func storesReadsCountsAndRemovesPlaintext() async throws {
        let vault = StubSecretVault()
        let clipID = UUID()
        let ref = try await vault.store("secret", for: clipID)

        #expect(try await vault.read(ref) == "secret")
        #expect(try await vault.count() == 1)
        #expect(await vault.storedClipIDs == [clipID])

        try await vault.remove(ref)
        #expect(try await vault.read(ref) == nil)
        #expect(try await vault.count() == 0)
        #expect(await vault.removedRefs == [ref])
    }

    @Test func theSameSecretStoredTwiceGetsDistinctRefs() async throws {
        let vault = StubSecretVault()
        let id = UUID()

        let first = try await vault.store("same", for: id)
        let second = try await vault.store("same", for: id)

        #expect(first != second)
        #expect(try await vault.count() == 2)
    }

    @Test func removingAMissingRefIsHarmlessAndRemoveAllEmptiesTheVault() async throws {
        let vault = StubSecretVault()
        try await vault.remove("missing")
        _ = try await vault.store("first", for: UUID())
        _ = try await vault.store("second", for: UUID())

        try await vault.removeAll()

        #expect(try await vault.count() == 0)
        #expect(await vault.removeCallCount == 1)
        #expect(await vault.removeAllCallCount == 1)
    }

    @Test func aRequestedReadFailureHappensOnceAndCountsTheAttempt() async throws {
        let vault = StubSecretVault()
        let ref = try await vault.store("secret", for: UUID())
        await vault.setFailNextRead()

        do {
            _ = try await vault.read(ref)
            Issue.record("expected the requested vault read failure")
        } catch {
            #expect(error is StubSecretVault.Failure)
        }

        #expect(try await vault.read(ref) == "secret")
        #expect(await vault.readCallCount == 2)
        #expect(await vault.failNextRead == false)
    }

    @Test func vaultErrorsExplainTheFailure() {
        #expect(VaultError.encodingFailed.description.contains("UTF-8"))
        #expect(VaultError.decodingFailed.description.contains("UTF-8"))
        #expect(VaultError.unexpectedResult.description.contains("unexpected"))
        #expect(VaultError.unexpectedStatus(-50).description.contains("-50"))
    }
}
