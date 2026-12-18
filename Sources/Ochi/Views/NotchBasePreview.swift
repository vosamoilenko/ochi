import AppKit
import SwiftUI

struct NotchBasePreview: View {
    let metrics: NotchMetrics
    let viz: VizSettings

    private var geometry: NotchGeometry? {
        guard let screen = NSScreen.main else { return nil }
        return NotchGeometry.resolve(
            for: screen,
            panelHeight: Token.Metric.seamHeight,
            metrics: metrics
        )
    }

    private var cutoutWidth: CGFloat { geometry?.notchBandWidth ?? Token.Metric.syntheticNotchWidth }
    private var seamHeight: CGFloat { geometry?.seamHeight ?? Token.Metric.seamHeight }
    private var stripSize: CGSize {
        VizStrip.size(settings: viz, stripWidth: geometry?.stripWidth ?? Token.Metric.syntheticNotchWidth)
    }
    private var stripWidth: CGFloat { stripSize.width }
    private var inset: CGFloat { geometry?.recordingInset ?? 0 }
    private var stripHeight: CGFloat { inset + stripSize.height }
    private var stripCorner: CGFloat { VizStrip.corner(settings: viz, metrics: metrics) }

    private static let desktop: CGFloat = 22

    var body: some View {
        VStack(spacing: Token.Metric.base + 2) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    backdrop
                    strip
                        .frame(width: stripWidth, height: stripHeight)
                        .offset(x: geo.size.width / 2 - stripWidth / 2)
                }
            }
            .frame(height: stripHeight + Self.desktop)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Token.Metric.tileRadius, style: .continuous))

            Text(readout)
                .font(Token.Typo.meta.monospacedDigit())
                .foregroundStyle(Token.Palette.fogLow)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, Token.Metric.base)
        .accessibilityHidden(true)
    }

    // MARK: Pieces

    private var strip: some View {
        VizStrip(
            tape: VizTape(),
            env: 0,
            settings: viz,
            seam: inset,
            corner: stripCorner
        )
            .opacity(viz.isEnabled ? 1 : 0.35)
    }

    private var readout: String {
        let base = String(
            format: "Cutout %.0f × %.0f pt · corner %.0f",
            cutoutWidth, seamHeight, metrics.radius
        )
        let pill = String(
            format: "Strip %.0f × %.0f pt · corner %.0f",
            stripWidth, stripHeight, stripCorner
        )
        let source = geometry?.isHardware == true
            ? "measured from this display"
            : "no cutout on this display — synthesized"
        return "\(base)\n\(pill)\n\(source)"
    }

    private var backdrop: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [Color(hex: 0x243046), Color(hex: 0x4C3A54), Color(hex: 0x6B5638)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            HStack(spacing: Token.Metric.base) {
                menuBarItem(width: 42)
                menuBarItem(width: 28)
                Spacer()
                menuBarItem(width: 34)
                menuBarItem(width: 20)
            }
            .padding(.horizontal, Token.Metric.base + 2)
            .frame(height: seamHeight)
        }
    }

    private func menuBarItem(width: CGFloat) -> some View {
        Capsule()
            .fill(Token.Palette.boneWhite.opacity(0.35))
            .frame(width: width, height: 5)
    }
}
