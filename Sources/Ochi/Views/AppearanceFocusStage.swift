import OchiEyes
import SwiftUI

enum AppearanceSurface: String, CaseIterable, Identifiable, Sendable {
    case eyes
    case shelf
    case glass
    case dictation

    var id: String { rawValue }

    var label: String {
        switch self {
        case .eyes: "Notch Eyes"
        case .shelf: "Shelf & Cards"
        case .glass: "Shell Glass"
        case .dictation: "Dictation"
        }
    }

    var hint: String {
        switch self {
        case .eyes: "Move your pointer across the preview to test gaze."
        case .shelf: "Compare photo, code, note and file samples in the preview."
        case .glass: "Changes the Liquid Glass translucency behind the clipboard shelf."
        case .dictation: "Simulated indicator preview — no microphone access."
        }
    }
}

enum AppearancePreset: String, CaseIterable, Identifiable, Sendable {
    case original
    case quiet
    case sunset

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: "Original"
        case .quiet: "Quiet"
        case .sunset: "Sunset"
        }
    }

    @MainActor
    func apply(to preferences: Preferences) {
        var eyes = EyesAppearance()
        var shelf = ShelfSettings()
        var glass = GlassSettings()
        let vizDefaults = VizSettings()
        var indicator = vizDefaults.indicator
        var palette = vizDefaults.palette
        var waveHeight = vizDefaults.height

        switch self {
        case .original:
            break
        case .quiet:
            eyes.eyeSize = 0.34
            eyes.followsPointer = false
            shelf.cardScale = 0.60
            shelf.frameStyle = .none
            glass.material = .regular
            glass.tint = .none
            indicator = .exposure
            palette = .notch
        case .sunset:
            eyes.wingSide = .both
            eyes.eyeSize = 0.72
            shelf.cardScale = 0.88
            shelf.codeTheme = .vivid
            glass.material = .clear
            glass.tint = .amber
            indicator = .waveform
            palette = .amber
        }

        preferences.eyes = eyes
        preferences.shelf = shelf
        preferences.glass = glass
        preferences.viz.indicator = indicator
        preferences.viz.palette = palette
        preferences.viz.height = waveHeight
    }

    @MainActor
    static func matching(_ preferences: Preferences) -> AppearancePreset? {
        for preset in Self.allCases where matches(preset, preferences) {
            return preset
        }
        return nil
    }

    @MainActor
    private static func matches(_ preset: AppearancePreset, _ preferences: Preferences) -> Bool {
        var eyes = EyesAppearance()
        var shelf = ShelfSettings()
        var glass = GlassSettings()
        let vizDefaults = VizSettings()
        var indicator = vizDefaults.indicator
        var palette = vizDefaults.palette

        switch preset {
        case .original:
            break
        case .quiet:
            eyes.eyeSize = 0.34
            eyes.followsPointer = false
            shelf.cardScale = 0.60
            shelf.frameStyle = .none
            glass.material = .regular
            glass.tint = .none
            indicator = .exposure
            palette = .notch
        case .sunset:
            eyes.wingSide = .both
            eyes.eyeSize = 0.72
            shelf.cardScale = 0.88
            shelf.codeTheme = .vivid
            glass.material = .clear
            glass.tint = .amber
            indicator = .waveform
            palette = .amber
        }

        return preferences.eyes == eyes
            && abs(preferences.shelf.cardScale - shelf.cardScale) < 0.005
            && preferences.shelf.frameStyle == shelf.frameStyle
            && preferences.shelf.imageFit == shelf.imageFit
            && preferences.shelf.codeTheme == shelf.codeTheme
            && preferences.glass.material == glass.material
            && preferences.glass.tint == glass.tint
            && abs(preferences.glass.cornerRadius - glass.cornerRadius) < 0.5
            && preferences.viz.indicator == indicator
            && preferences.viz.palette == palette
    }
}

struct AppearanceFocusHead: View {
    @Bindable var preferences: Preferences
    @Binding var surface: AppearanceSurface

