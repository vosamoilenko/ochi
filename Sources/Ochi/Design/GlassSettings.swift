import SwiftUI

struct GlassSettings: Codable, Equatable, Sendable {
    enum Material: String, Codable, CaseIterable, Sendable, Identifiable {
        case regular
        case clear
        case off

        var id: String { rawValue }

        var label: String {
            switch self {
            case .regular: "Regular"
            case .clear: "Clear"
            case .off: "Off"
            }
        }
    }

    enum Tint: String, Codable, CaseIterable, Sendable, Identifiable {
        case none
        case white
        case amber

        var id: String { rawValue }

        var label: String {
            switch self {
            case .none: "None"
            case .white: "White"
            case .amber: "Amber"
            }
        }

        var color: Color? {
            switch self {
            case .none: nil
            case .white: Token.Palette.boneWhite
            case .amber: Token.Palette.amberPin
            }
        }
    }

    /// `.clear`, not `.regular`: `.regular` in a dark appearance is nearly opaque, so the bottom of the shell stays black.
    var material: Material = .clear
    var isInteractive = false
    var tint: Tint = .none
    var tintStrength: Double = 0.10

    var scrimTop: Double = 1.0
    var scrimBottom: Double = 0.35
    var fadeStart: Double = 0.12
    var fadeEnd: Double = 1.0

    var seamOffset: Double = 0
    var rimStrength: Double = 0.12

    var cornerRadius: Double = Token.Metric.panelRadius
    var flare: Double = Token.Metric.panelFlare

    var panelPadding: Double = 1.0

    var shelfGap: Double = Token.Metric.toolbarToShelf

    // MARK: Derived

    var toolbarToShelf: CGFloat { CGFloat(Self.shelfGapRange.clamp(shelfGap)).rounded() }

    var paddingTop: CGFloat { scaledPadding(Token.Metric.panelPaddingTop) }
    var paddingHorizontal: CGFloat { scaledPadding(Token.Metric.panelPaddingHorizontal) }
    var paddingBottom: CGFloat { scaledPadding(Token.Metric.panelPaddingBottom) }

    private func scaledPadding(_ value: CGFloat) -> CGFloat {
        (value * CGFloat(Self.paddingRange.clamp(panelPadding))).rounded()
    }

    var glass: Glass {
        var glass: Glass
        switch material {
        case .regular: glass = .regular
        case .clear: glass = .clear
        case .off: return .identity
        }
        if let color = tint.color, tintStrength > 0 {
            glass = glass.tint(color.opacity(tintStrength))
        }
        return isInteractive ? glass.interactive() : glass
    }

    var scrim: LinearGradient {
        let start = min(fadeStart, fadeEnd)
        let end = max(fadeStart, fadeEnd)
        return LinearGradient(
            stops: [
                .init(color: .black.opacity(scrimTop), location: 0),
                .init(color: .black.opacity(scrimTop), location: start),
                .init(color: .black.opacity(scrimBottom), location: end),
                .init(color: .black.opacity(scrimBottom), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var rim: Color {
        Token.Palette.boneWhite.opacity(rimStrength)
    }

    var rimMask: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .white, location: max(fadeStart, Self.minimumRimFade))
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    func seamHeight(measured: CGFloat) -> CGFloat {
        max(0, measured + CGFloat(seamOffset))
    }

    // MARK: Codable

    init() {}

    /// Every key optional: the synthesized decoder is all-or-nothing, so a new field would reset every stored value.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func stored<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decode(T.self, forKey: key)) ?? fallback
        }
        let defaults = GlassSettings()
        material = stored(.material, defaults.material)
        isInteractive = stored(.isInteractive, defaults.isInteractive)
        tint = stored(.tint, defaults.tint)
        tintStrength = stored(.tintStrength, defaults.tintStrength)
        scrimTop = stored(.scrimTop, defaults.scrimTop)
        scrimBottom = stored(.scrimBottom, defaults.scrimBottom)
        fadeStart = stored(.fadeStart, defaults.fadeStart)
        fadeEnd = stored(.fadeEnd, defaults.fadeEnd)
        seamOffset = stored(.seamOffset, defaults.seamOffset)
        rimStrength = stored(.rimStrength, defaults.rimStrength)
        cornerRadius = stored(.cornerRadius, defaults.cornerRadius)
        flare = stored(.flare, defaults.flare)
        panelPadding = stored(.panelPadding, defaults.panelPadding)
        shelfGap = stored(.shelfGap, defaults.shelfGap)
    }

    // MARK: Clamping

    var clamped: GlassSettings {
        var copy = self
        copy.tintStrength = Self.tintRange.clamp(tintStrength)
        copy.scrimTop = Self.opacityRange.clamp(scrimTop)
        copy.scrimBottom = Self.opacityRange.clamp(scrimBottom)
        copy.fadeStart = Self.opacityRange.clamp(fadeStart)
        copy.fadeEnd = Self.opacityRange.clamp(fadeEnd)
        copy.seamOffset = Self.seamOffsetRange.clamp(seamOffset)
        copy.rimStrength = Self.rimRange.clamp(rimStrength)
        copy.cornerRadius = Self.radiusRange.clamp(cornerRadius)
        copy.flare = Self.flareRange.clamp(flare)
        copy.panelPadding = Self.paddingRange.clamp(panelPadding)
        copy.shelfGap = Self.shelfGapRange.clamp(shelfGap)
        return copy
    }

    // MARK: Ranges

    static let opacityRange: ClosedRange<Double> = 0...1
    static let tintRange: ClosedRange<Double> = 0...0.4
    static let rimRange: ClosedRange<Double> = 0...0.5
    static let seamOffsetRange: ClosedRange<Double> = -16...32
    static let radiusRange: ClosedRange<Double> = 0...40
    static let flareRange: ClosedRange<Double> = 0...24
    static let paddingRange: ClosedRange<Double> = 0...2
    static let shelfGapRange: ClosedRange<Double> = 0...40
    static let minimumRimFade: Double = 0.08
}
