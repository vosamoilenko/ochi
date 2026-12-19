import Carbon.HIToolbox
import Foundation
import Testing

@testable import Ochi

@Suite("Keyboard layout")
struct KeyboardLayoutTests {
    private static let allDefaults: [HotkeyBinding] = [
        .default, .pastePlainDefault, .pasteFileDefault, .transcribePaneDefault
    ]

    @Test func everyDefaultLightsItsOwnCap() {
        for binding in Self.allDefaults {
            let lit = KeyboardLayout.lit(by: binding)
            #expect(!lit.isEmpty, "\(binding.displayString) lit nothing")

            let cap = KeyboardLayout.ansi.flatMap { $0 }.first { $0.keyCode == UInt16(binding.keyCode) }
            #expect(cap != nil)
            if let cap { #expect(lit.contains(cap.id)) }

            #expect(lit.contains("command-left") == (binding.modifiers & UInt32(cmdKey) != 0))
            #expect(lit.contains("option-left") == (binding.modifiers & UInt32(optionKey) != 0))
            #expect(lit.contains("control-left") == (binding.modifiers & UInt32(controlKey) != 0))
            #expect(lit.contains("shift-left") == (binding.modifiers & UInt32(shiftKey) != 0))
        }
    }

    @Test func everyKeycodeIsUnique() {
        let codes = KeyboardLayout.ansi.flatMap { $0 }.compactMap { $0.keyCode }
        #expect(codes.count == Set(codes).count)
    }

    @Test func rowWidthsSumEqual() {
        let sums = KeyboardLayout.ansi.map { row in row.reduce(0) { $0 + $1.width } }
        #expect(Set(sums).count == 1, "row widths disagree: \(sums)")
    }

    @Test func unmappedKeycodeLightsOnlyModifiers() {
        let mapped = Set(KeyboardLayout.ansi.flatMap { $0 }.compactMap { $0.keyCode })
        var stray: UInt32 = 0
        while mapped.contains(UInt16(stray)) { stray += 1 }

        let binding = HotkeyBinding(keyCode: stray, modifiers: UInt32(cmdKey | optionKey), label: nil)
        let lit = KeyboardLayout.lit(by: binding)

        #expect(lit == ["command-left", "command-right", "option-left", "option-right"])
    }
}