    var body: some View {
        VStack(alignment: .leading, spacing: Token.Metric.base * 3) {
            headerBar

            AppearancePreviewStage(
                preferences: preferences,
                surface: $surface
            )

            HStack {
                Spacer(minLength: 0)
                GlassSegmented(
                    options: AppearanceSurface.allCases,
                    title: { $0.label },
                    selection: $surface
                )
                Spacer(minLength: 0)
            }
        }
    }

    private var activePresetLabel: String {
        AppearancePreset.matching(preferences)?.label ?? "Custom"
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: Token.Metric.base * 2) {
            Text("Appearance")
                .font(Token.Typo.welcomeTitle)
                .foregroundStyle(Token.Palette.boneWhite)

            Spacer(minLength: Token.Metric.base * 2)

            HStack(spacing: Token.Metric.base * 2) {
                Text("Scene")
                    .font(Token.Typo.detail)
                    .foregroundStyle(Token.Palette.fogLow)

                Menu {
                    ForEach(AppearancePreset.allCases) { preset in
                        Button {
                            withAnimation(Motion.hoverOverlay) {
                                preset.apply(to: preferences)
                            }
                        } label: {
                            if AppearancePreset.matching(preferences) == preset {
                                Label(preset.label, systemImage: "checkmark")
                            } else {
                                Text(preset.label)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(activePresetLabel)
                            .font(Token.Typo.control)
                            .foregroundStyle(Token.Palette.boneWhite)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Token.Palette.ashMid)
                    }
                    .padding(.horizontal, Token.Metric.chipPaddingH - 2)
                    .padding(.vertical, Token.Metric.chipPaddingV)
                    .background {
                        Capsule(style: .continuous)
                            .fill(Token.Palette.slateLift)
                        Capsule(style: .continuous)
                            .strokeBorder(Token.Palette.hairline, lineWidth: 1)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                ChipButton(title: "Reset") {
                    withAnimation(Motion.hoverOverlay) {
                        AppearancePreset.original.apply(to: preferences)
                    }
                }
            }
        }
    }
}

private struct AppearancePreviewStage: View {
    let preferences: Preferences
    @Binding var surface: AppearanceSurface

    @State private var gazeOffset: CGSize = .zero

    private static let stageHeight: CGFloat = 178
    private static let barWeights: [CGFloat] = [
        0.30, 0.56, 0.42, 0.85, 0.62, 0.96, 0.54, 0.78, 0.48, 0.90, 0.66, 0.36, 0.52,
    ]

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                duskWallpaper

                VStack(spacing: 0) {
                    notchPreview
                    Spacer(minLength: 6)
                    shelfPreview
                    Spacer(minLength: 8)
                    dictationPreview
                        .padding(.bottom, 10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Token.Palette.hairlineHover, lineWidth: 1)
            }
            .onContinuousHover { phase in
                guard preferences.eyes.followsPointer else {
                    gazeOffset = .zero
                    return
                }
                switch phase {
                case .active(let point):
                    let nx = max(-1, min(1, (point.x / max(1, proxy.size.width) - 0.5) * 2))
                    let ny = max(-1, min(1, (point.y / max(1, proxy.size.height) - 0.5) * 2))
                    withAnimation(.easeOut(duration: 0.12)) {
                        gazeOffset = CGSize(width: nx * 3.5, height: ny * 2.2)
                    }
                case .ended:
                    withAnimation(.easeOut(duration: 0.2)) {
                        gazeOffset = .zero
                    }
                }
            }
        }
        .frame(height: Self.stageHeight)
    }

