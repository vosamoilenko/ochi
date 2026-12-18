import AnnotationTools
import AppKit
import Foundation

extension CanvasModel {
    /// One command, carried out. Returns whether the editor took it: a `false` is the keystroke
    /// falling through to the host untouched, which is what makes ⌫ with nothing selected still
    /// mean whatever the host's window means by it.
    ///
    /// This is where the ladders live — ⎋ leaves the crop before the path, the path before the
    /// vector, the vector before the selection — because only the model knows which of those is
    /// going on right now.
    @discardableResult
    public func perform(_ command: EditorCommand) -> Bool {
        guard profile.answers(command) else { return false }
        switch command {
        case .delete:
            if removeFocusedAnchor() { return true }
            guard !selection.isEmpty else { return false }
            deleteSelection()
            return true
        case .commit:
            if confirmTransform() { return true }
            if endCrop() { return true }
            if finishPerspective() { return true }
            return finishPath()
        case .escape:
            return escape()
        case .undo: undo()
        case .redo: redo()
        case .save: saveDocument()
        case .export: export()
        case .open: openDocument()
        case .duplicate:
            guard !selection.isEmpty else { return false }
            duplicateSelection()
        case .copy: return copySelection()
        case .paste: return paste()
        case .selectAll: return selectAll()
        case .zoomIn: stepZoom(1)
        case .zoomOut: stepZoom(-1)
        case .zoomActual: setZoom(1)
        case .zoomFit: zoomToFit()
        case .zoomSelection: zoomToSelection()
        case .toggleChrome: toggleChrome()
        case .nudge: return false
        case .grab: return beginTransform(.move)
        case .scale: return beginTransform(.scale)
        case .rotate: return beginTransform(.rotate)
        case .lockX: return toggleTransformAxis(.x)
        case .lockY: return toggleTransformAxis(.y)
        case .thinner: return resizeBrush { min($0 - 1, ($0 / 1.25).rounded()) }
        case .thicker: return resizeBrush { max($0 + 1, ($0 * 1.25).rounded()) }
        }
        return true
    }

    /// The way out, one rung at a time: a running transform, the plane being placed, the plane
    /// being drawn on, the armed tool, the crop, then what is gathered. Each ⎋ leaves exactly one
    /// of those.
    ///
    /// An armed tool is the first rung, as in frwd-2: pressing T and then ⎋ puts the Select tool
    /// back in hand rather than closing the editor. Arming Select finishes the pen's draft with the
    /// anchors already placed, and leaves a vector being edited with the path still gathered.
    ///
    /// With none of those in hand it returns `false`, which is ⎋ falling through to the host. A
    /// paint window has nothing else to do with the key; a markup surface has a discard ladder
    /// behind it, and an editor that swallowed ⎋ to say "nothing selected" would be an editor
    /// nobody could close.
    private func escape() -> Bool {
        if cancelTransform() { return true }
        if cancelPerspective() { return true }
        if leaveActivePlane() { return true }
        if active != .select {
            arm(.select)
            return true
        }
        if endCrop() { return true }
        guard !selection.isEmpty else { return false }
        selection.removeAll()
        status = "Nothing selected"
        return true
    }

    /// A keystroke, answered: the command it names, or the tool it arms, or nothing at all. A key
    /// that names a command is never also a tool letter, so a declined command falls through.
    ///
    /// **Typing wins.** While a field or a text layer has the caret, every key is that text's —
    /// including ⎋, which the text view answers by leaving the words. A tool shortcut typed into a
    /// sentence is a letter, not a tool.
    @discardableResult
    public func handle(_ stroke: KeyStroke, isTyping: Bool = false) -> Bool {
        guard !isTyping, editingTextID == nil else { return false }
        if modalTransform != nil, let answer = handleDuringTransform(stroke) { return answer }
        if let offset = EditorKeyMap.nudge(for: stroke) {
            return profile.answers(.nudge) && nudgeSelection(by: offset)
        }
        if let command = EditorKeyMap.command(for: stroke) { return perform(command) }
        guard let tool = EditorKeyMap.tool(for: stroke, in: tools, keys: profile.toolKeys)
        else { return false }
        arm(tool)
        return true
    }

    /// A keystroke while a transform runs. The transform owns the keyboard: G, S and R switch its
    /// mode, X and Y lock an axis, ⏎ keeps it and ⎋ puts it back, and every other bare key is
    /// swallowed so nothing else edits the items under it. A chord with ⌘, ⌥ or ⌃ puts the items
    /// back first and returns `nil`, so the chord is then routed as usual.
    private func handleDuringTransform(_ stroke: KeyStroke) -> Bool? {
        guard stroke.modifiers.isSubset(of: .shift) else {
            cancelTransform()
            return nil
        }
        switch EditorKeyMap.command(for: stroke) {
        case .commit: _ = confirmTransform()
        case .escape: _ = cancelTransform()
        case let command? where EditorCommand.letters.contains(command): _ = perform(command)
        default: break
        }
        return true
    }
}

extension ToolModifiers {
    /// AppKit's modifier flags, as the editor reads them.
    public init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.control) { insert(.control) }
    }
}

extension KeyStroke {
    /// A key event as the map reads it.
    public init(_ event: NSEvent) {
        self.init(
            keyCode: event.keyCode,
            key: event.charactersIgnoringModifiers ?? "",
            modifiers: ToolModifiers(event.modifierFlags)
        )
    }
}
