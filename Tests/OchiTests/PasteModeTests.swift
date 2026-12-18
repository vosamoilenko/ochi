import Foundation
import Testing

@testable import Ochi

@Suite struct PasteModeTests {
    @Test func theFourModesCoverTheAxesIndependently() {
        #expect(PasteService.Mode.auto == .init(plainOnly: false, autoPaste: true))
        #expect(PasteService.Mode.plainCopyOnly == .init(plainOnly: true, autoPaste: false))
        #expect(PasteService.Mode.plainPaste
            == .init(plainOnly: true, autoPaste: true, restoresPasteboard: true))
        #expect(PasteService.Mode.pasteAsFile
            == .init(plainOnly: false, autoPaste: true, restoresPasteboard: true, asFile: true))
    }

    @Test func plainIsNotTheSameQuestionAsPaste() {
        #expect(PasteService.Mode.plainCopyOnly.plainOnly)
        #expect(PasteService.Mode.plainPaste.plainOnly)
        #expect(PasteService.Mode.plainCopyOnly.autoPaste == false)
        #expect(PasteService.Mode.plainPaste.autoPaste)
    }
}

@MainActor
@Suite struct NewestClipTests {
    private func clip(_ kind: ClipKind, _ text: String, at seconds: Double) -> Clip {
        Clip(
            id: UUID(),
            kind: kind,
            createdAt: Date(timeIntervalSince1970: seconds),
            isFavorite: false,
            sourceBundleID: "com.apple.dt.Xcode",
            text: text
        )
    }

    @Test func nothingCopiedYetMeansNothingToPaste() {
        #expect(AppModel(clips: []).newestClip == nil)
    }

    @Test func theNewestClipWinsWhateverItsKind() {
        let old = clip(.image, "shot", at: 10)
        let new = clip(.text, "hello", at: 20)
        #expect(AppModel(clips: [new, old]).newestClip?.text == "hello")
        #expect(AppModel(clips: [old, new]).newestClip?.text == "hello")
    }

    @Test func theFilterAndTheSearchBoxDoNotNarrowIt() {
        let model = AppModel(
            clips: [clip(.text, "match", at: 10), clip(.text, "newest", at: 20)],
            initialFilter: .favorites
        )
        model.send(.beginSearch("match"))
        #expect(model.visibleClips.isEmpty)
        #expect(model.newestClip?.text == "newest")
    }
}
