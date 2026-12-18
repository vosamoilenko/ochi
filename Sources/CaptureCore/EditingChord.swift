import AppKit

/// `LSUIElement` apps have no main menu, so AppKit routes no editing chords to text fields;
/// this sends the standard selectors down the responder chain by hand.
public enum EditingChord {
    public static func selector(for characters: String?, flags: NSEvent.ModifierFlags) -> Selector? {
        guard flags == .command || flags == [.command, .shift] else { return nil }
        return switch characters?.lowercased() {
        case "v": #selector(NSText.paste(_:))
        case "c": #selector(NSText.copy(_:))
        case "x": #selector(NSText.cut(_:))
        case "a": #selector(NSText.selectAll(_:))
        case "z": flags.contains(.shift)
            ? #selector(UndoManager.redo)
            : #selector(UndoManager.undo)
        default: nil
        }
    }
}
