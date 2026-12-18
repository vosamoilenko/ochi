import SwiftUI

/// Every literal the face and its settings draw with. Views never spell out a hex code, a radius
/// or a font size of their own. Taken from NotchClipboard's DESIGN.md tokens, keeping only the
/// ones used here.
enum Token {}

// MARK: - Color

extension Token {
    enum Palette {
        /// The cutout. Must match the physical notch exactly, which is why this is the one place
        /// pure black is allowed.
        static let notchVoid = Color.black
        static let slateSink = Color(hex: 0x0D0D0F)
        static let boneWhite = Color.white
        static let ashMid = Color.white.opacity(0.62)
        static let fogLow = Color.white.opacity(0.38)
        static let hairline = Color.white.opacity(0.08)
        static let hairlineHover = Color.white.opacity(0.18)
        /// The settings group card — one step off `slateSink`. A fill this faint only exists to
        /// gather rows into a plate.
        static let slateLift = Color.white.opacity(0.04)
        static let amberPin = Color(hex: 0xE0A32E)
        static let error = Color(hex: 0xE5484D)
    }
}

// MARK: - Glass

extension Token {
    /// macOS 26 Liquid Glass, one entry per role. `.identity` is the resting value where a
    /// control only glazes on hover: a real `Glass` that renders nothing, so the modifier stays
    /// unconditional and the glaze grows instead of popping in.
    enum Surface {
        static var none: Glass { .identity }
        static var control: Glass { .regular.interactive() }
        static var destructive: Glass { .regular.tint(Palette.error).interactive() }
    }
}

// MARK: - Metrics

extension Token {
    enum Metric {
        static let base: CGFloat = 4
        /// The concave flare under the wing's outer top corner.
        static let panelFlare: CGFloat = 9
        /// Bottom corner radius of the hardware cutout. macOS reports the notch's size but not
        /// its corners, so this is a measured constant. The wing rounds with it: a larger corner
        /// on a 32pt-tall band reads as a blob next to the real hardware.
        static let notchRadius: CGFloat = 10
        /// The cutout height on displays that have no cutout.
        static let seamHeight: CGFloat = 32
        /// The cutout width on displays that have no cutout.
        static let syntheticNotchWidth: CGFloat = 190
        static let tileRadius: CGFloat = 14
        static let chipPaddingH: CGFloat = 12
        static let chipPaddingV: CGFloat = 5
        /// The inset card behind one section's rows, and the horizontal room the rows get inside
        /// it. The section label hangs outside the card, indented to match.
        static let settingsGroupRadius: CGFloat = 10
        static let settingsGroupInset: CGFloat = 14
        static let settingsPadding: CGFloat = 20
        static let settingsSectionGap: CGFloat = 16
        static let settingsRowHeight: CGFloat = 28
        static let settingsRowGap: CGFloat = 8
        /// Between two sections. Has to beat every gap inside a section, or the groups stop
        /// grouping.
        static let settingsGroupGap: CGFloat = 28
        /// A section label to its own first row, the tightest gap in the form.
        static let settingsLabelGap: CGFloat = 4
        /// A disabled settings row. The controls are hand-drawn and none of them dim themselves,
        /// so the row does it for them.
        static let disabledOpacity: Double = 0.4
    }
}

// MARK: - Type

extension Token {
    enum Typo {
        static let control = Font.system(size: 13, weight: .medium)
        static let controlActive = Font.system(size: 13, weight: .semibold)
        /// Tabular digits, proportional everything else.
        static let meta = Font.system(size: 11, weight: .medium).monospacedDigit()
        /// Uppercased at the call site; `Font` cannot carry a text transform.
        static let sectionLabel = Font.system(size: 11, weight: .semibold)
        static let detail = Font.system(size: 11, weight: .regular)
    }
}

// MARK: - Color helpers

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    /// Back to the 24-bit form settings store. Alpha is dropped: opacity is its own preference
    /// everywhere a stored colour is used.
    var hexValue: UInt32 {
        let srgb = NSColor(self).usingColorSpace(.sRGB) ?? .black
        func channel(_ value: CGFloat) -> UInt32 {
            UInt32((max(0, min(1, value)) * 255).rounded())
        }
        return channel(srgb.redComponent) << 16
            | channel(srgb.greenComponent) << 8
            | channel(srgb.blueComponent)
    }
}
