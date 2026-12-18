import Foundation
import Testing

@testable import Ochi

@Suite("The edit session")
struct EditSessionTests {
    private func clip(
        _ text: String? = "let x = 1",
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

    // MARK: Beginning

    @Test func aSessionOpensOnTheClipsTextAndIsClean() {
        let clip = clip("let x = 1")
        let session = EditSession.begin(clip)

        #expect(session?.clipID == clip.id)
        #expect(session?.baseline == "let x = 1")
        #expect(session?.draft == "let x = 1")
        #expect(session?.isDirty == false)
    }

    @Test func aVaultedClipOpensNoSession() {
        #expect(EditSession.begin(clip("••••••", kind: .text, vaulted: true)) == nil)
    }

    @Test func aClipWithNoTextOpensNoSession() {
        #expect(EditSession.begin(clip(nil, kind: .text)) == nil)
    }

    @Test func aColourOpensNoSession() {
        #expect(EditSession.begin(clip("#ff0000", kind: .color)) == nil)
    }

    // MARK: Dirtiness

    @Test func typingMakesItDirty() {
        let session = EditSession.begin(clip("let x = 1"))?.typed("let x = 12")

        #expect(session?.isDirty == true)
    }

    @Test func typingBackToTheBaselineUnDirtiesIt() {
        let session = EditSession.begin(clip("let x = 1"))?
            .typed("let x = 12")
            .typed("let x = 1")

        #expect(session?.isDirty == false)
    }

    @Test func theBaselineDoesNotMoveWhenTheDraftDoes() {
        let session = EditSession.begin(clip("let x = 1"))?.typed("let x = 2")

        #expect(session?.baseline == "let x = 1")
        #expect(session?.draft == "let x = 2")
    }

    // MARK: Committing

    @Test func aCleanSessionHasNothingToCommit() {
        #expect(EditSession.begin(clip("let x = 1"))?.commit == nil)
    }

    @Test func aDirtySessionCommitsTheDraftToItsOwnClip() {
        let clip = clip("let x = 1")
        let commit = EditSession.begin(clip)?.typed("let x = 2").commit

        #expect(commit?.id == clip.id)
        #expect(commit?.text == "let x = 2")
    }

    // MARK: Editability, asked without opening anything

    @Test func editabilityAgreesWithWhetherASessionWouldOpen() {
        let cases = [
            clip("let x = 1", kind: .code),
            clip("hello", kind: .text),
            clip("#ff0000", kind: .color),
            clip(nil, kind: .text),
            clip("••••••", kind: .text, vaulted: true),
        ]

        for clip in cases {
            #expect(EditSession.isEditable(clip) == (EditSession.begin(clip) != nil))
        }
    }
}
