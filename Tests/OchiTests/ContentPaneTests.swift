import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite("Content pane")
struct ContentPaneTests {
    private func clip(
        _ text: String? = "hello",
        kind: ClipKind = .text,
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

    // MARK: The pane is the open session

    @Test func theSubjectStaysOnTheEditedClipWhileThePointerCrossesTheShelf() {
        let first = clip("let x = 1", kind: .code)
        let second = clip("let y = 2", kind: .code)
        let model = AppModel(clips: [first, second], startExpanded: true)
        model.send(.hover(first.id))
        model.beginEditing()

        model.send(.hover(second.id))

        #expect(model.selectedClip?.id == first.id)
        #expect(ContentPane.subject(model: model)?.id == first.id)
    }

    @Test func thereIsNoSubjectWithoutASession() {
        let clip = clip("let x = 1", kind: .code)
        let model = AppModel(clips: [clip], startExpanded: true)
        model.send(.hover(clip.id))

        #expect(ContentPane.subject(model: model) == nil)
    }

    // MARK: Only source is coloured

    @Test func aTextClipIsNotSyntaxColoured() {
        #expect(!ContentPane.isHighlighted(clip()))
    }

    @Test func aCodeClipIs() {
        #expect(ContentPane.isHighlighted(clip("let x = 1", kind: .code)))
    }

    @Test func colouringFollowsTheKindAndNothingElse() {
        let source = "let x = 1"
        let text = clip(source, kind: .text)
        let code = clip(source, kind: .code)

        #expect(text.codeLanguage == code.codeLanguage, "language cannot separate them")
        #expect(!ContentPane.isHighlighted(text))
        #expect(ContentPane.isHighlighted(code))
    }
}
