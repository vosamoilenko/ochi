import AnnotationTools
import SwiftUI

/// A number you can drag or type.
///
/// Figma's most-used control and the one that makes a settings panel feel like an instrument: the
/// label is a handle — press it and drag sideways to scrub the value — and the field beside it takes
/// an exact number when an exact number is what you have. Every geometry row in the inspector is one
/// of these, so "nudge it until it looks right" and "make it 24" are the same control.
public struct AnnotateNumberField: View {
    let label: String
    var symbol: String?
    var value: Double
    var range: ClosedRange<Double> = 0...100_000
    /// Units per point of drag. Angles want a coarser hand than radii.
    var scrub: Double = 1
    var decimals: Int = 0
    var suffix: String = ""
    var isEnabled = true
    let set: (Double) -> Void

    public init(
        label: String, symbol: String? = nil, value: Double,
        range: ClosedRange<Double> = 0...100_000, scrub: Double = 1, decimals: Int = 0,
        suffix: String = "", isEnabled: Bool = true, set: @escaping (Double) -> Void
    ) {
        self.label = label
        self.symbol = symbol
        self.value = value
        self.range = range
        self.scrub = scrub
        self.decimals = decimals
        self.suffix = suffix
        self.isEnabled = isEnabled
        self.set = set
    }

    @State private var text = ""
    @State private var scrubStart: Double?
    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    public var body: some View {
        HStack(spacing: 4) {
            handle
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(Token.Typo.meta)
                .foregroundStyle(Token.Palette.boneWhite)
                .focused($isFocused)
                .onSubmit(commit)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 5)
        .frame(height: 24)
        .background {
            RoundedRectangle(cornerRadius: Token.Metric.controlCorner, style: .continuous)
                .fill(isFocused ? Token.Palette.hairline : Token.Palette.slateLift)
                .overlay {
                    RoundedRectangle(cornerRadius: Token.Metric.controlCorner, style: .continuous)
                        .strokeBorder(
                            isFocused ? Token.Palette.annotateAccent : .clear, lineWidth: 1
                        )
                }
        }
        .opacity(isEnabled ? 1 : Token.Metric.disabledOpacity)
        .disabled(!isEnabled)
        .onAppear { text = formatted }
        // While the field has focus the user's half-typed number is the truth; otherwise the model
        // is, including mid-scrub.
        .onChange(of: value) { if !isFocused { text = formatted } }
        .onChange(of: isFocused) { _, focused in
            if focused { text = formatted } else { commit() }
        }
    }

    /// The scrub handle. It carries the property's name, so the thing you drag is the thing you are
    /// naming rather than an anonymous grabber.
    private var handle: some View {
        Group {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .medium))
            } else {
                Text(label).font(Token.Typo.detail)
            }
        }
        .foregroundStyle(isHovering ? Token.Palette.boneWhite : Token.Palette.fogLow)
        .frame(minWidth: 12)
        .contentShape(Rectangle())
        .onHover { hovering in isHovering = hovering }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    let origin = scrubStart ?? value
                    if scrubStart == nil { scrubStart = origin }
                    set(clamp(origin + Double(drag.translation.width) * scrub))
                }
                .onEnded { _ in scrubStart = nil }
        )
        .help("Drag to change \(label)")
        .accessibilityLabel(label)
    }

    private var formatted: String { format(value) }

    private func format(_ value: Double) -> String {
        let rounded = (value * pow(10, Double(decimals))).rounded() / pow(10, Double(decimals))
        let number = decimals == 0
            ? String(Int(rounded))
            : String(format: "%.\(decimals)f", rounded)
        return number + suffix
    }

    private func commit() {
        let cleaned = text
            .replacingOccurrences(of: suffix, with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)
        guard let parsed = Double(cleaned) else {
            text = formatted
            return
        }
        // `value` is still the number this view was built with until the parent redraws, so the
        // text shows what was just set rather than reverting to it.
        set(clamp(parsed))
        text = format(clamp(parsed))
    }

    private func clamp(_ raw: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, raw))
    }
}

/// A run of icon buttons where exactly one is lit. The shape every "pick one of these" row takes,
/// so alignment, join, and interior all read alike.
public struct AnnotateSegmented<Value: Hashable>: View {
    public struct Option: Identifiable {
        let value: Value
        let symbol: String
        let help: String

        public init(value: Value, symbol: String, help: String) {
            self.value = value
            self.symbol = symbol
            self.help = help
        }

        public var id: Value { value }
    }

    let options: [Option]
    let selection: Value
    var isEnabled = true
    let choose: (Value) -> Void

