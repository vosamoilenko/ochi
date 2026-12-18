import Foundation
import LocalAuthentication
import Observation

@MainActor
@Observable
final class RevealState: DerivedReading {
    static let shared = RevealState()

    private(set) var plaintext: [UUID: String] = [:]

    private var expiries: [UUID: Task<Void, Never>] = [:]

    private var references: [UUID: String] = [:]

    private var vaultReferences: [UUID: String] = [:]

    var lifetime: Duration = .seconds(10)

    // MARK: The seams

    private let vault: any SecretVaulting

    private let requiresAuth: @MainActor () -> Bool

    private let authenticate: @MainActor (String) async -> Bool

    /// `nonisolated` so the registration table, built outside any actor's isolation, can name it.
    nonisolated static let requiresAuthDefaultsKey = "requiresAuthToReveal"

    init(
        vault: any SecretVaulting = SecretVault(),
        requiresAuth: @escaping @MainActor () -> Bool = { Preferences.shared.requiresAuthToReveal },
        authenticate: @escaping @MainActor (String) async -> Bool = RevealState.evaluateBiometrics
    ) {
        self.vault = vault
        self.requiresAuth = requiresAuth
        self.authenticate = authenticate
    }

    // MARK: Reading

    func isRevealed(_ clipID: UUID) -> Bool { plaintext[clipID] != nil }

    func text(for clipID: UUID) -> String? { plaintext[clipID] }

    // MARK: Revealing

    func reveal(clip: Clip) async {
        guard clip.isVaulted else { return }
        await reveal(clipID: clip.id)
    }

    func reveal(clipID: UUID) async {
        guard plaintext[clipID] == nil else { return arm(clipID) }
        guard let reference = storedReference(for: clipID) else { return }

        if requiresAuth() {
            guard await authenticate("Reveal the secret on this card.") else { return }
            // Re-checked after the await: the clip may have been deleted or revealed while the sheet was open.
            guard storedReference(for: clipID) != nil else { return }
            guard plaintext[clipID] == nil else { return arm(clipID) }
        }

        guard let secret = try? await vault.read(reference), !secret.isEmpty else { return }
        // The clip can be pruned while the Keychain read is in flight; landing the plaintext then would put a secret back after its delete.
        guard storedReference(for: clipID) != nil else { return }
        plaintext[clipID] = secret
        arm(clipID)
    }

    private func storedReference(for id: UUID) -> String? {
        references[id] ?? vaultReferences[id]
    }

    func hide(clip: Clip) { forget(clip.id) }

    func hide(clipID: UUID) { forget(clipID) }

    private func arm(_ clipID: UUID) {
        expiries[clipID]?.cancel()
        let lifetime = lifetime
        expiries[clipID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            self?.forget(clipID)
        }
    }

    private func forget(_ clipID: UUID) {
        expiries[clipID]?.cancel()
        expiries[clipID] = nil
        plaintext[clipID] = nil
    }

    func settleExpiry(_ clipID: UUID) async {
        await expiries[clipID]?.value
    }

    // MARK: Lifecycle

    func adopt(references: [UUID: String]) {
        self.references = references
    }

    func prune(keeping ids: Set<UUID>) {
        let doomed = plaintext.keys.filter { !ids.contains($0) && vaultReferences[$0] == nil }
        for clipID in doomed { forget(clipID) }
        references = references.filter { ids.contains($0.key) }
    }

    func removeAll() {
        for expiry in expiries.values { expiry.cancel() }
        expiries = [:]
        plaintext = [:]
        references = [:]
        vaultReferences = [:]
    }

    // MARK: The vault pane

    static func revealID(forVaultRef ref: String) -> UUID? { UUID(uuidString: ref) }

    func adopt(vaultReferences: [UUID: String]) {
        self.vaultReferences = vaultReferences
    }

    func clearVaultReferences() {
        for id in vaultReferences.keys { forget(id) }
        vaultReferences = [:]
    }

    // MARK: The biometric prompt

    /// Completion-handler API, not async: `LAContext` is not `Sendable`, and awaiting a method on it crosses an isolation boundary.
    /// Internal, not private: Swift forbids a default argument naming something less visible than its initialiser.
    @MainActor
    static func evaluateBiometrics(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        else { return false }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: reason
            ) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}
