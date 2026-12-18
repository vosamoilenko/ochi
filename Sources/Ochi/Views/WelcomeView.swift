import SwiftUI

struct WelcomeView: View {
    let openAccessibility: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Token.Metric.settingsSectionGap) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(Token.Palette.ashMid)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, Token.Metric.base)

            Text("Ochi is running.")
                .font(Token.Typo.welcomeTitle)
                .foregroundStyle(Token.Palette.boneWhite)
                .frame(maxWidth: .infinity, alignment: .center)

            VStack(alignment: .leading, spacing: Token.Metric.settingsRowGap) {
                paragraph(
                    "There is no window. Hover the notch, or press ⌥⌘K, and your clipboard "
                        + "history unfolds out of it."
                )
                paragraph(
                    "Give it Accessibility access and picking a clip pastes it straight into "
                        + "the app you were in. Without it, clips still land on the clipboard — "
                        + "you just press ⌘V yourself."
                )
            }

            Spacer(minLength: 0)

            HStack(spacing: Token.Metric.settingsRowGap) {
                Spacer(minLength: 0)
                ChipButton(title: "Not now", action: dismiss)
                ChipButton(title: "Open Accessibility Settings", isPrimary: true) {
                    openAccessibility()
                    dismiss()
                }
            }
        }
        .settingsSurface()
        .frame(height: Token.Metric.welcomeHeight)
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(Token.Typo.body)
            .foregroundStyle(Token.Palette.ashMid)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}
