import AppKit
import SwiftUI

struct TextClipType: ClipType {
    let name = "Text clip"
    let filterFamily = ClipFilter.text

    static let originalVariantID = "text.original"

    func width(in shelf: ShelfSettings, imageAspect: CGFloat?) -> CGFloat {
        shelf.textCardWidth
    }

    func variants(for clip: Clip) -> [ClipVariant] {
        guard !clip.isVaulted else { return [] }
        guard let text = clip.text, !text.isEmpty else { return [] }
        let service = TranslationService.shared
        let pairs = service.pairs.filter { service.isApplicable($0, for: clip) }
        let derived = pairs.map { ClipVariant(id: $0.id.uuidString, label: $0.label) }
        guard !derived.isEmpty else { return [] }
        return [ClipVariant(id: Self.originalVariantID, label: "Original")] + derived
    }

    /// Returns nil for a stale id: Settings can remove a pair while a card is stepped onto it, and the card then falls back to the original.
    @MainActor
    static func pair(for variant: ClipVariant?) -> LanguagePair? {
        guard let variant, variant.id != originalVariantID else { return nil }
        return TranslationService.shared.pairs.first { $0.id.uuidString == variant.id }
    }

    func helpText(_ clip: Clip, _ context: CardContext) -> String {
        guard !clip.isVaulted else { return "Vaulted · \(clip.text ?? "")" }
        return Self.displayed(clip, context).text
    }

    func footnote(_ clip: Clip, _ context: CardContext) -> CardFootnote? {
        guard let pair = Self.pair(for: context.variant(clip)) else { return nil }
        return CardFootnote(symbol: "translate", text: pair.label)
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
        let displayed = Self.displayed(clip, context)
        return AnyView(
            TextTileBody(text: displayed.text, isPending: displayed.isPending, shelf: context.shelf)
        )
    }

    @MainActor
    private static func displayed(_ clip: Clip, _ context: CardContext) -> (text: String, isPending: Bool) {
        let source = clip.text ?? ""
        switch context.translation(clip) {
        case .done(let translated): return (translated, false)
        case .running: return (source, true)
        case .failed, .needsDownload, nil: return (source, false)
        }
    }

    /// A vaulted clip with no resolver or a vault miss declines the paste; never fall back to the masked `previewText`.
    func write(_ clip: Clip, to pasteboard: NSPasteboard, _ options: PasteOptions) async -> Bool {
        if clip.isVaulted {
            guard let resolve = options.awaitVaulted,
                  let plaintext = await resolve(clip.id)
            else { return false }
            // Never feed credential plaintext into a derived resolver, even if a stale option carries one.
            pasteboard.clearContents()
            pasteboard.setString(plaintext, forType: .string)
            return true
        }
        guard let text = clip.text else { return false }
        var payload = text
        if let pair = options.pair, let resolve = options.awaitTranslation {
            guard let translated = await resolve(clip.id, text, pair), !translated.isEmpty else {
                return false
            }
            payload = translated
        }
        pasteboard.clearContents()
        pasteboard.setString(payload, forType: .string)
        return true
    }
}

struct TextTileBody: View {
    let text: String
    let isPending: Bool
    let shelf: ShelfSettings

    var body: some View {
        Token.Palette.slateSink
            .overlay(alignment: .topLeading) {
                Text(text)
                    .font(shelf.bodyFont)
                    .lineSpacing(2)
                    .foregroundStyle(Token.Palette.boneWhite.opacity(isPending ? 0.45 : 0.92))
                    .lineLimit(shelf.textLineLimit)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, shelf.contentInset)
                    .padding(.top, shelf.contentInset)
                    .padding(.bottom, shelf.footerReserve)
                    .animation(Motion.contentFade, value: text)
                    .animation(Motion.contentFade, value: isPending)
            }
    }
}
