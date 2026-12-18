import AppKit
import SwiftUI

protocol ClipType: Sendable {
    var name: String { get }

    var filterFamily: ClipFilter { get }

    func width(in shelf: ShelfSettings, imageAspect: CGFloat?) -> CGFloat

    @MainActor func variants(for clip: Clip) -> [ClipVariant]

    @MainActor func defaultVariant(for clip: Clip) -> ClipVariant?

    @MainActor func helpText(_ clip: Clip, _ context: CardContext) -> String

    @MainActor func accessibilityLabel(_ clip: Clip, _ context: CardContext) -> String

    @MainActor func footnote(_ clip: Clip, _ context: CardContext) -> CardFootnote?

    @MainActor func card(_ clip: Clip, _ context: CardContext) -> AnyView

    @MainActor func write(
        _ clip: Clip,
        to pasteboard: NSPasteboard,
        _ options: PasteOptions
    ) async -> Bool
}

extension ClipType {
    func width(in shelf: ShelfSettings, imageAspect: CGFloat?) -> CGFloat {
        shelf.cardWidth
    }

    @MainActor
    func variants(for clip: Clip) -> [ClipVariant] { [] }

    @MainActor
    func defaultVariant(for clip: Clip) -> ClipVariant? { variants(for: clip).first }

    @MainActor
    func accessibilityLabel(_ clip: Clip, _ context: CardContext) -> String {
        let detail = helpText(clip, context).prefix(120)
        return detail.isEmpty ? name : "\(name). \(detail)"
    }

    @MainActor
    func footnote(_ clip: Clip, _ context: CardContext) -> CardFootnote? { nil }
}

struct CardFootnote: Equatable {
    let symbol: String
    let text: String?

    init(symbol: String, text: String? = nil) {
        self.symbol = symbol
        self.text = text
    }
}

struct CardContext {
    let shelf: ShelfSettings
    let thumbnails: ThumbnailCache?
    let variant: (Clip) -> ClipVariant?
    let colorFormat: (Clip) -> ColorFormat
    let colorText: (Clip) -> String
    let translation: (Clip) -> TranslationService.State?
    /// `var`, not `let`: a `let` with a default value is dropped from the synthesised memberwise initialiser.
    var compression: (Clip) -> ImageCompressionService.State? = { _ in nil }
    /// `var` for the memberwise-initialiser default, as `compression`.
    var annotationCount: (Clip) -> Int? = { _ in nil }
    let isPointingAtFormatLabel: Bool
    let onFormatLabelHover: (Bool) -> Void

    /// `ClipTile` arbitrates the card through one `DragGesture(minimumDistance: 0)`; a child gesture on the band fires alongside it,
    /// so the band reports hover and the parent's hold decides.
    var onSecretBandHover: (Bool) -> Void = { _ in }

    var onBitwardenChipHover: (Bool) -> Void = { _ in }

    var sendToBitwarden: (() -> Void)?
}

struct PasteOptions {
    let plainOnly: Bool
    let variant: ClipVariant?
    let pair: LanguagePair?
    let optimization: ImageOptimization?
    let colorFormat: ColorFormat
    let blobs: BlobStore?
    /// Absent means the vault cannot be read; the masked `previewText` is never a fallback.
    let awaitVaulted: (@Sendable (UUID) async -> String?)?
    let awaitImageText: (@Sendable (UUID) async -> String?)?
    let awaitTranslation: (@Sendable (UUID, String, LanguagePair) async -> String?)?
    let awaitCompressed: (@Sendable (UUID, String, ImageOptimization) async -> Data?)?
    let awaitAnnotated: (@Sendable (UUID, String) async -> Data?)?

    init(
        plainOnly: Bool,
        variant: ClipVariant? = nil,
        pair: LanguagePair? = nil,
        optimization: ImageOptimization? = nil,
        colorFormat: ColorFormat = .hex,
        blobs: BlobStore? = nil,
        awaitVaulted: (@Sendable (UUID) async -> String?)? = nil,
        awaitImageText: (@Sendable (UUID) async -> String?)? = nil,
        awaitTranslation: (@Sendable (UUID, String, LanguagePair) async -> String?)? = nil,
        awaitCompressed: (@Sendable (UUID, String, ImageOptimization) async -> Data?)? = nil,
        awaitAnnotated: (@Sendable (UUID, String) async -> Data?)? = nil
    ) {
        self.plainOnly = plainOnly
        self.variant = variant
        self.pair = pair
        self.optimization = optimization
        self.colorFormat = colorFormat
        self.blobs = blobs
        self.awaitVaulted = awaitVaulted
        self.awaitImageText = awaitImageText
        self.awaitTranslation = awaitTranslation
        self.awaitCompressed = awaitCompressed
        self.awaitAnnotated = awaitAnnotated
    }
}

extension ClipKind {
    var type: any ClipType {
        switch self {
        case .text: TextClipType()
        case .code: CodeClipType()
        case .address: AddressClipType()
        case .link: LinkClipType()
        case .image: ImageClipType()
        case .color: ColorClipType()
        case .file: FileClipType()
        }
    }
}
