import SwiftUI

struct ShelfSettings: Codable, Equatable, Sendable {
    enum FrameStyle: String, Codable, CaseIterable, Sendable, Identifiable {
        case none
        case even
        case print

        var id: String { rawValue }

        var label: String {
            switch self {
            case .none: "None"
            case .even: "Even"
            case .print: "Print"
            }
        }
    }

    enum ImageFit: String, Codable, CaseIterable, Sendable, Identifiable {
        case crop
        case fit
        case aspect

        var id: String { rawValue }

        var label: String {
            switch self {
            case .crop: "Crop"
            case .fit: "Fit"
            case .aspect: "Aspect"
            }
        }
    }

    enum CodeTheme: String, Codable, CaseIterable, Sendable, Identifiable {
        case muted
        case vivid
        case mono

        var id: String { rawValue }

        var label: String {
            switch self {
            case .muted: "Muted"
            case .vivid: "Vivid"
            case .mono: "Mono"
            }
        }
    }

    // MARK: Card

    var cardScale: Double = 0.72

    var imageFit: ImageFit = .crop

    // MARK: Code

    var codeTheme: CodeTheme = .muted

    var codeFontScale: Double = 1.0

    // MARK: Frame

    var frameStyle: FrameStyle = .print
    var framePadding: Double = 4
    var frameOpacity: Double = 1.0

    // MARK: Row edges

    var fadeLeading = true
    var fadeTrailing = true
    var fadeExtent: Double = 0.06

    // MARK: Derived — card

    var cardHeight: CGFloat { scaled(Token.Metric.tileHeight) }
    var cardWidth: CGFloat { scaled(Token.Metric.tileWidth) }
    var textCardWidth: CGFloat { scaled(Token.Metric.textTileWidth) }

    var cardRadius: CGFloat { max(6, scaled(Token.Metric.tileRadius)) }

    var cardGap: CGFloat { max(Token.Metric.base + 2, scaled(Token.Metric.tileGap)) }

    var cardPitch: CGFloat { cardWidth + frameInset * 2 + cardGap }

    var contentInset: CGFloat { max(Token.Metric.base + 2, scaled(Token.Metric.tileGap)) }

    var footerReserve: CGFloat {
        footerOnMat ? 0 : footerBandHeight + contentInset
    }

    var footerIconSize: CGFloat { max(10, scaled(Token.Metric.sourceIconSize)) }

    var footerBandHeight: CGFloat {
        footerIconSize + contentInset
    }

    var footerOnMat: Bool { frameStyle == .print }

    var textLineLimit: Int {
        let available = cardHeight - contentInset - footerReserve
        return max(2, Int(available / textLineHeight))
    }

    var imageScrimHeight: CGFloat {
        footerOnMat ? 0 : max(footerReserve, cardHeight * 0.33)
    }

    var imageContentMode: ContentMode {
        imageFit == .crop ? .fill : .fit
    }

    var fileIconSize: CGFloat { max(20, scaled(Self.referenceFileIconSize)) }

    // MARK: Derived — link card

    var linkImageHeight: CGFloat { (cardHeight * 0.48).rounded() }

    var linkIconSize: CGFloat { max(12, scaled(Self.referenceLinkIconSize)) }

    var linkChipOverhang: CGFloat { (linkIconSize * 0.55).rounded() }

    // MARK: Derived — the hero slot

    var heroSize: CGFloat { max(12, scaled(Self.referenceHeroSize)) }

    var heroFont: Font {
        .system(size: heroSize, weight: .semibold)
    }

    // MARK: Derived — the body slot

    var bodySize: CGFloat { max(9, scaled(Self.referenceBodySize)) }

    var bodyFont: Font {
        .system(size: bodySize, weight: .regular)
    }

    var bodyStrongFont: Font {
        .system(size: bodySize, weight: .medium)
    }

    var metaSize: CGFloat { max(8, bodySize - 1) }

    var metaFont: Font {
        .system(size: metaSize, weight: .medium).monospacedDigit()
    }

    var textLineHeight: CGFloat { (bodySize * Self.textLineFactor + Self.textLineSpacing).rounded() }

    // MARK: Derived — vaulted card

    var vaultLabelSize: CGFloat { max(9, scaled(Self.referenceVaultLabelSize)) }

    var vaultLabelFont: Font {
        .system(size: vaultLabelSize, weight: .semibold)
    }

    var vaultGlyphSize: CGFloat { max(8, vaultLabelSize - 1) }

    var vaultChipFont: Font {
        .system(size: vaultLabelSize, weight: .medium)
    }

    // MARK: Derived — code card

    var codeFontSize: CGFloat {
        max(9, (scaled(Self.referenceCodeSize) * Self.codeFontScaleRange.clamp(codeFontScale)).rounded())
    }

    var codeFont: Font {
        .system(size: codeFontSize, design: .monospaced)
    }

