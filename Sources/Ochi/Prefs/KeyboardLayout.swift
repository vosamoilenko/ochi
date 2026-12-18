import AppKit
import Carbon.HIToolbox

struct KeyCap: Identifiable, Sendable {
    let id: String
    let label: String
    let keyCode: UInt16?
    let modifier: NSEvent.ModifierFlags?
    let width: Double
}

enum KeyboardLayout {
    static let ansi: [[KeyCap]] = [numberRow, tabRow, homeRow, shiftRow, bottomRow]

    static func lit(by binding: HotkeyBinding) -> Set<KeyCap.ID> {
        var result: Set<KeyCap.ID> = []
        for cap in ansi.flatMap({ $0 }) {
            if let modifier = cap.modifier, matches(modifier, binding.modifiers) {
                result.insert(cap.id)
            }
            if let keyCode = cap.keyCode, UInt32(keyCode) == binding.keyCode {
                result.insert(cap.id)
            }
        }
        return result
    }

    private static func matches(_ modifier: NSEvent.ModifierFlags, _ carbon: UInt32) -> Bool {
        switch modifier {
        case .command: return carbon & UInt32(cmdKey) != 0
        case .option: return carbon & UInt32(optionKey) != 0
        case .control: return carbon & UInt32(controlKey) != 0
        case .shift: return carbon & UInt32(shiftKey) != 0
        default: return false
        }
    }

    // MARK: - Rows

    private static func key(_ id: String, _ label: String, _ code: Int, width: Double = 1) -> KeyCap {
        KeyCap(id: id, label: label, keyCode: UInt16(code), modifier: nil, width: width)
    }

    private static func mod(
        _ id: String, _ label: String, _ flag: NSEvent.ModifierFlags, width: Double = 1
    ) -> KeyCap {
        KeyCap(id: id, label: label, keyCode: nil, modifier: flag, width: width)
    }

    private static let numberRow: [KeyCap] = [
        key("1", "1", kVK_ANSI_1), key("2", "2", kVK_ANSI_2), key("3", "3", kVK_ANSI_3),
        key("4", "4", kVK_ANSI_4), key("5", "5", kVK_ANSI_5), key("6", "6", kVK_ANSI_6),
        key("7", "7", kVK_ANSI_7), key("8", "8", kVK_ANSI_8), key("9", "9", kVK_ANSI_9),
        key("0", "0", kVK_ANSI_0), key("-", "-", kVK_ANSI_Minus), key("=", "=", kVK_ANSI_Equal),
        key("delete", "⌫", kVK_Delete, width: 3)
    ]

    private static let tabRow: [KeyCap] = [
        key("tab", "⇥", kVK_Tab, width: 1.5),
        key("Q", "Q", kVK_ANSI_Q), key("W", "W", kVK_ANSI_W), key("E", "E", kVK_ANSI_E),
        key("R", "R", kVK_ANSI_R), key("T", "T", kVK_ANSI_T), key("Y", "Y", kVK_ANSI_Y),
        key("U", "U", kVK_ANSI_U), key("I", "I", kVK_ANSI_I), key("O", "O", kVK_ANSI_O),
        key("P", "P", kVK_ANSI_P),
        key("[", "[", kVK_ANSI_LeftBracket), key("]", "]", kVK_ANSI_RightBracket),
        key("\\", "\\", kVK_ANSI_Backslash, width: 1.5)
    ]

    private static let homeRow: [KeyCap] = [
        key("capslock", "⇪", kVK_CapsLock, width: 1.75),
        key("A", "A", kVK_ANSI_A), key("S", "S", kVK_ANSI_S), key("D", "D", kVK_ANSI_D),
        key("F", "F", kVK_ANSI_F), key("G", "G", kVK_ANSI_G), key("H", "H", kVK_ANSI_H),
        key("J", "J", kVK_ANSI_J), key("K", "K", kVK_ANSI_K), key("L", "L", kVK_ANSI_L),
        key(";", ";", kVK_ANSI_Semicolon), key("'", "'", kVK_ANSI_Quote),
        key("return", "↩", kVK_Return, width: 2.25)
    ]

    private static let shiftRow: [KeyCap] = [
        mod("shift-left", "⇧", .shift, width: 2.25),
        key("Z", "Z", kVK_ANSI_Z), key("X", "X", kVK_ANSI_X), key("C", "C", kVK_ANSI_C),
        key("V", "V", kVK_ANSI_V), key("B", "B", kVK_ANSI_B), key("N", "N", kVK_ANSI_N),
        key("M", "M", kVK_ANSI_M),
        key(",", ",", kVK_ANSI_Comma), key(".", ".", kVK_ANSI_Period), key("/", "/", kVK_ANSI_Slash),
        mod("shift-right", "⇧", .shift, width: 2.75)
    ]

    private static let bottomRow: [KeyCap] = [
        key("fn", "fn", kVK_Function),
        mod("control-left", "⌃", .control),
        mod("option-left", "⌥", .option),
        mod("command-left", "⌘", .command, width: 1.25),
        key("space", "space", kVK_Space, width: 3.5),
        mod("command-right", "⌘", .command, width: 1.25),
        mod("option-right", "⌥", .option),
        mod("control-right", "⌃", .control),
        key("left", "←", kVK_LeftArrow), key("up", "↑", kVK_UpArrow),
        key("down", "↓", kVK_DownArrow), key("right", "→", kVK_RightArrow)
    ]
}
