import SwiftUI

enum VizRole {
    case ground
    case ink
    case dim
    case accent
    case hot
}

enum VizPaletteKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case notch
    case mono
    case amber
    case paper
    case pixel

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notch: "Notch"
        case .mono: "Mono"
        case .amber: "Amber"
        case .paper: "Paper"
        case .pixel: "Pixel"
        }
    }

    var palette: VizPalette { VizPalette.of(self) }
}

struct VizPalette: Equatable, Sendable {
    struct RGB: Equatable, Sendable {
        var r: Double
        var g: Double
        var b: Double

        init(_ r: Double, _ g: Double, _ b: Double) {
            self.r = r
            self.g = g
            self.b = b
        }

        init(hex: UInt32) {
            self.init(
                Double((hex >> 16) & 0xFF) / 255,
                Double((hex >> 8) & 0xFF) / 255,
                Double(hex & 0xFF) / 255
            )
        }

        func color(_ alpha: Double) -> Color {
            Color(.sRGB, red: r, green: g, blue: b, opacity: max(0, min(1, alpha)))
        }
    }

    var ground: RGB
    var ink: RGB
    var dim: RGB
    var accent: RGB
    var hot: RGB

    func rgb(_ role: VizRole) -> RGB {
        switch role {
        case .ground: ground
        case .ink: ink
        case .dim: dim
        case .accent: accent
        case .hot: hot
        }
    }

    func ink(_ role: VizRole, _ alpha: Double = 1) -> Color {
        rgb(role).color(alpha)
    }

    static func of(_ kind: VizPaletteKind) -> VizPalette {
        switch kind {
        case .notch: notch
        case .mono: mono
        case .amber: amber
        case .paper: paper
        case .pixel: pixel
        }
    }

    static let notch = VizPalette(
        ground: RGB(hex: 0x000000),
        ink: RGB(hex: 0xFFFFFF),
        dim: RGB(hex: 0x6E6E72),
        accent: RGB(hex: 0xE5484D),
        hot: RGB(hex: 0xE5484D)
    )

    static let mono = VizPalette(
        ground: RGB(hex: 0x000000),
        ink: RGB(hex: 0xF0F0F5),
        dim: RGB(hex: 0xF0F0F5),
        accent: RGB(hex: 0xF0F0F5),
        hot: RGB(hex: 0xF0F0F5)
    )

    static let amber = VizPalette(
        ground: RGB(hex: 0x070604),
        ink: RGB(hex: 0xFFB02E),
        dim: RGB(hex: 0x7C4A12),
        accent: RGB(hex: 0xFFE49E),
        hot: RGB(hex: 0xFF4A2C)
    )

    static let paper = VizPalette(
        ground: RGB(hex: 0xE8E4D8),
        ink: RGB(hex: 0x1A1816),
        dim: RGB(hex: 0x9C968A),
        accent: RGB(hex: 0x2A3E94),
        hot: RGB(hex: 0xC63426)
    )

    static let pixel = VizPalette(
        ground: RGB(hex: 0x14183A),
        ink: RGB(hex: 0xF6DE74),
        dim: RGB(hex: 0x404A8A),
        accent: RGB(hex: 0x74CAFF),
        hot: RGB(hex: 0xE2483C)
    )
}
