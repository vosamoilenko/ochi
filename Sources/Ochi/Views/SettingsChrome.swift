import SwiftUI

struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Token.Metric.settingsLabelGap + 2) {
            Text(title.uppercased())
                .font(Token.Typo.sectionLabel)
                .tracking(0.66)
                .foregroundStyle(Token.Palette.ashMid)
                .padding(.leading, Token.Metric.settingsGroupInset)

            VStack(spacing: 0) { content }
                .padding(.horizontal, Token.Metric.settingsGroupInset)
                .padding(.vertical, Token.Metric.settingsRowGap - 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(
                        cornerRadius: Token.Metric.settingsGroupRadius, style: .continuous
                    )
                    .fill(Token.Palette.slateLift)
                    RoundedRectangle(
                        cornerRadius: Token.Metric.settingsGroupRadius, style: .continuous
                    )
                    .strokeBorder(Token.Palette.hairline, lineWidth: 1)
                }
        }
    }
}

struct SettingsRow<Control: View>: View {
    let label: String
    var detail: String?
    var problem: String?
    @ViewBuilder var control: Control

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        // `.top`, not `.firstTextBaseline`: a switch has no baseline, and the custom guide pushed the label into the divider.
        HStack(alignment: .top, spacing: Token.Metric.settingsSectionGap) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(Token.Typo.control)
                    .foregroundStyle(Token.Palette.boneWhite)
                if let detail {
                    Text(detail)
                        .font(Token.Typo.detail)
                        .foregroundStyle(Token.Palette.fogLow)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let problem {
                    Text(problem)
                        .font(Token.Typo.detail)
                        .foregroundStyle(Token.Palette.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: Token.Metric.settingsSectionGap)

            control
                .frame(height: Token.Metric.settingsRowHeight - Token.Metric.settingsRowGap)
        }
        .padding(.vertical, Token.Metric.base)
        .frame(minHeight: Token.Metric.settingsRowHeight)
        .opacity(isEnabled ? 1 : Token.Metric.disabledOpacity)
    }
}

struct SettingsSlider: View {
    let label: String
    var detail: String?
    @Binding var value: Double
    let range: ClosedRange<Double>
    var format: String = "%.2f"
    var step: Double?

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Token.Metric.base) {
                Text(label)
                    .font(Token.Typo.control)
                    .foregroundStyle(Token.Palette.boneWhite)
                Spacer(minLength: Token.Metric.base)
                Text(String(format: format, value))
                    .font(Token.Typo.meta)
                    .foregroundStyle(Token.Palette.ashMid)
            }
            if let detail {
                Text(detail)
                    .font(Token.Typo.detail)
                    .foregroundStyle(Token.Palette.fogLow)
                    .fixedSize(horizontal: false, vertical: true)
            }
            GlassSlider(value: $value, range: range, label: label, step: step)
                .padding(.top, 2)
        }
        .padding(.vertical, Token.Metric.base + 2)
        .opacity(isEnabled ? 1 : Token.Metric.disabledOpacity)
    }
}

