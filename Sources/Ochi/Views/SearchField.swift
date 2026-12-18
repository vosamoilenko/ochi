import AppKit
import SwiftUI

struct SearchField: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: model.state.searchQuery)
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12, weight: .regular)
        field.textColor = NSColor(Token.Palette.boneWhite)
        field.placeholderAttributedString = NSAttributedString(
            string: "Search clips",
            attributes: [
                .foregroundColor: NSColor(Token.Palette.fogLow),
                .font: NSFont.systemFont(ofSize: 12, weight: .regular)
            ]
        )
        // The panel handles Escape and Return; without this the field eats them.
        field.cell?.sendsActionOnEndEditing = false
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        if field.stringValue != model.state.searchQuery {
            field.stringValue = model.state.searchQuery
            // UTF-16, which `NSRange` counts; `count` is grapheme clusters and would land the caret short.
            field.currentEditor()?.selectedRange = NSRange(
                location: model.state.searchQuery.utf16.count,
                length: 0
            )
        }
        let owner = context.environment.keyboardOwner
        guard model.state.isSearching else {
            owner?.release(.search)
            return
        }
        // At the first `updateNSView` the field is not in a window, so focusing inline does nothing; `KeyboardOwner` waits for readiness and key.
        context.coordinator.claim(owner, field: field)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        field.delegate = nil
        coordinator.owner?.release(.search)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        private let model: AppModel

        private var isRetryingClaim = false
        private(set) weak var owner: KeyboardOwner?

        init(model: AppModel) {
            self.model = model
        }

        /// Taking focus selects the whole string, so the caret is collapsed to the end or the next keystroke replaces the seed character.
        func claim(_ owner: KeyboardOwner?, field: NSTextField) {
            guard let owner else { return }
            self.owner = owner
            owner.claim(.search, isReady: field.window != nil) { [weak field] in
                guard let field, let window = field.window else { return }
                window.makeFirstResponder(field)
                field.currentEditor()?.selectedRange = NSRange(
                    location: field.stringValue.utf16.count,
                    length: 0
                )
            }
            guard field.window == nil, !isRetryingClaim else { return }
            isRetryingClaim = true
            DispatchQueue.main.async { [weak self, weak owner, weak field] in
                guard let self, let field else { return }
                self.isRetryingClaim = false
                self.claim(owner, field: field)
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            model.send(.searchChanged(field.stringValue))
        }
    }
}
