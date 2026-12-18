import SwiftUI

/// The design-tool vocabulary copied from the notch shell's annotation surface: an opaque
/// near-black card over the artwork, one accent, three weights of white.
public enum Token {
    public enum Palette {
        public static let slateSink = Color(hex: 0x0D0D0F)
        public static let graphiteRise = Color(hex: 0x1C1C1E)
        public static let boneWhite = Color.white
        public static let ashMid = Color.white.opacity(0.62)
        public static let fogLow = Color.white.opacity(0.38)
        public static let hairline = Color.white.opacity(0.08)
        public static let slateLift = Color.white.opacity(0.04)
        public static let annotateAccent = Color(hex: 0x0D99FF)
    }

    public enum Typo {
        public static let body = Font.system(size: 12, weight: .regular)
        public static let meta = Font.system(size: 11, weight: .medium).monospacedDigit()
        public static let sectionLabel = Font.system(size: 11, weight: .semibold)
        public static let detail = Font.system(size: 11, weight: .regular)
    }

    public enum Metric {
        public static let controlRadius: CGFloat = 6
        public static let buttonSize: CGFloat = 32
        public static let glyph: CGFloat = 15
        public static let controlCorner: CGFloat = 5
        public static let disabledOpacity: Double = 0.4
    }
}

public enum Motion {
    public static let contentFade = Animation.easeOut(duration: 0.14)
    public static let hoverOverlay = Animation.easeOut(duration: 0.12)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// The transparency backdrop behind the artboard.
public struct Checkerboard: View {
    public init() {}

    private static let square: CGFloat = 8

    public var body: some View {
        Canvas { context, size in
            let squares = Self.square
            var row = 0
            var y: CGFloat = 0
            while y < size.height {
                var column = 0
                var x: CGFloat = 0
                while x < size.width {
                    if (row + column).isMultiple(of: 2) {
                        context.fill(
                            Path(CGRect(x: x, y: y, width: squares, height: squares)),
                            with: .color(.white.opacity(0.035))
                        )
                    }
                    x += squares
                    column += 1
                }
                y += squares
                row += 1
            }
        }
        .drawingGroup()
    }
}
