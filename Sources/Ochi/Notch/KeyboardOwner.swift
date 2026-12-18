import SwiftUI

enum KeyboardClaim: Equatable {
    case editor
    case search
}

enum KeyboardStep: Equatable {
    case idle
    case handOver
    case wait
}

/// The window must be key: the key transfer installs its own first responder, so a responder set before key lands is discarded.
func keyboardStep(
    claim: KeyboardClaim?,
    isReady: Bool,
    isPanelKey: Bool,
    alreadyHeld: Bool
) -> KeyboardStep {
    guard claim != nil else { return .idle }
    guard isPanelKey else { return .wait }
    guard isReady else { return .wait }
    return alreadyHeld ? .idle : .handOver
}

@MainActor
final class KeyboardOwner {
    private struct Claimant {
        let claim: KeyboardClaim
        var isReady: Bool
        let take: () -> Void
    }

    private var claimant: Claimant?
    private var isPanelKey = false

    private(set) var heldBy: KeyboardClaim?

    func panelKeyChanged(_ isKey: Bool) {
        guard isPanelKey != isKey else { return }
        isPanelKey = isKey
        if !isKey { heldBy = nil }
        settle()
    }

    func claim(_ claim: KeyboardClaim, isReady: Bool, take: @escaping () -> Void) {
        if claimant?.claim != claim { heldBy = nil }
        claimant = Claimant(claim: claim, isReady: isReady, take: take)
        settle()
    }

    func release(_ claim: KeyboardClaim) {
        guard claimant?.claim == claim else { return }
        claimant = nil
        if heldBy == claim { heldBy = nil }
    }

    private func settle() {
        guard let claimant else { return }
        let step = keyboardStep(
            claim: claimant.claim,
            isReady: claimant.isReady,
            isPanelKey: isPanelKey,
            alreadyHeld: heldBy == claimant.claim
        )
        guard step == .handOver else { return }
        heldBy = claimant.claim
        claimant.take()
    }
}

// MARK: - Reaching it from the panel tree

private struct KeyboardOwnerKey: EnvironmentKey {
    static let defaultValue: KeyboardOwner? = nil
}

extension EnvironmentValues {
    var keyboardOwner: KeyboardOwner? {
        get { self[KeyboardOwnerKey.self] }
        set { self[KeyboardOwnerKey.self] = newValue }
    }
}
