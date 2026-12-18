import AnnotationEditor
import AppKit
import SwiftUI

struct ContentPane: View {
    let model: AppModel
    let shelf: ShelfSettings

    @ViewBuilder
    var body: some View {
        if let clip = subject {
            if let canvas = model.annotationCanvas, model.isAnnotating(clip) {
                AnnotationEditorView(model: canvas, showsStatusBar: false)
            } else if model.isEditing(clip) {
                VStack(alignment: .leading, spacing: 0) {
                    header(clip)
                    Divider().overlay(Token.Palette.hairline)
                    editor(clip)
                        .padding(.top, 8)
                }
            }
        }
    }

    private var subject: Clip? { Self.subject(model: model) }

    static func subject(model: AppModel) -> Clip? {
        guard let id = model.editSession?.clipID ?? model.annotationClipID else {
            return nil
        }
        return model.visibleClips.first { $0.id == id } ?? model.selectedClip
    }

    // MARK: Header

    static func hint(model: AppModel) -> EditHint.State {
        if model.annotationClipID != nil { return .annotating }
        return model.state.isConfirmingDiscard ? .confirmingDiscard : .editing
    }

    private func header(_ clip: Clip) -> some View {
        BottomPaneHeader(title: "EDIT", model: model) {
            Text(verbatim: clip.kind.type.name)
                .font(Reading.micro)
                .foregroundStyle(Token.Palette.boneWhite)
                .tracking(0.4)

            EditHint(state: Self.hint(model: model))

            IconButton(symbol: "arrow.up.forward.app", help: "Open in your editor") {
                model.openInExternalEditor(clip)
            }
        }
    }

    // MARK: The document

    @ViewBuilder
    private func editor(_ clip: Clip) -> some View {
        PaneEditor(
            source: model.editSession?.baseline ?? (clip.text ?? ""),
            language: clip.codeLanguage,
            theme: shelf.codeTheme,
            facts: provenance(clip),
            isHighlighted: Self.isHighlighted(clip),
            onChange: { model.typed($0) }
        )
    }

    static func isHighlighted(_ clip: Clip) -> Bool { clip.kind == .code }

    // MARK: What the rail says

    private func provenance(_ clip: Clip) -> [Fact] {
        [
            Fact(label: "From", value: Self.appName(for: clip.sourceBundleID)),
            Fact(label: "Copied", value: clip.createdAt.compactAgo(), isMono: true)
        ]
    }

    private static var appNames: [String: String] = [:]

    private static func appName(for bundleID: String) -> String {
        if let hit = appNames[bundleID] { return hit }
        let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { $0.deletingPathExtension().lastPathComponent } ?? bundleID
        appNames[bundleID] = name
        return name
    }
}