    public init(
        options: [Option], selection: Value, isEnabled: Bool = true,
        choose: @escaping (Value) -> Void
    ) {
        self.options = options
        self.selection = selection
        self.isEnabled = isEnabled
        self.choose = choose
    }

    public var body: some View {
        HStack(spacing: 1) {
            ForEach(options) { option in
                AnnotateIconButton(
                    symbol: option.symbol,
                    help: option.help,
                    isActive: selection == option.value,
                    size: 26,
                    glyph: 12
                ) {
                    choose(option.value)
                }
            }
        }
        .opacity(isEnabled ? 1 : Token.Metric.disabledOpacity)
        .disabled(!isEnabled)
    }
}

/// The palette grid shown inside colour popovers.
public struct AnnotatePalette: View {
    let colors: [ToolColor]
    let selected: ToolColor
    let columns: Int
    let choose: (ToolColor) -> Void

    /// The colours are the host's, not the kit's: a paint canvas offers fourteen and a markup
    /// surface six, and the grid is the same control either way.
    public init(
        colors: [ToolColor] = ToolColor.palette, selected: ToolColor, columns: Int = 7,
        choose: @escaping (ToolColor) -> Void
    ) {
        self.colors = colors
        self.selected = selected
        self.columns = columns
        self.choose = choose
    }

    public var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(16), spacing: 6), count: columns), spacing: 6
        ) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                Circle()
                    .fill(color.swiftUI)
                    .frame(width: 14, height: 14)
                    .overlay {
                        Circle()
                            .strokeBorder(
                                Token.Palette.annotateAccent,
                                lineWidth: selected == color ? 1.5 : 0
                            )
                            .padding(-2.5)
                    }
                    .contentShape(Circle())
                    .onTapGesture { choose(color) }
            }
        }
        .padding(.vertical, 2)
    }
}

/// A named group of settings, with an optional switch on its title row.
///
/// Progressive disclosure, Figma's way round: the common properties are always out, and the ones
/// that answer a rarer question live behind the group's own chevron. A panel that shows everything
/// at once is a panel nobody reads.
public struct AnnotateSection<Content: View>: View {
    let title: String
    var isOn: Bool?
    var toggle: (() -> Void)?
    @ViewBuilder var content: () -> Content

    public init(
        title: String, isOn: Bool? = nil, toggle: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.isOn = isOn
        self.toggle = toggle
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title)
                    .font(Token.Typo.detail)
                    .foregroundStyle(Token.Palette.fogLow)
                Spacer(minLength: 4)
                if let isOn, let toggle {
                    AnnotateIconButton(
                        symbol: isOn ? "eye" : "eye.slash",
                        help: isOn ? "Hide \(title.lowercased())" : "Show \(title.lowercased())",
                        isActive: false,
                        size: 20,
                        glyph: 11,
                        action: toggle
                    )
                    .opacity(isOn ? 1 : Token.Metric.disabledOpacity)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension ToolColor {
    /// What a colour is called in a design tool.
    public var hex: String {
        String(
            format: "%02X%02X%02X",
            Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded())
        )
    }
}

/// A "pick one of many" field, for lists too long to be a row of icons — a font family, a weight, a
/// case. Wears the same chrome as the number field so a Type panel reads as one instrument.
public struct AnnotateMenuField<Value: Hashable>: View {
    public struct Option: Identifiable {
        let value: Value
        let label: String

        public init(value: Value, label: String) {
            self.value = value
            self.label = label
        }

        public var id: Value { value }
    }

    var symbol: String?
    let options: [Option]
    let selection: Value
    var isEnabled = true
    let choose: (Value) -> Void

    public init(
        symbol: String? = nil, options: [Option], selection: Value, isEnabled: Bool = true,
        choose: @escaping (Value) -> Void
    ) {
        self.symbol = symbol
        self.options = options
        self.selection = selection
        self.isEnabled = isEnabled
        self.choose = choose
    }

    private var current: String {
        options.first { $0.value == selection }?.label ?? "—"
    }

    public var body: some View {
        Menu {
            ForEach(options) { option in
                Button(option.label) { choose(option.value) }
            }
        } label: {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Token.Palette.fogLow)
                }
                Text(current)
                    .font(Token.Typo.meta)
                    .foregroundStyle(Token.Palette.boneWhite)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(Token.Palette.fogLow)
            }
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background {
                RoundedRectangle(cornerRadius: Token.Metric.controlCorner, style: .continuous)
                    .fill(Token.Palette.slateLift)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .opacity(isEnabled ? 1 : Token.Metric.disabledOpacity)
        .disabled(!isEnabled)
    }
}
