import AppKit

enum KeyCommand: Equatable {
    case action(PanelAction)
    case copySelected
    case favoriteSelected
    case toggleFavoritesFilter
    case toggleImagesFilter
    case mergeSelected(keepingSources: Bool)
    case revealSelected
    case deleteSelected
    case undo
    case confirmDelete
    case cancelDelete
    case cycleVariant(VariantMove)
    case forwardToSearchField
    case forwardToEditor
    case saveAndExitEditing
    case annotationKey(KeyStroke)
}

struct KeyStroke: Equatable {
    var keyCode: UInt16
    var characters: String
    var modifiers: NSEvent.ModifierFlags = []

    init(keyCode: UInt16, characters: String = "", modifiers: NSEvent.ModifierFlags = []) {
        self.keyCode = keyCode
        self.characters = characters
        self.modifiers = modifiers
    }

    init(_ event: NSEvent) {
        keyCode = event.keyCode
        characters = event.charactersIgnoringModifiers ?? ""
        modifiers = event.modifierFlags.intersection(.named)
    }

    /// Routed through `NSEvent`: `charactersIgnoringModifiers` depends on the keyboard layout, and a keycode table would get `⌘A` wrong on non-US layouts.
    init?(_ event: CGEvent) {
        guard let wrapped = NSEvent(cgEvent: event) else { return nil }
        self.init(wrapped)
    }
}

extension NSEvent.ModifierFlags {
    /// Not `deviceIndependentFlagsMask` (`0xFFFF0000`): events from a tap carry an unnamed `0x20000000` bit,
    /// which breaks equality tests such as `== [.command]`.
    static let named: NSEvent.ModifierFlags = [
        .capsLock, .shift, .control, .option, .command, .numericPad, .help, .function,
    ]
}

enum KeyCode {
    static let returnKey: UInt16 = 36
    static let tab: UInt16 = 48
    static let delete: UInt16 = 51
    static let escape: UInt16 = 53
    static let forwardDelete: UInt16 = 117
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126
}

enum RecordingKeyCommand: Equatable {
    case askCancel
    case cancelRecording
    case keepRecording
}

func recordingKeyCommand(
    for stroke: KeyStroke,
    isRecording: Bool,
    isAskingCancel: Bool
) -> RecordingKeyCommand? {
    guard isRecording,
          stroke.modifiers.isDisjoint(with: [.command, .control, .option]) else { return nil }
    if isAskingCancel {
        switch stroke.keyCode {
        case KeyCode.returnKey: return .cancelRecording
        case KeyCode.escape: return .keepRecording
        default: return nil
        }
    }
    return stroke.keyCode == KeyCode.escape ? .askCancel : nil
}

func keyCommand(
    for stroke: KeyStroke,
    isSearching: Bool,
    isConfirmingDelete: Bool = false,
    isEditing: Bool = false,
    isAnnotating: Bool = false
) -> KeyCommand? {
    // Must be the first gate, before delete confirmation: `KeyPanel` intercepts keys before the responder chain reaches the `NSTextView`.
    if isEditing {
        if isAnnotating {
            if stroke.modifiers == [.command], stroke.characters.lowercased() == "s" {
                return .saveAndExitEditing
            }
            return .annotationKey(stroke)
        }
        if stroke.keyCode == KeyCode.escape { return .action(.escape) }
        if stroke.modifiers == [.command], stroke.characters.lowercased() == "s" {
            return .saveAndExitEditing
        }
        return .forwardToEditor
    }

    // Read before every other mapping: `Return` and `Esc` must answer the pending delete, not paste or drop the selection.
    if isConfirmingDelete, stroke.modifiers.isDisjoint(with: [.command, .control, .option]) {
        switch stroke.keyCode {
        case KeyCode.returnKey: return .confirmDelete
        case KeyCode.escape: return .cancelDelete
        default: break
        }
    }

    // Read before the ⌘ rejection below, because two of the four moves carry ⌘.
    if let move = stroke.horizontalMove, stroke.modifiers.isDisjoint(with: [.control, .option]) {
        switch (stroke.modifiers.contains(.command), stroke.modifiers.contains(.shift)) {
        case (false, false): return .action(.moveSelection(move))
        case (true, false): return .action(.jumpSelection(move))
        case (false, true): return .action(.extendSelectionBy(move))
        case (true, true): return .action(.extendSelectionToEdge(move))
        }
    }

    // Tests the whole modifier set for equality, so ⇧⌘Z, ⌥⌘Z and ⌃⌘Z fall through to the rejection below.
    if stroke.modifiers == [.command] {
        switch stroke.characters.lowercased() {
        case "a": return .action(.selectAll)
        case "z": return .undo
        default: return nil
        }
    }
    if !stroke.modifiers.isDisjoint(with: [.command, .control]) { return nil }

    // Read before the bare-letter mappings, which match on `charactersIgnoringModifiers` and would take `f` as `.favoriteSelected`.
    if stroke.modifiers == [.option], stroke.characters.lowercased() == "f" {
        return .toggleFavoritesFilter
    }

    if stroke.modifiers == [.option], stroke.characters.lowercased() == "i" {
        return .toggleImagesFilter
    }

    if stroke.modifiers == [.option], stroke.characters.lowercased() == "m" {
        return .mergeSelected(keepingSources: false)
    }
    if stroke.modifiers == [.option, .shift], stroke.characters.lowercased() == "m" {
        return .mergeSelected(keepingSources: true)
    }

    if stroke.modifiers == [.option], stroke.characters.lowercased() == "r" {
        return .revealSelected
    }

    switch stroke.keyCode {
    case KeyCode.escape:
        return .action(.escape)
    case KeyCode.returnKey:
        return .copySelected
    case KeyCode.up:
        return .cycleVariant(stroke.modifiers.contains(.shift) ? .previous : .next)
    case KeyCode.down:
        return .action(.beginEditing)
    default:
        break
    }

    if isSearching { return .forwardToSearchField }

    switch stroke.keyCode {
    case KeyCode.delete, KeyCode.forwardDelete: return .deleteSelected
    case KeyCode.tab: return .action(.beginEditing)
    default: break
    }

    guard let printable = stroke.printableCharacters else { return nil }

    if printable.lowercased() == "f" { return .favoriteSelected }
    if let index = Int(printable), (1...ClipFilter.allCases.count).contains(index) {
        return .action(.select(ClipFilter.allCases[index - 1]))
    }
    return .action(.beginSearch(printable))
}

func panelClaimsFromTap(_ stroke: KeyStroke, mappedTo command: KeyCommand?) -> Bool {
    if command != nil { return true }
    return stroke.modifiers.isDisjoint(with: [.command, .control])
}

private extension KeyStroke {
    var horizontalMove: SelectionMove? {
        switch keyCode {
        case KeyCode.left: .previous
        case KeyCode.right: .next
        default: nil
        }
    }

    var printableCharacters: String? {
        guard characters.count == 1, let scalar = characters.unicodeScalars.first else {
            return nil
        }
        // 0xF700–0xF8FF is the private-use block AppKit reports arrows and F-keys in.
        let isFunctionKey = (0xF700...0xF8FF).contains(Int(scalar.value))
        let unprintable = CharacterSet.controlCharacters.union(.illegalCharacters)
        return unprintable.contains(scalar) || isFunctionKey ? nil : characters
    }
}
