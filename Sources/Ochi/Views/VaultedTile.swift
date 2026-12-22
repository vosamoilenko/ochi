import SwiftUI

struct VaultedTile: View {
    let clipID: UUID
    let mask: String
    let shelf: ShelfSettings

    var onBandHover: (Bool) -> Void = { _ in }

    var onChipHover: (Bool) -> Void = { _ in }

    var sendToBitwarden: (() -> Void)?

    private var reveals: RevealState { RevealState.shared }

    @State private var isHovered = false

    private var revealed: String? { reveals.text(for: clipID) }

    var body: some View {
        Token.Palette.slateSink
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    heading
                    hero
                    Spacer(minLength: 2)
                    band
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, shelf.contentInset)
                .padding(.top, shelf.contentInset)
                .padding(.bottom, shelf.footerReserve)
            }
            .overlay(alignment: .topTrailing) { bitwardenChip }
            .modifier(HoverReporter(isActive: sendToBitwarden != nil) { isHovered = $0 })
            .clipped()
    }

    @ViewBuilder
    private var bitwardenChip: some View {
        if let sendToBitwarden, isHovered {
            HStack(spacing: 3) {
                Image(systemName: "lock.rectangle.stack")
                    .font(.system(size: 9, weight: .semibold))
                Text("Send to Bitwarden")
                    .font(shelf.vaultChipFont)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Token.Palette.boneWhite)
            .padding(.horizontal, Token.Metric.base + 2)
            .padding(.vertical, 3)
            .glassEffect(Token.Surface.overlay, in: Capsule(style: .continuous))
            .padding(.top, shelf.contentInset)
            .padding(.trailing, shelf.contentInset + Token.Metric.overlayChipSize + Token.Metric.base)
            // No gesture: a `Button` here does not reliably win against the card's `DragGesture(minimumDistance: 0)`;
            // `ClipTile.press` decides at mouse-up.
            .onHover(perform: onChipHover)
            .transition(.opacity)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Send to Bitwarden")
            .accessibilityAction { sendToBitwarden() }
            .help("Writes this secret to Bitwarden as a new login. bw must already be unlocked.")
        }
    }

    private var heading: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.fill")
                .font(.system(size: shelf.vaultGlyphSize, weight: .semibold))
            Text("Vaulted")
                .font(shelf.vaultLabelFont)
                .lineLimit(1)
        }
        .foregroundStyle(Token.Palette.warning)
    }

    private var hero: some View {
        Text(mask)
            .font(shelf.heroFont)
            .foregroundStyle(Token.Palette.boneWhite)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private var band: some View {
        VStack(alignment: .leading, spacing: 3) {
            Rectangle()
                .fill(Token.Palette.hairline)
                .frame(height: 1)
            Text(revealed ?? mask)
                .font(shelf.codeFont)
                .foregroundStyle(Token.Palette.fogLow)
                .lineLimit(2)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .blur(radius: isBlurred ? max(3.5, shelf.codeFontSize * 0.42) : 0)
                .accessibilityHidden(isBlurred)
        }
        // No gesture: a child gesture here either loses to the card's press or fires with it; `ClipTile.beginHold` checks hover.
        .onHover(perform: onBandHover)
    }

    private var isBlurred: Bool { revealed == nil }
}

/// The report is conditional, not the attachment: swapping the view on a preference drops the card's `@State` mid-pointer.
private struct HoverReporter: ViewModifier {
    let isActive: Bool
    let report: (Bool) -> Void

    func body(content: Content) -> some View {
        content.onHover { hovering in
            guard isActive else { return }
            report(hovering)
        }
    }
}
