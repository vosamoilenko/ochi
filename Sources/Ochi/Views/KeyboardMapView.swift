import SwiftUI

struct KeyboardMapView: View {
    let lit: Set<KeyCap.ID>

    var body: some View {
        VStack(spacing: Token.Metric.keyRowGap) {
            ForEach(Array(KeyboardLayout.ansi.enumerated()), id: \.offset) { _, row in
                HStack(spacing: Token.Metric.keyGap) {
                    ForEach(row) { cap in
                        capView(cap)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func capView(_ cap: KeyCap) -> some View {
        let isLit = lit.contains(cap.id)
        let shape = RoundedRectangle(cornerRadius: Token.Metric.keyRadius, style: .continuous)
        return Text(cap.label)
            .font(Token.Typo.meta)
            .foregroundStyle(isLit ? Token.Palette.contrasting(on: Token.Palette.amberPin) : Token.Palette.ashMid)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: cap.width * Token.Metric.keyUnit, height: Token.Metric.keyHeight)
            .background {
                if isLit {
                    shape.fill(Token.Palette.amberPin)
                }
            }
            .glassEffect(isLit ? Token.Surface.none : Token.Surface.control, in: shape)
            .overlay(shape.strokeBorder(Token.Palette.hairline, lineWidth: isLit ? 0 : 1))
    }
}
