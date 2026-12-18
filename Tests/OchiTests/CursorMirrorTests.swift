import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite struct CursorMirrorTests {
    private func clip(_ index: Int) -> Clip {
        Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10_000 - Double(index)),
            isFavorite: false,
            sourceBundleID: "com.apple.dt.Xcode",
            text: "clip \(index)"
        )
    }

    /// Collapsed: `.hotkey` is a toggle, so sending it to an already-expanded panel closes it.
    private func withShelf(_ body: (AppModel, [Clip]) -> Void) {
        let clips = (0..<4).map { clip($0) }
        body(AppModel(clips: clips), clips)
    }

    // MARK: The mirror agrees with the derivation

    @Test func theMirrorFollowsWhicheverInputMovedTheCaret() {
        withShelf { model, clips in
            model.send(.hotkey)
            #expect(model.state.lastInput == .keyboard)
            #expect(model.cursorClipID == clips[0].id, "opening by hotkey lights the first card")

            model.send(.moveSelection(.next))
            #expect(model.cursorClipID == model.state.cursorClipID)
            #expect(model.cursorClipID == clips[1].id)

            model.send(.hover(clips[3].id))
            #expect(model.cursorClipID == clips[3].id)
            #expect(model.state.cursorClipID == clips[3].id)

            model.send(.moveSelection(.previous))
            #expect(model.cursorClipID == clips[2].id)
            #expect(model.cursorClipID == model.state.cursorClipID)
        }
    }

    @Test func leavingACardKeepsTheMirrorWhereItWas() {
        withShelf { model, clips in
            model.send(.pointerEnteredNotch)
            model.send(.hover(clips[2].id))
            #expect(model.cursorClipID == clips[2].id)
            model.send(.hover(nil))
            #expect(model.cursorClipID == clips[2].id)
            #expect(model.cursorClipID == model.state.cursorClipID)
        }
    }

    @Test func closingThePanelClearsTheMirror() {
        withShelf { model, clips in
            model.send(.pointerEnteredNotch)
            model.send(.hover(clips[2].id))
            #expect(model.cursorClipID == clips[2].id)
            model.send(.dismiss)
            #expect(model.cursorClipID == nil)
            #expect(model.cursorClipID == model.state.cursorClipID)
        }
    }

    @Test func theGatheredSetIsMirrored() {
        withShelf { model, clips in
            model.send(.pointerEnteredNotch)
            model.send(.hover(clips[0].id))
            model.send(.extendSelection(clips[2].id))
            #expect(model.gatheredIDs == model.state.selection)
            #expect(model.gatheredIDs == Set(clips[0...2].map(\.id)))

            model.send(.clearSelection)
            #expect(model.gatheredIDs.isEmpty)
        }
    }

    @Test func aDeleteThatMovesTheCursorMovesTheMirrorWithIt() {
        withShelf { model, clips in
            model.send(.hotkey)
            model.send(.moveSelection(.next))
            #expect(model.cursorClipID == clips[1].id)

            model.deleteSelected()
            #expect(model.cursorClipID == model.state.cursorClipID)
            #expect(model.cursorClipID == clips[2].id, "the cursor lands on the neighbour")
        }
    }

    @Test func oneCaretWhicheverInputMovedIt() {
        withShelf { model, clips in
            model.send(.hotkey)
            #expect(model.state.cursorClipID == clips[0].id)
            model.send(.hover(clips[3].id))
            #expect(model.state.cursorClipID == clips[3].id)
            model.send(.moveSelection(.previous))
            #expect(model.state.cursorClipID == clips[2].id)
        }
    }
}
