import SwiftUI

enum Token {}

// MARK: - Color

extension Token {
    enum Palette {
        static let notchVoid = Color.black
        static let slateSink = Color(hex: 0x0D0D0F)
        static let graphiteRise = Color(hex: 0x1C1C1E)
        static let boneWhite = Color.white
        static let ashMid = Color.white.opacity(0.62)
        static let fogLow = Color.white.opacity(0.38)
        static let hairline = Color.white.opacity(0.08)
        static let hairlineHover = Color.white.opacity(0.18)
        static let slateLift = Color.white.opacity(0.04)

        static let amberPin = Color(hex: 0xE0A32E)
        static let success = Color(hex: 0x3DA35D)
        static let error = Color(hex: 0xE5484D)
        static let warning = Color(hex: 0xD9822B)

        static func contrasting(on fill: Color) -> Color {
            fill.relativeLuminance > 0.55 ? slateSink : boneWhite
        }

        static let tileScrim = LinearGradient(
            stops: [
                .init(color: .black.opacity(0.72), location: 0),
                .init(color: .clear, location: 1)
            ],
            startPoint: .bottom,
            endPoint: .top
        )
    }
}

// MARK: - Syntax

extension Token {
    enum Syntax {
        static let plain = Palette.boneWhite.opacity(0.86)
        static let keyword = Color(hex: 0xC98BE0)
        static let string = Color(hex: 0x9CCC7F)
        static let number = Color(hex: 0xD9A066)
        static let comment = Palette.boneWhite.opacity(0.42)
        static let entity = Color(hex: 0x6FB6EF)
        static let property = Color(hex: 0xE3C57E)
        static let meta = Color(hex: 0x63C0C9)

        static func color(for scope: CodeScope) -> Color {
            switch scope {
            case .keyword: keyword
            case .string: string
            case .number: number
            case .comment: comment
            case .entity: entity
            case .property: property
            case .meta: meta
            case .addition: Palette.success
            case .deletion: Palette.error
            case .plain: plain
            }
        }

        static let vividKeyword = Color(hex: 0xD070F0)
        static let vividString = Color(hex: 0x8CE05A)
        static let vividNumber = Color(hex: 0xF5A03C)
        static let vividEntity = Color(hex: 0x4FADFF)
        static let vividProperty = Color(hex: 0xFFD75F)
        static let vividMeta = Color(hex: 0x3FD8E5)

        static func vivid(for scope: CodeScope) -> Color {
            switch scope {
            case .keyword: vividKeyword
            case .string: vividString
            case .number: vividNumber
            case .comment: comment
            case .entity: vividEntity
            case .property: vividProperty
            case .meta: vividMeta
            case .addition: Palette.success
            case .deletion: Palette.error
            case .plain: plain
            }
        }

        static func mono(for scope: CodeScope) -> Color {
            switch scope {
            case .keyword, .entity: Palette.boneWhite
            case .string, .number, .property, .meta: Palette.boneWhite.opacity(0.72)
            case .comment: comment
            case .addition: Palette.success
            case .deletion: Palette.error
            case .plain: plain
            }
        }

        static func color(for scope: CodeScope, theme: ShelfSettings.CodeTheme) -> Color {
            switch theme {
            case .muted: color(for: scope)
            case .vivid: vivid(for: scope)
            case .mono: mono(for: scope)
            }
        }
    }
}

// MARK: - Liquid Glass

extension Token {
    enum Surface {
        /// A real `Glass` that renders nothing, so `.glassEffect` stays unconditional; wrapping it in an `if` changes view identity and the glaze pops in.
        static var none: Glass { .identity }

        static var shell: Glass { .regular }

        static var control: Glass { .regular.interactive() }

        static var controlHover: Glass { .regular.tint(Palette.hairlineHover).interactive() }

        static var overlay: Glass { .clear.interactive() }

        static var destructive: Glass { .regular.tint(Palette.error).interactive() }
    }
}

// MARK: - Metrics

extension Token {
    enum Metric {
        static let base: CGFloat = 4

        static let panelMinWidth: CGFloat = 640
        static let panelMaxWidth: CGFloat = 1100
        static let panelScreenInset: CGFloat = 80
        static let panelRadius: CGFloat = 22
        static let panelFlare: CGFloat = 9

        static let notchRadius: CGFloat = 10

        static let seamHeight: CGFloat = 32
        static let syntheticNotchWidth: CGFloat = 190
        static let glassMergeNone: CGFloat = 0
        static let controlRadius: CGFloat = 6

        static let panelPaddingTop: CGFloat = 10
        static let panelPaddingHorizontal: CGFloat = 12
        static let panelPaddingBottom: CGFloat = 12

        static let toolbarHeight: CGFloat = 28
        static let toolbarToShelf: CGFloat = 18

        static let tileWidth: CGFloat = 200
        static let textTileWidth: CGFloat = 188
        static let tileHeight: CGFloat = 170
        static let tileRadius: CGFloat = 14
        static let tileGap: CGFloat = 12

        static let debugPanelHeight: CGFloat = 138
        static let shelfToDebug: CGFloat = 10
        static func debugBlockHeight(enabled: Bool) -> CGFloat {
            enabled ? shelfToDebug + debugPanelHeight : 0
        }