/// Hand-drawn: SwiftUI's `Slider` is an `NSSlider` and `.tint` never reaches it on macOS; there is no `SliderStyle` to hook.
struct GlassSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    var step: Double?

    @State private var isHovering = false
    @FocusState private var isFocused: Bool
    /// `.disabled` stops focus but not a `DragGesture`, so the gesture checks this itself.
    @Environment(\.isEnabled) private var isEnabled

    private static let trackHeight: CGFloat = 4
    private static let knob: CGFloat = 13
    private static let steps: Double = 20

    var body: some View {
        GeometryReader { proxy in
            let travel = max(1, proxy.size.width - Self.knob)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Token.Palette.hairline)
                    .frame(height: Self.trackHeight)
                    .glassEffect(Token.Surface.control, in: Capsule(style: .continuous))

                Capsule(style: .continuous)
                    .fill(Token.Palette.amberPin)
                    .frame(width: Self.knob / 2 + travel * fraction, height: Self.trackHeight)

                Circle()
                    .fill(Token.Palette.boneWhite)
                    .frame(width: Self.knob, height: Self.knob)
                    .overlay {
                        Circle().strokeBorder(
                            Token.Palette.slateSink.opacity(isHovering || isFocused ? 0.35 : 0),
                            lineWidth: 1
                        )
                    }
                    .offset(x: travel * fraction)
            }
            .frame(height: Self.knob)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    guard isEnabled else { return }
                    value = snapped(clamped(fraction: (drag.location.x - Self.knob / 2) / travel))
                }
            )
        }
        .frame(height: Self.knob)
        .onHover { hovering in
            withAnimation(Motion.hoverOverlay) { isHovering = hovering }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(.leftArrow) { nudge(-1) }
        .onKeyPress(.rightArrow) { nudge(1) }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(String(format: "%.2f", value))
        .accessibilityAdjustableAction { direction in
            _ = nudge(direction == .increment ? 1 : -1)
        }
    }

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }

    private func clamped(fraction: Double) -> Double {
        let bounded = min(max(fraction, 0), 1)
        return range.lowerBound + bounded * (range.upperBound - range.lowerBound)
    }

    private func nudge(_ direction: Double) -> KeyPress.Result {
        let amount = step ?? (range.upperBound - range.lowerBound) / Self.steps
        value = snapped(min(max(value + direction * amount, range.lowerBound), range.upperBound))
        return .handled
    }

    private func snapped(_ value: Double) -> Double {
        guard let step, step > 0 else { return value }
        let rounded = (value / step).rounded() * step
        return min(max(rounded, range.lowerBound), range.upperBound)
    }
}