    private var duskWallpaper: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(hex: 0x352B60),
                    Color(hex: 0x8F5E8E),
                    Color(hex: 0xF59D73),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(hex: 0xFCD99E).opacity(0.65), .clear],
                center: UnitPoint(x: 0.85, y: 1.05),
                startRadius: 8,
                endRadius: 190
            )
            RadialGradient(
                colors: [Color(hex: 0xD47258).opacity(0.62), .clear],
                center: UnitPoint(x: 0.14, y: 0.88),
                startRadius: 10,
                endRadius: 180
            )
        }
    }

    // MARK: Notch Eyes

    private var notchPreview: some View {
        let eyes = preferences.eyes
        let eyeHeight = max(6, CGFloat(eyes.eyeSize) * 22)
        let eyeWidth = max(3.5, eyeHeight * 0.52)
        let selected = surface == .eyes

        return Button {
            withAnimation(Motion.hoverOverlay) { surface = .eyes }
        } label: {
            HStack(spacing: 5) {
                if eyes.isEnabled && eyes.wingSide != .right {
                    eyeCapsule(width: eyeWidth, height: eyeHeight)
                    if eyes.wingSide == .left {
                        eyeCapsule(width: eyeWidth, height: eyeHeight)
                    }
                }

                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 78, height: 6)

                if eyes.isEnabled && eyes.wingSide != .left {
                    eyeCapsule(width: eyeWidth, height: eyeHeight)
                    if eyes.wingSide == .right {
                        eyeCapsule(width: eyeWidth, height: eyeHeight)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 12,
                    bottomTrailingRadius: 12,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                .fill(Color.black)
            )
            .overlay {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 12,
                    bottomTrailingRadius: 12,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                .strokeBorder(
                    selected ? Token.Palette.amberPin : Color.white.opacity(0.14),
                    lineWidth: selected ? 1.5 : 0.75
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Preview Notch Eyes")
    }

    private func eyeCapsule(width: CGFloat, height: CGFloat) -> some View {
        Capsule(style: .continuous)
            .fill(Token.Palette.boneWhite)
            .frame(width: width, height: height)
            .offset(preferences.eyes.followsPointer ? gazeOffset : .zero)
    }

    // MARK: Glass Shelf + Sample Cards

    private var shelfPreview: some View {
        let shelf = preferences.shelf
        let glass = preferences.glass
        let tileW = max(50, CGFloat(shelf.cardScale) * 86)
        let tileH = tileW * 0.76
        let corner = CGFloat(glass.cornerRadius) * 0.65
        let glassSelected = surface == .glass
        let shelfSelected = surface == .shelf

        return ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(glassFill)
                .overlay {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(glassTintOverlay)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(
                            glassSelected
                                ? Token.Palette.amberPin
                                : Color.white.opacity(max(0.16, glass.rimStrength * 0.85)),
                            lineWidth: glassSelected ? 1.5 : 1
                        )
                }
                .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                .onTapGesture {
                    withAnimation(Motion.hoverOverlay) { surface = .glass }
                }

            HStack(spacing: 8) {
                sampleTile(width: shelf.imageFit == .aspect ? tileW * 1.12 : tileW, height: tileH) {
                    photoSample(fit: shelf.imageFit)
                }
                sampleTile(width: tileW, height: tileH) {
                    codeSample(theme: shelf.codeTheme)
                }
                sampleTile(width: tileW, height: tileH) {
                    noteSample
                }
                sampleTile(width: tileW, height: tileH) {
                    fileSample
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .overlay {
                if shelfSelected {
                    RoundedRectangle(cornerRadius: max(6, corner - 3), style: .continuous)
                        .strokeBorder(Token.Palette.amberPin.opacity(0.85), lineWidth: 1.25)
                        .padding(3)
                        .allowsHitTesting(false)
                }
            }
        }
        .fixedSize()
        .shadow(color: .black.opacity(0.28), radius: 12, y: 6)
    }

    private var glassFill: AnyShapeStyle {
        switch preferences.glass.material {
        case .off:
            AnyShapeStyle(Color(hex: 0x141418).opacity(0.96))
        case .regular:
            AnyShapeStyle(.ultraThinMaterial)
        case .clear:
            AnyShapeStyle(Color(hex: 0x13131C).opacity(0.46))
        }
    }

    private var glassTintOverlay: Color {
        guard preferences.glass.material != .off else { return .clear }
        switch preferences.glass.tint {
        case .none: return .clear
        case .white: return Color.white.opacity(0.20)
        case .amber: return Token.Palette.amberPin.opacity(0.28)
        }
    }

    private func sampleTile<Content: View>(
        width: CGFloat,
        height: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let frame = preferences.shelf.frameStyle
        let topPad: CGFloat = frame == .none ? 0 : 2.5
        let bottomPad: CGFloat = frame == .print ? 8 : (frame == .even ? 2.5 : 0)

        return Button {
            withAnimation(Motion.hoverOverlay) { surface = .shelf }
        } label: {
            content()
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .padding(.top, topPad)
                .padding(.horizontal, topPad)
                .padding(.bottom, bottomPad)
                .background {
                    if frame != .none {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(hex: 0xFAF8F3))
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private func photoSample(fit: ShelfSettings.ImageFit) -> some View {
        ZStack {
            Color(hex: 0x1E1F25)
            ZStack(alignment: .bottomLeading) {
                LinearGradient(
                    colors: [Color(hex: 0x72B7D5), Color(hex: 0xFBE9AC)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Circle()
                    .fill(Color(hex: 0xFFECA1))
                    .frame(width: 11, height: 11)
                    .offset(x: 34, y: -22)
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 46))
                    path.addLine(to: CGPoint(x: 24, y: 20))
                    path.addLine(to: CGPoint(x: 46, y: 36))
                    path.addLine(to: CGPoint(x: 68, y: 16))
                    path.addLine(to: CGPoint(x: 92, y: 46))
                    path.closeSubpath()
                }
                .fill(Color(hex: 0x1C4B59))
            }
            .scaleEffect(y: fit == .fit ? 0.68 : 1.0)
        }
    }

    private func codeSample(theme: ShelfSettings.CodeTheme) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Text("let")
                    .foregroundStyle(Token.Syntax.color(for: .keyword, theme: theme))
                Text("sky")
                    .foregroundStyle(Token.Syntax.color(for: .entity, theme: theme))
            }
            HStack(spacing: 3) {
                Text("=")
                    .foregroundStyle(Token.Syntax.color(for: .plain, theme: theme))
                Text(".dawn")
                    .foregroundStyle(Token.Syntax.color(for: .string, theme: theme))
            }
        }
        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(hex: 0x1C1D26))
    }

    private var noteSample: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Field notes")
                .font(.system(size: 8.5, weight: .semibold))
            Text("8:30 AM")
                .font(.system(size: 7.5))
                .opacity(0.75)
        }
        .foregroundStyle(Color(hex: 0x41362D))
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(hex: 0xFFF1CF))
    }

    private var fileSample: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: 0x2F609A), Color(hex: 0x163462)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text("PDF")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white)
        }
    }

    // MARK: Dictation Indicator Pill

    private var dictationPreview: some View {
        let viz = preferences.viz
        let palette = viz.palette.palette
        let selected = surface == .dictation
        let scale = CGFloat((viz.height - VizSettings.heightRange.lowerBound)
            / (VizSettings.heightRange.upperBound - VizSettings.heightRange.lowerBound))

        return Button {
            withAnimation(Motion.hoverOverlay) { surface = .dictation }
        } label: {
            ZStack {
                Capsule(style: .continuous)
                    .fill(palette.ink(.ground, 1))

                if viz.indicator == .exposure {
                    RadialGradient(
                        colors: [palette.ink(.accent, 0.92), palette.ink(.ink, 0.35), .clear],
                        center: .bottom,
                        startRadius: 2,
                        endRadius: 28 + scale * 14
                    )
                    .clipShape(Capsule(style: .continuous))
                } else if viz.indicator == .eyes {
                    HStack(spacing: 5) {
                        Capsule().fill(palette.ink(.ink, 1)).frame(width: 5, height: 11)
                        Capsule().fill(palette.ink(.ink, 1)).frame(width: 5, height: 11)
                    }
                } else {
                    HStack(spacing: 2.5) {
                        ForEach(Array(Self.barWeights.enumerated()), id: \.offset) { idx, weight in
                            let h = 4 + weight * (8 + scale * 10)
                            Capsule(style: .continuous)
                                .fill(idx.isMultiple(of: 3) ? palette.ink(.accent, 1) : palette.ink(.ink, 0.92))
                                .frame(width: 2.5, height: h)
                        }
                    }
                }
            }
            .frame(width: 96, height: 26)
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        selected ? Token.Palette.amberPin : Color.white.opacity(0.16),
                        lineWidth: selected ? 1.5 : 0.75
                    )
            }
            .shadow(color: .black.opacity(0.32), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Preview Dictation Indicator")
    }
}