        static let bottomPaneHeight: CGFloat = 240
        nonisolated static let bottomPaneHeightRange: ClosedRange<CGFloat> = 140...760
        static func clampBottomPaneHeight(_ value: CGFloat) -> CGFloat {
            min(max(value.rounded(), bottomPaneHeightRange.lowerBound), bottomPaneHeightRange.upperBound)
        }
        static let bottomPaneGripHeight: CGFloat = 10
        static let shelfToBottomPane: CGFloat = 12
        static func bottomPaneBlockHeight(open: Bool, height: CGFloat = bottomPaneHeight) -> CGFloat {
            open ? shelfToBottomPane + height : 0
        }

        static let pillContentHeight: CGFloat = 36
        static let pillRadius: CGFloat = 16
        static let pillPaddingH: CGFloat = 14
        static let pillWidth: CGFloat = 480
        static func pillHeight(seam: CGFloat) -> CGFloat {
            seam + pillContentHeight
        }

        static let vaultRowHeight: CGFloat = 24
        static let vaultHeaderHeight: CGFloat = 18

        static let chipPaddingH: CGFloat = 12
        static let chipPaddingV: CGFloat = 5

        static let searchFieldWidth: CGFloat = 220
        static let iconButtonSize: CGFloat = 24
        static let iconGlyph: CGFloat = 14
        static let overlayChipSize: CGFloat = 22
        static let overlayChipRadius: CGFloat = 7

        static let pullThreshold: CGFloat = 34
        static let pressSlop: CGFloat = 3
        static let pullGlyphSize: CGFloat = 30
        static let selectionBadgeSize: CGFloat = 18
        static let selectionRingWidth: CGFloat = 2
        static let sourceIconSize: CGFloat = 12
        static let edgeFade: CGFloat = 16

        static let settingsWidth: CGFloat = 460
        static let settingsSidebarWidth: CGFloat = 138
        static let settingsShellWidth: CGFloat = 700
        static let settingsGroupRadius: CGFloat = 10
        static let settingsGroupInset: CGFloat = 14
        static let settingsPadding: CGFloat = 20
        static let settingsMaxHeight: CGFloat = 610
        static let settingsMinScrollHeight: CGFloat = 230
        static let settingsScrollFade: CGFloat = 44
        static let settingsTitlebarInset: CGFloat = 14
        static let settingsSectionGap: CGFloat = 16
        static let settingsRowHeight: CGFloat = 28
        static let settingsRowGap: CGFloat = 8
        static let settingsGroupGap: CGFloat = 28
        static let settingsLabelGap: CGFloat = 4
        static let disabledOpacity: Double = 0.4
        static let welcomeHeight: CGFloat = 280
        static let hotkeyFieldWidth: CGFloat = 88
        static let hotkeyFieldRadius: CGFloat = 6
        static let focusRing: CGFloat = 2
        static let appIconSize: CGFloat = 16

        static let keyUnit: CGFloat = 22
        static let keyGap: CGFloat = 3
        static let keyRowGap: CGFloat = 5
        static let keyRadius: CGFloat = 5
        static let keyHeight: CGFloat = 24

        static func panelHeight(
            shelfHeight: CGFloat,
            debugHeight: CGFloat = 0,
            bottomPaneHeight: CGFloat = 0,
            paddingTop: CGFloat = panelPaddingTop,
            paddingBottom: CGFloat = panelPaddingBottom,
            toolbarToShelf: CGFloat = Token.Metric.toolbarToShelf
        ) -> CGFloat {
            shellHeight(
                shelfHeight: shelfHeight,
                debugHeight: debugHeight,
                paddingTop: paddingTop,
                paddingBottom: paddingBottom,
                toolbarToShelf: toolbarToShelf
            ) + bottomPaneHeight
        }

        static func shellHeight(
            shelfHeight: CGFloat,
            debugHeight: CGFloat = 0,
            paddingTop: CGFloat = panelPaddingTop,
            paddingBottom: CGFloat = panelPaddingBottom,
            toolbarToShelf: CGFloat = Token.Metric.toolbarToShelf
        ) -> CGFloat {
            paddingTop + toolbarHeight + toolbarToShelf + shelfHeight + debugHeight
                + paddingBottom
        }
    }
}

// MARK: - Type

extension Token {
    enum Typo {
        static let control = Font.system(size: 13, weight: .medium)
        static let controlActive = Font.system(size: 13, weight: .semibold)
        static let body = Font.system(size: 12, weight: .regular)
        static let bodyStrong = Font.system(size: 12, weight: .medium)
        static let meta = Font.system(size: 11, weight: .medium).monospacedDigit()

        /// Uppercased at the call site: `Font` cannot carry a text transform.
        static let sectionLabel = Font.system(size: 11, weight: .semibold)
        static let detail = Font.system(size: 11, weight: .regular)
        static let welcomeTitle = Font.system(size: 17, weight: .semibold)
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

    var relativeLuminance: Double {
        let components = NSColor(self).usingColorSpace(.sRGB) ?? .black
        func linear(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(components.redComponent)
            + 0.7152 * linear(components.greenComponent)
            + 0.0722 * linear(components.blueComponent)
    }
}