struct GlassSegmented<Value: Hashable & Identifiable>: View {
    let options: [Value]
    let title: (Value) -> String
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                segment(option)
            }
        }
        // Drawn from measured bounds: glass in a label's `.background` composites over the text, and `matchedGeometryEffect`
        // on a Capsule with no intrinsic size stretched the bar to the window.
        .backgroundPreferenceValue(SegmentBounds<Value>.self) { bounds in
            GeometryReader { proxy in
                if let anchor = bounds[selection] {
                    let rect = proxy[anchor]
                    lozenge
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        }
        .padding(2)
        .background {
            Capsule(style: .continuous).strokeBorder(Token.Palette.hairline, lineWidth: 1)
        }
        // `GlassEffectContainer` fills all offered space; without this the outline draws as a wide ellipse.
        .fixedSize()
        .accessibilityRepresentation {
            Picker("", selection: $selection) {
                ForEach(options) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var lozenge: some View {
        Capsule(style: .continuous)
            .fill(Token.Palette.hairlineHover)
            .glassEffect(Token.Surface.control, in: Capsule(style: .continuous))
    }

    private func segment(_ option: Value) -> some View {
        let isSelected = option == selection
        return Button {
            withAnimation(Motion.hoverOverlay) { selection = option }
        } label: {
            Text(title(option))
                .font(isSelected ? Token.Typo.controlActive : Token.Typo.control)
            .foregroundStyle(isSelected ? Token.Palette.boneWhite : Token.Palette.ashMid)
            .padding(.horizontal, Token.Metric.chipPaddingH)
            .padding(.vertical, Token.Metric.chipPaddingV)
            .contentShape(Capsule(style: .continuous))
            .anchorPreference(key: SegmentBounds<Value>.self, value: .bounds) {
                [option: $0]
            }
        }
        .buttonStyle(.plain)
    }
}

struct GlassSidebar<Value: Hashable & Identifiable>: View {
    let options: [Value]
    let title: (Value) -> String
    let symbol: (Value) -> String
    @Binding var selection: Value

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(options) { option in
                row(option)
            }
        }
        .backgroundPreferenceValue(SegmentBounds<Value>.self) { bounds in
            GeometryReader { proxy in
                if let anchor = bounds[selection] {
                    let rect = proxy[anchor]
                    lozenge
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        }
        .accessibilityRepresentation {
            Picker("", selection: $selection) {
                ForEach(options) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var lozenge: some View {
        RoundedRectangle(cornerRadius: Token.Metric.controlRadius + 1, style: .continuous)
            .fill(Token.Palette.hairlineHover)
            .glassEffect(
                Token.Surface.control,
                in: RoundedRectangle(
                    cornerRadius: Token.Metric.controlRadius + 1, style: .continuous
                )
            )
    }

    private func row(_ option: Value) -> some View {
        let isSelected = option == selection
        return Button {
            withAnimation(Motion.hoverOverlay) { selection = option }
        } label: {
            HStack(spacing: Token.Metric.base * 2) {
                Image(systemName: symbol(option))
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 14)
                    .foregroundStyle(
                        isSelected ? Token.Palette.amberPin : Token.Palette.fogLow
                    )
                Text(title(option))
                    .font(isSelected ? Token.Typo.controlActive : Token.Typo.control)
                    .foregroundStyle(
                        isSelected ? Token.Palette.boneWhite : Token.Palette.ashMid
                    )
            }
            .padding(.horizontal, Token.Metric.base * 2 + 2)
            .padding(.vertical, Token.Metric.base + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(
                RoundedRectangle(cornerRadius: Token.Metric.controlRadius + 1, style: .continuous)
            )
            .anchorPreference(key: SegmentBounds<Value>.self, value: .bounds) {
                [option: $0]
            }
        }
        .buttonStyle(.plain)
    }
}

private struct SegmentBounds<Value: Hashable>: PreferenceKey {
    static var defaultValue: [Value: Anchor<CGRect>] { [:] }

    static func reduce(
        value: inout [Value: Anchor<CGRect>],
        nextValue: () -> [Value: Anchor<CGRect>]
    ) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Token.Palette.hairline)
            .frame(height: 1)
            .padding(.vertical, Token.Metric.base)
    }
}

struct ChipButton: View {
    let title: String
    var isPrimary = false
    var isDestructive = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(isPrimary ? Token.Typo.controlActive : Token.Typo.control)
                .foregroundStyle(foreground)
                .fixedSize()
                .padding(.horizontal, Token.Metric.chipPaddingH)
                .padding(.vertical, Token.Metric.chipPaddingV)
                .background {
                    if isPrimary {
                        Capsule().fill(Token.Palette.boneWhite)
                    } else {
                        Capsule().strokeBorder(border, lineWidth: 1)
                    }
                }
                .glassEffect(glass, in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.hoverOverlay) { isHovering = hovering }
        }
    }

    private var tint: Color {
        isDestructive ? Token.Palette.error : Token.Palette.ashMid
    }

    private var foreground: Color {
        if isPrimary { return Token.Palette.slateSink }
        return isHovering && !isDestructive ? Token.Palette.boneWhite : tint
    }

    private var glass: Glass {
        if isPrimary { return Token.Surface.none }
        if !isHovering { return Token.Surface.none }
        return isDestructive ? Token.Surface.destructive : Token.Surface.control
    }

    private var border: Color {
        isDestructive ? Token.Palette.error.opacity(0.4) : Token.Palette.hairline
    }
}

/// Hand-drawn: `NSSwitch` takes its on-colour from the system accent, and `.tint` does not override it on macOS.
struct NotchSwitchStyle: ToggleStyle {
    private static let trackWidth: CGFloat = 30
    private static let trackHeight: CGFloat = 17
    private static let knobInset: CGFloat = 2.5

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(Motion.hoverOverlay) { configuration.isOn.toggle() }
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                if configuration.isOn {
                    Capsule().fill(Token.Palette.amberPin)
                } else {
                    Capsule().strokeBorder(Token.Palette.hairline, lineWidth: 1)
                }
                Circle()
                    .fill(Token.Palette.boneWhite)
                    .padding(Self.knobInset)
            }
            .frame(width: Self.trackWidth, height: Self.trackHeight)
            .glassEffect(
                configuration.isOn ? Token.Surface.none : Token.Surface.control,
                in: Capsule(style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

struct SettingsBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(Token.Metric.settingsPadding)
            // The titlebar is transparent and the content runs under it, so the first row would sit beneath the close button.
            .padding(.top, Token.Metric.settingsTitlebarInset)
            .frame(width: Token.Metric.settingsWidth, alignment: .leading)
            .background(Token.Palette.slateSink)
    }
}

struct SettingsShell<Bar: View, Head: View, Content: View>: View {
    @ViewBuilder var bar: Bar
    @ViewBuilder var head: Head
    @ViewBuilder var content: Content

    /// The window is sized from `NSHostingController`'s preferred size, and a `ScrollView`'s ideal height is its content's,
    /// so `.frame(maxHeight:)` is ignored; an explicit measured height is required.
    @State private var formHeight: CGFloat = 0
    @State private var headHeight: CGFloat = 0
    @State private var scrollOffset: CGFloat = 0

    var body: some View {
        HStack(alignment: .top, spacing: Token.Metric.settingsPadding) {
            VStack(alignment: .leading, spacing: Token.Metric.settingsSectionGap) {
                Text(verbatim: "Settings")
                    .font(Token.Typo.welcomeTitle)
                    .foregroundStyle(Token.Palette.boneWhite)
                    .padding(.leading, Token.Metric.base * 2 + 2)
                bar
            }
            .frame(width: Token.Metric.settingsSidebarWidth, alignment: .leading)

            // Padding, not stack spacing: `VStack` spaces an empty head slot like any other.
            VStack(spacing: 0) {
                head
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        headHeight = $0
                    }
                    .padding(.bottom, headHeight > 0 ? Token.Metric.settingsSectionGap : 0)
                ScrollView(.vertical) {
                    content
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            formHeight = $0
                        }
                }
                // `max(1,)` for the first pass: a height of zero collapses the window to its titlebar for one frame.
                .frame(height: visibleHeight)
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: {
                    scrollOffset = $1
                }
                .overlay(alignment: .top) {
                    scrollFade(clearAt: .bottom)
                        .opacity(showsTopFade ? 1 : 0)
                }
                .overlay(alignment: .bottom) {
                    scrollFade(clearAt: .top)
                        .opacity(showsBottomFade ? 1 : 0)
                }
                .animation(Motion.contentFade, value: showsTopFade)
                .animation(Motion.contentFade, value: showsBottomFade)
            }
        }
        .padding(Token.Metric.settingsPadding)
        // The titlebar is transparent and the content runs under it, so the wordmark would sit beneath the close button.
        .padding(.top, Token.Metric.settingsTitlebarInset)
        .frame(width: Token.Metric.settingsShellWidth)
        .background(Token.Palette.slateSink)
    }

    private var showsTopFade: Bool { overflow > 0.5 && scrollOffset > 0.5 }
    private var showsBottomFade: Bool { scrollOffset < overflow - 0.5 }

    private var visibleHeight: CGFloat { min(max(formHeight, 1), scrollCap) }

    private var overflow: CGFloat { max(0, formHeight - visibleHeight) }

    private func scrollFade(clearAt: UnitPoint) -> some View {
        LinearGradient(
            colors: [Token.Palette.slateSink.opacity(0), Token.Palette.slateSink],
            startPoint: clearAt,
            endPoint: clearAt == .top ? .bottom : .top
        )
        .frame(height: Token.Metric.settingsScrollFade)
        .allowsHitTesting(false)
    }

    private var scrollCap: CGFloat {
        let cost = headHeight > 0 ? headHeight + Token.Metric.settingsSectionGap : 0
        return max(
            Token.Metric.settingsMinScrollHeight,
            Token.Metric.settingsMaxHeight - cost
        )
    }
}

extension View {
    func settingsSurface() -> some View { modifier(SettingsBackground()) }
}
