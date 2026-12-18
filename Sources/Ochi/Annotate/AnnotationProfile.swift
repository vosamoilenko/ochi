import AnnotationCore
import AnnotationEditor
import AnnotationTools
import AppKit
import SwiftUI

extension HostProfile {
    static let annotationTools: [ToolID] = [
        .select, .pen, .marker, .line, .arrow, .rectangle, .ellipse,
        .path, .text, .eraser, .blur, .pixelate, .badge, .crop, .perspective
    ]

    static let annotationPalette: [ToolColor] = [
        ToolColor(red: 0.95, green: 0.26, blue: 0.21),
        ToolColor(red: 1.00, green: 0.72, blue: 0.18),
        ToolColor(red: 0.30, green: 0.79, blue: 0.42),
        ToolColor(red: 0.26, green: 0.60, blue: 0.96),
        ToolColor(red: 1, green: 1, blue: 1),
        ToolColor(red: 0.05, green: 0.05, blue: 0.06)
    ]

    /// The rectangle is `B` because `R` is the editor's rotate and never a tool letter.
    static let annotationToolKeys: [ToolID: ToolShortcut] = [
        .select: ToolShortcut("v"),
        .rectangle: ToolShortcut("b"),
        .ellipse: ToolShortcut("o"),
        .text: ToolShortcut("t"),
        .eraser: ToolShortcut("e"),
        .crop: ToolShortcut("c"),
        .line: ToolShortcut("l"),
        .arrow: ToolShortcut("l", modifiers: .shift),
        .path: ToolShortcut("p"),
        .pen: ToolShortcut("p", modifiers: .shift),
        .blur: ToolShortcut("f"),
        .pixelate: ToolShortcut("f", modifiers: .shift),
        .perspective: ToolShortcut("h")
    ]

    /// `⌘S` and `⌘W` are left out: this app handles them. `⌘C` uses the editor's in-memory clipboard,
    /// not `NSPasteboard`, because a pasteboard write would be recorded as a new clip.
    static let annotationCommands: Set<EditorCommand> = [
        .delete, .commit, .escape, .undo, .redo, .toggleChrome,
        .nudge, .copy, .paste, .duplicate, .selectAll,
        .zoomIn, .zoomOut, .zoomActual, .zoomFit, .zoomSelection,
        .grab, .scale, .rotate, .lockX, .lockY
    ]

    static var annotation: HostProfile {
        HostProfile(
            tools: annotationTools,
            palette: annotationPalette,
            selectionSkin: .classic,
            selectionTint: Token.Palette.amberPin,
            canvasSize: CGSize(width: 1200, height: 900),
            documentKey: "",
            toolKeys: annotationToolKeys,
            commands: annotationCommands,
            freshStyle: { tool, canvasSize in
                switch tool {
                case .marker:
                    var style = ToolStyle.preset(for: .pen, canvasSize: canvasSize)
                    style.width *= 6
                    style.opacity = 0.45
                    return style
                default:
                    return .preset(for: tool, canvasSize: canvasSize)
                }
            },
            deliver: { data in
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setData(data, forType: .png)
                return "Copied the flattened picture"
            }
        )
    }
}

struct AnnotationToolStateStore: ToolStateStore {
    func loadToolState() async throws -> ToolState? {
        await MainActor.run { Preferences.shared.annotationToolState }
    }

    func saveToolState(_ state: ToolState) async throws {
        await MainActor.run { Preferences.shared.annotationToolState = state }
    }
}

extension KeyStroke {
    var editorStroke: AnnotationEditor.KeyStroke {
        var modifiers: ToolModifiers = []
        if self.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if self.modifiers.contains(.option) { modifiers.insert(.option) }
        if self.modifiers.contains(.command) { modifiers.insert(.command) }
        if self.modifiers.contains(.control) { modifiers.insert(.control) }
        return AnnotationEditor.KeyStroke(
            keyCode: keyCode, key: characters, modifiers: modifiers
        )
    }
}
