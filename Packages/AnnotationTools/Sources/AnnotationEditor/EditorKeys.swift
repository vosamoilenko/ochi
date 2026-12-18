import AnnotationTools
import CoreGraphics
import Foundation

/// Something the editor does when a key is pressed, named apart from the key that does it.
///
/// The key map is a lookup and nothing else: which keystroke means which command is one table, and
/// what a command *does* — the ⎋ ladder, whether ⌫ removes an anchor or a layer — belongs to the
/// model, which is the only thing that knows what is going on at the time.
public enum EditorCommand: String, CaseIterable, Hashable, Sendable {
    /// ⌫ / ⌦ — remove what is gathered, or the anchor under the pen.
    case delete
    /// ⏎ — leave the crop, or finish the path as it stands.
    case commit
    /// ⎋ — the ladder out: a transform, a plane being placed, the plane drawn on, the armed tool,
    /// the crop, then the selection.
    case escape
    case undo
    case redo
    /// ⌘S — keep the drawing.
    case save
    /// ⌘E — hand out a picture of it.
    case export
    case open
    /// ⌘D — a copy of what is gathered, in place, selected.
    case duplicate
    /// ⌘C — what is gathered, onto the editor's own clipboard.
    case copy
    /// ⌘V — the editor's copied items, or else a picture off the pasteboard.
    case paste
    /// ⌘A — everything on the canvas.
    case selectAll
    case zoomIn
    case zoomOut
    /// ⌘0 — life size.
    case zoomActual
    /// ⇧1 — the whole artboard.
    case zoomFit
    /// ⇧2 — what is gathered.
    case zoomSelection
    /// ⌘\ — give the picture the whole window.
    case toggleChrome
    /// ← → ↑ ↓ — move what is gathered by one picture unit, ⇧ by ten. The direction is the
    /// keystroke's, so `perform(.nudge)` on its own moves nothing; `handle` carries it.
    case nudge
    /// G with something gathered — Blender's grab: what is gathered follows the pointer until a
    /// click or ⏎ keeps it and ⎋ or a right click puts it back.
    case grab
    /// S with something gathered — scale about the selection's middle, by how far the pointer is
    /// from it now against how far it was.
    case scale
    /// R with something gathered — turn about the selection's middle. With nothing gathered the
    /// editor declines it and the key falls through to the host.
    case rotate
    /// X while a transform runs — hold it to the horizontal axis, or free it again.
    case lockX
    /// Y while a transform runs — hold it to the vertical axis, or free it again.
    case lockY
    /// [ with a drawing tool armed — a thinner line for the next mark.
    case thinner
    /// ] with a drawing tool armed — a thicker one.
    case thicker

    /// The bare letters that are commands only while there is something for them to do. A letter
    /// that names a command means nothing else: declined, it falls through to the host and never
    /// arms a tool.
    public static let letters: Set<EditorCommand> = [.grab, .scale, .rotate, .lockX, .lockY]

    public static let everything: Set<EditorCommand> = Set(allCases)

    /// Everything but the document keys. What a host with no store of its own — or one that saves
    /// on its own schedule — leaves the editor holding.
    public static let withoutDocument: Set<EditorCommand> =
        everything.subtracting([.save, .open])
}

/// One keystroke, as the map reads it. AppKit's `keyCode` for the keys that have no letter, and the
/// unmodified character for the ones that do.
public struct KeyStroke: Hashable, Sendable {
    public var keyCode: UInt16
    public var key: String
    public var modifiers: ToolModifiers

    public init(keyCode: UInt16 = 0, key: String = "", modifiers: ToolModifiers = []) {
        self.keyCode = keyCode
        self.key = key.lowercased()
        self.modifiers = modifiers
    }
}

/// Which keystroke means which command. One table, shared by every host — a markup surface and a
/// paint window disagree about *which* of these they answer, never about what ⌘Z is called.
public enum EditorKeyMap {
    /// AppKit key codes for the keys that are not letters.
    enum Code {
        static let backspace: UInt16 = 51
        static let forwardDelete: UInt16 = 117
        static let ret: UInt16 = 36
        static let enter: UInt16 = 76
        static let escape: UInt16 = 53
        static let left: UInt16 = 123
        static let right: UInt16 = 124
        static let down: UInt16 = 125
        static let up: UInt16 = 126
        static let rightBracket: UInt16 = 30
        static let leftBracket: UInt16 = 33
    }

