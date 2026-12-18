import Foundation

struct EditSession: Equatable, Sendable {
    let clipID: UUID

    /// Frozen for the session: the view is seeded from it, and moving it would rewrite the buffer under the caret.
    let baseline: String

    let draft: String

    var isDirty: Bool { draft != baseline }

    var commit: (id: UUID, text: String)? { isDirty ? (clipID, draft) : nil }

    static func isEditable(_ clip: Clip) -> Bool {
        guard !clip.isVaulted, clip.text != nil else { return false }
        return clip.kind == .text || clip.kind == .code
    }

    static func begin(_ clip: Clip) -> EditSession? {
        guard isEditable(clip) else { return nil }
        let text = clip.text ?? ""
        return EditSession(clipID: clip.id, baseline: text, draft: text)
    }

    func typed(_ text: String) -> EditSession {
        EditSession(clipID: clipID, baseline: baseline, draft: text)
    }
}
