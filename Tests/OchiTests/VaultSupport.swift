import Foundation

@testable import Ochi

/// In-memory, so tests never touch the Keychain: an unsigned test binary changes identity between
/// builds.
actor StubSecretVault: SecretVaulting {
    enum Failure: Error {
        case requested
    }

    private var plaintextByRef: [String: String] = [:]
    private var createdAtByRef: [String: Date] = [:]
    /// A counter, because wall-clock dates of items stored in a row would tie.
    private var tick = 0.0

    private(set) var storeCallCount = 0
    private(set) var readCallCount = 0
    private(set) var removeCallCount = 0
    private(set) var removeAllCallCount = 0
    private(set) var countCallCount = 0
    private(set) var entriesCallCount = 0
    private(set) var storedClipIDs: [UUID] = []
    private(set) var removedRefs: [String] = []

    private(set) var failNextRead = false

    func setFailNextRead(_ fail: Bool = true) { failNextRead = fail }

    func store(_ plaintext: String, for id: UUID) async throws -> String {
        storeCallCount += 1

        let ref = UUID().uuidString
        plaintextByRef[ref] = plaintext
        tick += 1
        createdAtByRef[ref] = Date(timeIntervalSince1970: tick)
        storedClipIDs.append(id)
        return ref
    }

    func read(_ ref: String) async throws -> String? {
        readCallCount += 1
        if failNextRead {
            failNextRead = false
            throw Failure.requested
        }
        return plaintextByRef[ref]
    }

    func remove(_ ref: String) async throws {
        removeCallCount += 1
        plaintextByRef[ref] = nil
        createdAtByRef[ref] = nil
        removedRefs.append(ref)
    }

    func removeAll() async throws {
        removeAllCallCount += 1
        plaintextByRef.removeAll()
        createdAtByRef.removeAll()
    }

    func count() async throws -> Int {
        countCallCount += 1
        return plaintextByRef.count
    }

    func entries() async throws -> [VaultEntry] {
        entriesCallCount += 1
        return createdAtByRef
            .map { VaultEntry(ref: $0.key, createdAt: $0.value) }
            .sorted { $0.createdAt > $1.createdAt }
    }
}
