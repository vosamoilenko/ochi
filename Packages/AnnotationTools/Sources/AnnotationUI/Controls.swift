import AnnotationTools
import SwiftUI

// MARK: - Tool vocabulary, drawn

extension ToolID {
    /// The glyph the toolbar draws. Shared, because two surfaces drawing the same tool with two
    /// different glyphs is the same divergence a shared name exists to prevent.
    public var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .pen: "scribble.variable"
        case .marker: "highlighter"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .polygon: "triangle"
        case .star: "star"
        case .path: "point.topleft.down.to.point.bottomright.curvepath"
        case .text: "textformat"
        case .stickyNote: "note.text"
        case .connector: "arrow.triangle.branch"
        case .eraser: "eraser"
        case .blur: "drop.fill"
        case .pixelate: "square.grid.3x3.fill"
        case .badge: "1.circle.fill"
        case .crop: "crop"
        case .image: "photo"
        case .perspective: "perspective"
        }
    }

    /// What the tool is called. The catalog's name, capitalised by the catalog itself.
    public var label: String { ToolCatalog.descriptor(for: self)?.name ?? rawValue }
}

extension ToolShortcut {
    /// The keystroke as a menu prints it.
    public var label: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + key.uppercased()
    }
}

// MARK: - Controls

/// A 32pt design-tool control whose lit state is a solid accent plate under a white glyph.
public struct AnnotateIconButton: View {
    let symbol: String
    let help: String
    var isActive = false
    var size: CGFloat = Token.Metric.buttonSize
    var glyph: CGFloat = Token.Metric.glyph
    let action: () -> Void

    @State private var isHovering = false
    @State private var isPressed = false

    public init(
        symbol: String, help: String, isActive: Bool = false,
        size: CGFloat = Token.Metric.buttonSize, glyph: CGFloat = Token.Metric.glyph,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.help = help
        self.isActive = isActive
        self.size = size
        self.glyph = glyph
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: glyph, weight: .medium))
                .foregroundStyle(
                    isActive || isHovering ? Token.Palette.boneWhite : Token.Palette.ashMid
                )
                .frame(width: size, height: size)
                .background {
                    if isActive {
                        control.fill(Token.Palette.annotateAccent)
                    } else if isHovering {
                        control.fill(Token.Palette.hairline)
                    }
                }
                .scaleEffect(isPressed ? 0.94 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHoverAlways { hovering in
            withAnimation(Motion.hoverOverlay) { isHovering = hovering }
        }
        .onLongPressGesture(minimumDuration: 0, pressing: { pressing in
            withAnimation(Motion.hoverOverlay) { isPressed = pressing }
        }, perform: {})
    }

    private var control: RoundedRectangle {
        RoundedRectangle(cornerRadius: Token.Metric.controlCorner, style: .continuous)
    }
}

/// A hairline between two runs of controls.
public struct ChromeDivider: View {
    public init() {}

    public var body: some View {
        Divider().frame(height: 20).overlay(Token.Palette.hairline).padding(.horizontal, 4)
    }
}

extension ToolEffect {
    public var label: String {
        switch self {
        case .none: "None"
        case .blur: "Blur"
        case .pixelate: "Pixelate"
        }
    }
}
