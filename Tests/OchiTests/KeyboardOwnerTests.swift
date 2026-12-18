import Testing

@testable import Ochi

@MainActor
@Suite("Keyboard owner")
struct KeyboardOwnerTests {
    // MARK: The rule

    @Test func noClaimIsIdle() {
        #expect(
            keyboardStep(claim: nil, isReady: true, isPanelKey: true, alreadyHeld: false) == .idle
        )
    }

    @Test func aClaimOnANonKeyPanelWaits() {
        #expect(
            keyboardStep(claim: .editor, isReady: true, isPanelKey: false, alreadyHeld: false)
                == .wait
        )
    }

    @Test func aClaimThatIsNotInAWindowYetWaits() {
        #expect(
            keyboardStep(claim: .search, isReady: false, isPanelKey: true, alreadyHeld: false)
                == .wait
        )
    }

    @Test func bothFactsTrueHandsOver() {
        #expect(
            keyboardStep(claim: .editor, isReady: true, isPanelKey: true, alreadyHeld: false)
                == .handOver
        )
    }

    @Test func aClaimAlreadyServedIsIdle() {
        #expect(
            keyboardStep(claim: .editor, isReady: true, isPanelKey: true, alreadyHeld: true)
                == .idle
        )
    }

    // MARK: The object

    @Test func theHandoverWaitsForKeyAndThenFiresOnce() {
        let owner = KeyboardOwner()
        var takes = 0

        owner.claim(.editor, isReady: true) { takes += 1 }
        #expect(takes == 0)
        #expect(owner.heldBy == nil)

        owner.panelKeyChanged(true)
        #expect(takes == 1)
        #expect(owner.heldBy == .editor)
    }

    @Test func aClaimOnAnAlreadyKeyPanelHandsOverImmediately() {
        let owner = KeyboardOwner()
        var takes = 0
        owner.panelKeyChanged(true)

        owner.claim(.editor, isReady: true) { takes += 1 }
        #expect(takes == 1)
    }

    @Test func asecondClaimDoesNotHandOverTwice() {
        let owner = KeyboardOwner()
        var takes = 0
        owner.panelKeyChanged(true)

        owner.claim(.editor, isReady: true) { takes += 1 }
        owner.claim(.editor, isReady: true) { takes += 1 }
        owner.claim(.editor, isReady: true) { takes += 1 }

        #expect(takes == 1)
    }

    @Test func aClaimThatBecomesReadyHandsOverOnThatEdge() {
        let owner = KeyboardOwner()
        var takes = 0
        owner.panelKeyChanged(true)

        owner.claim(.search, isReady: false) { takes += 1 }
        #expect(takes == 0)

        owner.claim(.search, isReady: true) { takes += 1 }
        #expect(takes == 1)
    }

    @Test func losingKeyReArmsAStandingClaim() {
        let owner = KeyboardOwner()
        var takes = 0
        owner.panelKeyChanged(true)
        owner.claim(.editor, isReady: true) { takes += 1 }
        #expect(takes == 1)

        owner.panelKeyChanged(false)
        #expect(owner.heldBy == nil)

        owner.panelKeyChanged(true)
        #expect(takes == 2)
        #expect(owner.heldBy == .editor)
    }

    @Test func aReleasedClaimIsNotServedAgain() {
        let owner = KeyboardOwner()
        var takes = 0
        owner.panelKeyChanged(true)
        owner.claim(.editor, isReady: true) { takes += 1 }

        owner.release(.editor)
        #expect(owner.heldBy == nil)

        owner.panelKeyChanged(false)
        owner.panelKeyChanged(true)
        #expect(takes == 1)
    }

    @Test func releasingSomebodyElsesClaimDoesNothing() {
        let owner = KeyboardOwner()
        owner.panelKeyChanged(true)
        owner.claim(.editor, isReady: true) {}

        owner.release(.search)
        #expect(owner.heldBy == .editor)
    }

    @Test func aDifferentClaimTakesOver() {
        let owner = KeyboardOwner()
        var editorTakes = 0
        owner.panelKeyChanged(true)
        owner.claim(.search, isReady: true) {}

        owner.claim(.editor, isReady: true) { editorTakes += 1 }
        #expect(editorTakes == 1)
        #expect(owner.heldBy == .editor)
    }
}