    /// One picture unit per arrow press, ten with ⇧ — frwd-2's and Figma's steps.
    static let nudgeStep: CGFloat = 1
    static let bigNudgeStep: CGFloat = 10

    /// How far an arrow key moves the selection, or `nil` for any other key. ⌘, ⌥ and ⌃ arrows are
    /// left to the host.
    public static func nudge(for stroke: KeyStroke) -> CGSize? {
        guard stroke.modifiers.isSubset(of: .shift) else { return nil }
        let step = stroke.modifiers.contains(.shift) ? bigNudgeStep : nudgeStep
        switch stroke.keyCode {
        case Code.left: return CGSize(width: -step, height: 0)
        case Code.right: return CGSize(width: step, height: 0)
        case Code.up: return CGSize(width: 0, height: -step)
        case Code.down: return CGSize(width: 0, height: step)
        default: return nil
        }
    }

    public static func command(for stroke: KeyStroke) -> EditorCommand? {
        switch stroke.keyCode {
        case Code.backspace, Code.forwardDelete: return .delete
        case Code.ret, Code.enter: return .commit
        case Code.escape: return .escape
        // By position, not by character: the two keys right of P print letters on a Cyrillic layout.
        case Code.leftBracket where stroke.modifiers.isEmpty: return .thinner
        case Code.rightBracket where stroke.modifiers.isEmpty: return .thicker
        default: break
        }
        if nudge(for: stroke) != nil { return .nudge }

        let mods = stroke.modifiers
        // ⇧1 and ⇧2 fit and fill. On a US layout the shifted digits arrive as `!` and `@`, and
        // `charactersIgnoringModifiers` is only honest about one of the two.
        if mods == .shift {
            switch stroke.key {
            case "1", "!": return .zoomFit
            case "2", "@": return .zoomSelection
            default: return nil
            }
        }

        // ⌘± steps the zoom whatever else is held, so ⇧⌘+ is still a zoom.
        if mods.contains(.command) {
            switch stroke.key {
            case "=", "+": return .zoomIn
            case "-", "_": return .zoomOut
            default: break
            }
        }

        // The transform letters are bare: ⇧R means nothing here and ⌘S is the save.
        if mods.isEmpty {
            switch stroke.key {
            case "g": return .grab
            case "s": return .scale
            case "r": return .rotate
            case "x": return .lockX
            case "y": return .lockY
            default: return nil
            }
        }

        if mods == [.command, .shift], stroke.key == "z" { return .redo }
        guard mods == .command else { return nil }
        switch stroke.key {
        case "\\": return .toggleChrome
        case "z": return .undo
        case "s": return .save
        case "e": return .export
        case "o": return .open
        case "d": return .duplicate
        case "c": return .copy
        case "v": return .paste
        case "a": return .selectAll
        case "0": return .zoomActual
        default: return nil
        }
    }

    /// The catalog's own letters, as a table. What a host with nothing to say about keys gets, and
    /// the thing a host with something to say is overriding.
    public static let catalogKeys: [ToolID: ToolShortcut] = ToolCatalog.all
        .reduce(into: [:]) { table, descriptor in
            table[descriptor.id] = descriptor.shortcut
        }

    /// The tool a bare keystroke arms, if any. Only ever asked once no command claimed the key, and
    /// never while ⌘ is down: ⌘B is a host's, not the rectangle's.
    ///
    /// `keys` is the host's table rather than the catalog's, because the two disagree: `P` is the
    /// path here and the freehand pen in notch, and a letter is only a shortcut on the surface that
    /// routes it. `tools` still has the last word — a table naming a tool the host does not offer
    /// arms nothing, the way it always did.
    public static func tool(
        for stroke: KeyStroke,
        in tools: [ToolDescriptor],
        keys: [ToolID: ToolShortcut] = catalogKeys
    ) -> ToolID? {
        guard !stroke.modifiers.contains(.command) else { return nil }
        let pressed = ToolShortcut(stroke.key, modifiers: stroke.modifiers)
        return tools.first { keys[$0.id] == pressed }?.id
    }
}
