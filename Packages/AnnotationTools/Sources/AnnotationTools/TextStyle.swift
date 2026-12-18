import Foundation

// MARK: - Type

/// How heavy the face is. A token rather than a number, because a family only ships the weights it
/// ships and a host resolves the nearest one it has.
public enum FontWeightToken: String, Codable, CaseIterable, Sendable {
    case thin
    case light
    case regular
    case medium
    case semibold
    case bold
    case heavy
    case black

    public var label: String {
        switch self {
        case .thin: "Thin"
        case .light: "Light"
        case .regular: "Regular"
        case .medium: "Medium"
        case .semibold: "Semibold"
        case .bold: "Bold"
        case .heavy: "Heavy"
        case .black: "Black"
        }
    }
}

/// Line height, Figma's way: `auto` is whatever the face asks for, and a set value is a multiple of
/// the type size — so changing the size keeps the rhythm instead of breaking it.
public enum LineHeightValue: Codable, Hashable, Sendable {
    case auto
    case multiple(Double)

    public var isAuto: Bool { self == .auto }

    /// The number the panel shows, as a percentage. `auto` reports 100 so the field has something
    /// to scrub away from.
    public var percent: Double {
        switch self {
        case .auto: 100
        case .multiple(let value): value * 100
        }
    }

    public func resolved(for size: Double) -> Double? {
        switch self {
        case .auto: nil
        case .multiple(let value): size * value
        }
    }
}

/// Where the lines sit against each other.
public enum TextAlign: String, Codable, CaseIterable, Sendable {
    case leading
    case center
    case trailing
    case justified

    public var symbol: String {
        switch self {
        case .leading: "text.alignleft"
        case .center: "text.aligncenter"
        case .trailing: "text.alignright"
        case .justified: "text.justify"
        }
    }

    public var label: String {
        switch self {
        case .leading: "Align left"
        case .center: "Align centre"
        case .trailing: "Align right"
        case .justified: "Justify"
        }
    }
}

/// Where the block of lines sits inside its box. Only means anything once the box is taller than
/// the text — which is why it arrives with the box, not with the glyphs.
public enum TextVerticalAlign: String, Codable, CaseIterable, Sendable {
    case top
    case middle
    case bottom

    public var symbol: String {
        switch self {
        case .top: "arrow.up.to.line"
        case .middle: "arrow.up.and.down"
        case .bottom: "arrow.down.to.line"
        }
    }

    public var label: String {
        switch self {
        case .top: "Align top"
        case .middle: "Align middle"
        case .bottom: "Align bottom"
        }
    }
}

/// A case applied at paint time rather than to the typed string, so turning it off returns the
/// words the user actually wrote.
public enum TextTransform: String, Codable, CaseIterable, Sendable {
    case asTyped
    case upper
    case lower
    case title

    public var label: String {
        switch self {
        case .asTyped: "As typed"
        case .upper: "UPPERCASE"
        case .lower: "lowercase"
        case .title: "Title Case"
        }
    }

    public func apply(to text: String) -> String {
        switch self {
        case .asTyped: text
        case .upper: text.uppercased()
        case .lower: text.lowercased()
        case .title: text.capitalized
        }
    }
}

public enum TextDecoration: String, Codable, CaseIterable, Sendable {
    case none
    case underline
    case strikethrough

    public var symbol: String {
        switch self {
        case .none: "minus"
        case .underline: "underline"
        case .strikethrough: "strikethrough"
        }
    }

    public var label: String {
        switch self {
        case .none: "No decoration"
        case .underline: "Underline"
        case .strikethrough: "Strikethrough"
        }
    }
}

/// What the box does when the words change. Figma's three, and the reason a text layer's selection
/// box is ever the right size: the box either follows the glyphs or the glyphs are laid into it.
public enum TextResizing: String, Codable, CaseIterable, Sendable {
    /// The box hugs one line of text and grows sideways as it is typed.
    case autoWidth
    /// The width is set, the height follows the wrapped lines.
    case autoHeight
    /// Both are set; the text is laid into whatever box it is given.
    case fixed