    var codeBadgeFont: Font {
        .system(
            size: max(8, (scaled(Self.referenceCodeBadgeSize) * Self.codeFontScaleRange.clamp(codeFontScale)).rounded()),
            weight: .semibold
        )
        .monospacedDigit()
    }

    var codeLineLimit: Int {
        let available = cardHeight - contentInset - footerReserve
        return max(2, Int(available / (codeFontSize * Self.codeLineFactor)) - 1)
    }

    // MARK: Derived — frame

    var isFrameEnabled: Bool { frameStyle != .none }

    var frameInset: CGFloat { isFrameEnabled ? CGFloat(framePadding) : 0 }

    var frameRadius: CGFloat { cardRadius + frameInset }

    var frameFill: Color {
        isFrameEnabled ? Token.Palette.boneWhite.opacity(frameOpacity) : .clear
    }

    /// Not `Palette.contrasting`: that reads luminance and ignores alpha, so a translucent mat would get the wrong ring.
    var frameContrast: Color {
        frameOpacity > 0.5 ? Token.Palette.slateSink : Token.Palette.boneWhite
    }

    var rowHeight: CGFloat {
        cardHeight + frameInset * 2 + (footerOnMat ? footerBandHeight : 0)
    }

    // MARK: Derived — row edges

    func edgeStops(inside: Color, outside: Color) -> [Gradient.Stop] {
        let extent = Self.fadeExtentRange.clamp(fadeExtent)
        return [
            .init(color: fadeLeading ? outside : inside, location: 0),
            .init(color: inside, location: fadeLeading ? extent : 0),
            .init(color: inside, location: fadeTrailing ? 1 - extent : 1),
            .init(color: fadeTrailing ? outside : inside, location: 1)
        ]
    }

    var edgeMask: LinearGradient {
        LinearGradient(
            stops: edgeStops(inside: .black, outside: .clear),
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    var leadingPadding: CGFloat { fadeLeading ? Token.Metric.edgeFade : 0 }
    var trailingPadding: CGFloat { fadeTrailing ? Token.Metric.edgeFade : 0 }

    // MARK: Codable

    init() {}

    /// Every key optional: the synthesized decoder is all-or-nothing, so a new field would reset every stored value.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func stored<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decode(T.self, forKey: key)) ?? fallback
        }
        let defaults = ShelfSettings()
        cardScale = stored(.cardScale, defaults.cardScale)
        imageFit = stored(.imageFit, defaults.imageFit)
        frameStyle = stored(.frameStyle, defaults.frameStyle)
        framePadding = stored(.framePadding, defaults.framePadding)
        frameOpacity = stored(.frameOpacity, defaults.frameOpacity)
        fadeLeading = stored(.fadeLeading, defaults.fadeLeading)
        fadeTrailing = stored(.fadeTrailing, defaults.fadeTrailing)
        fadeExtent = stored(.fadeExtent, defaults.fadeExtent)
        codeTheme = stored(.codeTheme, defaults.codeTheme)
        codeFontScale = stored(.codeFontScale, defaults.codeFontScale)
    }

    // MARK: Clamping

    var clamped: ShelfSettings {
        var copy = self
        copy.cardScale = Self.cardScaleRange.clamp(cardScale)
        copy.framePadding = Self.framePaddingRange.clamp(framePadding)
        copy.frameOpacity = Self.opacityRange.clamp(frameOpacity)
        copy.fadeExtent = Self.fadeExtentRange.clamp(fadeExtent)
        copy.codeFontScale = Self.codeFontScaleRange.clamp(codeFontScale)
        return copy
    }

    // MARK: Ranges

    static let cardScaleRange: ClosedRange<Double> = 0.5...1.0
    static let framePaddingRange: ClosedRange<Double> = 0...12
    static let opacityRange: ClosedRange<Double> = 0...1
    static let fadeExtentRange: ClosedRange<Double> = 0.01...0.3
    static let aspectWidthBand: ClosedRange<CGFloat> = 0.55...1.7
    static let codeFontScaleRange: ClosedRange<Double> = 0.8...1.4

    // MARK: Private

    private static let textLineFactor: CGFloat = 1.17
    private static let textLineSpacing: CGFloat = 2
    private static let referenceBodySize: CGFloat = 12
    private static let referenceFileIconSize: CGFloat = 32
    private static let referenceLinkIconSize: CGFloat = 14
    private static let referenceHeroSize: CGFloat = 17
    private static let referenceVaultLabelSize: CGFloat = 11
    private static let referenceCodeSize: CGFloat = 15
    private static let referenceCodeBadgeSize: CGFloat = 13

    private static let codeLineFactor: CGFloat = 1.3

    private func scaled(_ value: CGFloat) -> CGFloat {
        (value * CGFloat(Self.cardScaleRange.clamp(cardScale))).rounded()
    }
}
