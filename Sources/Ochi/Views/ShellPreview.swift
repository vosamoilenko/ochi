import SwiftUI

struct ShellPreview: View {
    let glass: GlassSettings
    let panelHeight: CGFloat

    private static let scale: CGFloat = 0.406
    private static let width: CGFloat = Token.Metric.panelMinWidth * scale
    private var height: CGFloat { panelHeight * Self.scale }

    var body: some View {
        VStack(spacing: Token.Metric.base + 2) {
            ZStack(alignment: .top) {
                backdrop
                shell
            }
            .frame(height: height + Token.Metric.settingsRowGap * 2)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Token.Metric.tileRadius, style: .continuous))

            Text("A stand-in backdrop, not your desktop. Pin the panel open to judge it for real.")
                .font(Token.Typo.detail)
                .foregroundStyle(Token.Palette.fogLow)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, Token.Metric.base)
        .accessibilityHidden(true)
    }

    private var shell: some View {
        Color.clear
            .frame(width: Self.width, height: height)
            .background(alignment: .top) {
                Token.Palette.notchVoid
                    .frame(height: glass.seamHeight(measured: Token.Metric.seamHeight) * Self.scale)
            }
            .background { shape().fill(glass.scrim) }
            .glassEffect(glass.glass, in: shape())
            .overlay {
                shape(isClosed: false)
                    .stroke(glass.rim, lineWidth: 1)
                    .mask(glass.rimMask)
            }
            .clipShape(shape())
    }

    private func shape(isClosed: Bool = true) -> NotchShape {
        NotchShape(
            flare: CGFloat(glass.flare) * Self.scale,
            bottomRadius: CGFloat(glass.cornerRadius) * Self.scale,
            isClosed: isClosed
        )
    }

    private var backdrop: some View {
        LinearGradient(
            colors: [Color(hex: 0x2A3550), Color(hex: 0x4A3B52), Color(hex: 0x6E5638)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            GeometryReader { proxy in
                let size = min(proxy.size.width, proxy.size.height)
                Circle()
                    .fill(Token.Palette.boneWhite.opacity(0.16))
                    .frame(width: size * 1.4, height: size * 1.4)
                    .blur(radius: 24)
                    .offset(x: proxy.size.width * 0.62, y: -size * 0.3)
            }
        }
    }
}