    public var symbol: String {
        switch self {
        case .autoWidth: "arrow.left.and.right"
        case .autoHeight: "arrow.up.and.down"
        case .fixed: "rectangle"
        }
    }

    public var label: String {
        switch self {
        case .autoWidth: "Auto width"
        case .autoHeight: "Auto height"
        case .fixed: "Fixed size"
        }
    }
}

/// Everything a text layer is set with, modelled on Figma's Type panel.
///
/// Kept UI-free like the rest of the package: a family is a name, a weight is a token, and the host
/// resolves both against whatever fonts it actually has.
public struct TextStyle: Codable, Hashable, Sendable {
    /// An empty family means the system face — the one font every host is guaranteed to have.
    public var family: String
    public var weight: FontWeightToken
    public var isItalic: Bool
    public var size: Double
    public var lineHeight: LineHeightValue
    /// Tracking, as a percentage of the type size — so it survives a resize, as it does in Figma.
    public var letterSpacing: Double
    /// Extra space between paragraphs, in points.
    public var paragraphSpacing: Double
    public var alignment: TextAlign
    public var verticalAlignment: TextVerticalAlign
    public var transform: TextTransform
    public var decoration: TextDecoration
    public var resizing: TextResizing

    public init(
        family: String = "",
        weight: FontWeightToken = .semibold,
        isItalic: Bool = false,
        size: Double = 24,
        lineHeight: LineHeightValue = .auto,
        letterSpacing: Double = 0,
        paragraphSpacing: Double = 0,
        alignment: TextAlign = .leading,
        verticalAlignment: TextVerticalAlign = .top,
        transform: TextTransform = .asTyped,
        decoration: TextDecoration = .none,
        resizing: TextResizing = .autoWidth
    ) {
        self.family = family
        self.weight = weight
        self.isItalic = isItalic
        self.size = size
        self.lineHeight = lineHeight
        self.letterSpacing = letterSpacing
        self.paragraphSpacing = paragraphSpacing
        self.alignment = alignment
        self.verticalAlignment = verticalAlignment
        self.transform = transform
        self.decoration = decoration
        self.resizing = resizing
    }

    /// Hand-written for the same reason as `ToolStyle`'s: thirteen fields, every one of them with a
    /// default, and a synthesised decoder would make every one of them a required key. The Type
    /// panel is the part of the vocabulary most likely to grow another row, and a new row must not
    /// cost anybody the words they already typed.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let fresh = TextStyle()
        family = try box.decodeIfPresent(String.self, forKey: .family) ?? fresh.family
        weight = try box.decodeIfPresent(FontWeightToken.self, forKey: .weight) ?? fresh.weight
        isItalic = try box.decodeIfPresent(Bool.self, forKey: .isItalic) ?? fresh.isItalic
        size = try box.decodeIfPresent(Double.self, forKey: .size) ?? fresh.size
        lineHeight = try box.decodeIfPresent(
            LineHeightValue.self, forKey: .lineHeight
        ) ?? fresh.lineHeight
        letterSpacing = try box.decodeIfPresent(
            Double.self, forKey: .letterSpacing
        ) ?? fresh.letterSpacing
        paragraphSpacing = try box.decodeIfPresent(
            Double.self, forKey: .paragraphSpacing
        ) ?? fresh.paragraphSpacing
        alignment = try box.decodeIfPresent(TextAlign.self, forKey: .alignment) ?? fresh.alignment
        verticalAlignment = try box.decodeIfPresent(
            TextVerticalAlign.self, forKey: .verticalAlignment
        ) ?? fresh.verticalAlignment
        transform = try box.decodeIfPresent(TextTransform.self, forKey: .transform) ?? fresh.transform
        decoration = try box.decodeIfPresent(
            TextDecoration.self, forKey: .decoration
        ) ?? fresh.decoration
        resizing = try box.decodeIfPresent(TextResizing.self, forKey: .resizing) ?? fresh.resizing
    }

    /// The tracking in points, which is what a text engine actually takes.
    public var trackingPoints: Double { size * letterSpacing / 100 }

    public var familyLabel: String { family.isEmpty ? "System" : family }
}
