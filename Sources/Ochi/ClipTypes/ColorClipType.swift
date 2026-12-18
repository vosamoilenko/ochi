import AppKit
import SwiftUI

struct ColorClipType: ClipType {
    let name = "Color clip"
    let filterFamily = ClipFilter.colors

    func variants(for clip: Clip) -> [ClipVariant] {
        ColorFormat.allCases.map { ClipVariant(id: $0.rawValue, label: $0.label) }
    }

    func defaultVariant(for clip: Clip) -> ClipVariant? {
        let format = Preferences.shared.colorFormat
        return ClipVariant(id: format.rawValue, label: format.label)
    }

    func helpText(_ clip: Clip, _ context: CardContext) -> String {
        guard context.isPointingAtFormatLabel else {
            return clip.colorStops.count > 1 ? context.colorText(clip) : clip.colorHex ?? ""
        }
        return "\(context.colorFormat(clip).label) — click or ↑ / ⇧↑ to change notation"
    }

    func accessibilityLabel(_ clip: Clip, _ context: CardContext) -> String {
        let detail = context.colorText(clip).prefix(120)
        return detail.isEmpty ? name : "\(name). \(detail)"
    }

    func card(_ clip: Clip, _ context: CardContext) -> AnyView {
        AnyView(
            ColorTileBody(
                clip: clip,
                shelf: context.shelf,
                text: label(clip, in: context.colorFormat(clip)),
                isPointingAtLabel: context.isPointingAtFormatLabel,
                onLabelHover: context.onFormatLabelHover
            )
        )
    }

    func write(_ clip: Clip, to pasteboard: NSPasteboard, _ options: PasteOptions) async -> Bool {
        let string = clip.colorString(in: options.colorFormat)
        guard !string.isEmpty else { return false }
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
        return true
    }

    private func label(_ clip: Clip, in format: ColorFormat) -> String {
        clip.colorStops.count > 1 ? "" : clip.colorString(in: format)
    }
}

extension Clip {
    func colorString(in format: ColorFormat) -> String {
        guard kind == .color else { return "" }
        if colorStops.count > 1, let source = text, !source.isEmpty {
            return ColorParser.rewrite(source, in: format)
        }
        guard let colorHex else { return "" }
        return format.string(fromHex: colorHex) ?? colorHex
    }
}

// MARK: - Card

private struct ColorTileBody: View {
    let clip: Clip
    let shelf: ShelfSettings
    let text: String
    let isPointingAtLabel: Bool
    let onLabelHover: (Bool) -> Void

    var body: some View {
        let fill = clip.color ?? Token.Palette.slateSink
        let ink = Token.Palette.contrasting(on: fill)
        // Empty on a palette. `.overlay` on an empty `Text` would still draw the plate and steal the hover.
        return swatch(fill).overlay(alignment: .bottomLeading) {
            if !text.isEmpty { valueLabel(ink) }
        }
    }

    @ViewBuilder
    private func valueLabel(_ ink: Color) -> some View {
        Text(text)
            .font(shelf.heroFont)
            .foregroundStyle(ink)
            // Two lines: `oklab(...)` ellipsised on one line at the narrowest card, and this label is the string the card pastes.
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                ink.opacity(isPointingAtLabel ? 0.16 : 0),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .animation(Motion.hoverOverlay, value: isPointingAtLabel)
            .contentTransition(.numericText())
            .padding(.horizontal, shelf.contentInset - 5)
            .padding(.bottom, shelf.footerReserve)
            // Hit-tested on the plate, not the glyphs, so the gap between characters does not drop the hover.
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .onHover(perform: onLabelHover)
    }

    @ViewBuilder
    private func swatch(_ base: Color) -> some View {
        let stops = clip.colorStops.compactMap(Color.init(hexString:))
        if stops.count > 1 {
            LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing)
        } else {
            base
        }
    }
}
