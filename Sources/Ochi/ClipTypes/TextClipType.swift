import AppKit
import SwiftUI

struct TextClipType: ClipType {
    let name = "Text clip"
    let filterFamily = ClipFilter.text

    func width(in shelf: ShelfSettings, imageAspect: CGFloat?) -> CGFloat {
        shelf.textCardWidth
    }

    func helpText(_ clip: Clip, _ context: CardContext) -> String {
        guard !clip.isVaulted else { return "Vaulted · \(clip.text ?? "")" }
        return clip.text ?? ""
    }

    func card(_ clip: Clip, _ context: CardContext) -> AnyView {
        if clip.isVaulted {
            return AnyView(
                VaultedTile(
                    clipID: clip.id,
                    mask: clip.text ?? "",
                    shelf: context.shelf,
                    onBandHover: context.onSecretBandHover,
                    onChipHover: context.onBitwardenChipHover,
                    sendToBitwarden: context.sendToBitwarden
                )
            )
        }
        return AnyView(
            TextTileBody(text: clip.text ?? "", shelf: context.shelf)
        )
    }

    /// A vaulted clip with no resolver or a vault miss declines the paste; never fall back to the masked `previewText`.
    func write(_ clip: Clip, to pasteboard: NSPasteboard, _ options: PasteOptions) async -> Bool {
        if clip.isVaulted {
            guard let resolve = options.awaitVaulted,
                  let plaintext = await resolve(clip.id)
            else { return false }
            pasteboard.clearContents()
            pasteboard.setString(plaintext, forType: .string)
            return true
        }
        guard let text = clip.text else { return false }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return true
    }
}

struct TextTileBody: View {
    let text: String
    let shelf: ShelfSettings

    var body: some View {
        Token.Palette.slateSink
            .overlay(alignment: .topLeading) {
                Text(text)
                    .font(shelf.bodyFont)
                    .lineSpacing(2)
                    .foregroundStyle(Token.Palette.boneWhite.opacity(0.92))
                    .lineLimit(shelf.textLineLimit)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, shelf.contentInset)
                    .padding(.top, shelf.contentInset)
                    .padding(.bottom, shelf.footerReserve)
                    .animation(Motion.contentFade, value: text)
            }
    }
}
