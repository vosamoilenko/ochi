import SwiftUI

struct VizPaletteChooser: View {
    @Binding var selection: VizPaletteKind

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: Token.Metric.base * 1.5) {
            Text("Palette")
                .font(Token.Typo.control)
                .foregroundStyle(Token.Palette.boneWhite)

            HStack(spacing: Token.Metric.base) {
                ForEach(VizPaletteKind.allCases) { kind in
                    Button {
                        selection = kind
                    } label: {
                        swatch(kind)
                    }
                    .buttonStyle(.plain)
                    .help(kind.title)
                    .accessibilityLabel(kind.title)
                }
            }

            Text("Notch is the app's own — bone white on black with the record light for an "
                + "accent.")
                .font(Token.Typo.detail)
                .foregroundStyle(Token.Palette.fogLow)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Token.Metric.base)
        .opacity(isEnabled ? 1 : Token.Metric.disabledOpacity)
    }

    private func swatch(_ kind: VizPaletteKind) -> some View {
        let palette = kind.palette
        let isSelected = kind == selection
        return VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(palette.ink(.ground, 1))
                .frame(width: 44, height: 20)
                .overlay {
                    HStack(spacing: 3) {
                        Capsule().fill(palette.ink(.ink, 1)).frame(width: 14, height: 3)
                        Capsule().fill(palette.ink(.accent, 1)).frame(width: 7, height: 3)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(
                            isSelected ? Token.Palette.boneWhite : Token.Palette.hairline,
                            lineWidth: isSelected ? 1.5 : 1
                        )
                }
            Text(kind.title)
                .font(Token.Typo.meta)
                .foregroundStyle(
                    isSelected ? Token.Palette.boneWhite : Token.Palette.fogLow
                )
        }
    }
}
