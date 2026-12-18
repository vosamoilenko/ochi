import SwiftUI

struct NotchToolbar: View {
    let model: AppModel
    var notchWidth: CGFloat = Token.Metric.syntheticNotchWidth
    var hasHardwareNotch = false

    @Namespace private var glaze

    private var gesturesMuted: Bool { Preferences.shared.areGesturesMuted }

    var body: some View {
        GlassEffectContainer(spacing: Token.Metric.glassMergeNone) { strip }
    }

    private var strip: some View {
        let content = StripContent.resolve(model: model)
        return HStack(spacing: 0) {
            HStack(spacing: Token.Metric.base) {
                IconButton(
                    symbol: "magnifyingglass",
                    help: "Search clips",
                    isActive: model.state.isSearching
                ) {
                    model.openSearchFromToolbar()
                }
                .glassEffectID("search", in: glaze)

                if model.state.isSearching {
                    SearchField(model: model)
                        .padding(.horizontal, Token.Metric.chipPaddingH)
                        .frame(maxWidth: Token.Metric.searchFieldWidth)
                        .frame(height: Token.Metric.iconButtonSize)
                        .glassEffect(Token.Surface.control, in: Capsule(style: .continuous))
                        .glassEffectID("searchField", in: glaze)
                        .glassEffectTransition(.matchedGeometry)
                }

                statement(content)

                Spacer(minLength: 0)

                if hasHardwareNotch { version }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ZStack {
                if !hasHardwareNotch { version }
            }
            .frame(width: notchWidth)

            HStack(spacing: Token.Metric.base) {
                Spacer(minLength: 0)

                controls(content)

                IconButton(
                    symbol: gesturesMuted ? "gamecontroller.fill" : "gamecontroller",
                    help: gesturesMuted
                        ? "Game mode is on: double Shift and double Control do nothing. Click to turn them back on"
                        : "Game mode: turn off double Shift and double Control while you play",
                    isActive: gesturesMuted
                ) {
                    Preferences.shared.areGesturesMuted.toggle()
                }

                IconButton(
                    symbol: model.isShowingImages ? "photo.fill" : "photo",
                    help: model.isShowingImages
                        ? "Show all clips (⌥I)"
                        : "Show images only (⌥I)",
                    isActive: model.isShowingImages
                ) {
                    model.toggleImagesFilter()
                }

                IconButton(
                    symbol: model.isShowingFavorites ? "star.fill" : "star",
                    help: model.isShowingFavorites
                        ? "Show all clips (⌥F)"
                        : "Show favorites only (⌥F)",
                    isActive: model.isShowingFavorites
                ) {
                    model.toggleFavoritesFilter()
                }

                IconButton(
                    symbol: model.isShowingVault ? "lock.fill" : "lock",
                    help: model.isShowingVault ? "Close the vault" : "Show the vault",
                    isActive: model.isShowingVault
                ) {
                    model.toggleVault()
                }

                IconButton(
                    symbol: model.state.isPinned ? "pin.fill" : "pin",
                    help: model.state.isPinned ? "Unpin panel" : "Keep panel open",
                    isActive: model.state.isPinned
                ) {
                    model.send(.togglePin)
                }

                IconButton(symbol: "gearshape", help: "Settings") {
                    model.showSettings()
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private var version: some View {
        if let marketing = AppVersion.marketing {
            Text(verbatim: "v\(marketing)")
                .font(Token.Typo.meta)
                .foregroundStyle(Token.Palette.fogLow)
                .help(AppVersion.displayString.map { "Ochi \($0)" } ?? "")
        }
    }

    @ViewBuilder
    private func statement(_ content: StripContent?) -> some View {
        switch content {
        case .confirmDelete(let question):
            DeleteConfirmBar(question: question, model: model).statement
                .transition(.opacity)
        case .hint(let hint):
            PasteHintBar(hint: hint, model: model).statement
                .transition(.opacity)
        case .notice(let notice):
            Text(notice)
                .font(Token.Typo.control)
                .foregroundStyle(Token.Palette.ashMid)
                .lineLimit(1)
                .transition(.opacity)
        case .selection:
            SelectionBar(model: model).statement
                .transition(.opacity)
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private func controls(_ content: StripContent?) -> some View {
        switch content {
        case .confirmDelete(let question):
            DeleteConfirmBar(question: question, model: model).controls
                .transition(.opacity)
        case .hint(let hint):
            PasteHintBar(hint: hint, model: model).controls
                .transition(.opacity)
        case .notice:
            EmptyView()
        case .selection:
            SelectionBar(model: model).controls
                .transition(.opacity)
        case nil:
            EmptyView()
        }
    }
}

private enum StripContent {
    case confirmDelete(question: String)
    case hint(PasteHint)
    case notice(String)
    case selection

    @MainActor
    static func resolve(model: AppModel) -> StripContent? {
        if let question = model.pendingDeleteQuestion { return .confirmDelete(question: question) }
        guard !model.state.isSearching else { return nil }
        if let hint = model.hint { return .hint(hint) }
        if let notice = model.selectionNotice { return .notice(notice) }
        return model.hasSelection ? .selection : nil
    }
}

@MainActor
private struct PasteHintBar {
    let hint: PasteHint
    let model: AppModel

    var statement: some View {
        HStack(spacing: Token.Metric.base + 2) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 10, weight: .semibold))
            Text(hint.message)
                .font(Token.Typo.control)
        }
        .foregroundStyle(Token.Palette.warning)
    }

    var controls: some View {
        HStack(spacing: Token.Metric.base + 2) {
            if let label = hint.actionLabel {
                Button(label) { model.grantAccessibility() }
                    .buttonStyle(.plain)
                    .font(Token.Typo.controlActive)
                    .foregroundStyle(Token.Palette.boneWhite)
                    .underline()
            }

            IconButton(symbol: "xmark", help: "Dismiss") { model.dismissHint() }
        }
    }
}

@MainActor
private struct DeleteConfirmBar {
    let question: String
    let model: AppModel

    var statement: some View {
        HStack(spacing: Token.Metric.base) {
            Image(systemName: "trash.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Token.Palette.error)

            Text(verbatim: question)
                .font(Token.Typo.control)
                .foregroundStyle(Token.Palette.boneWhite)
                .monospacedDigit()
        }
    }

    var controls: some View {
        HStack(spacing: Token.Metric.base) {
            KeyHintButton(key: "⏎", label: "Delete", tint: Token.Palette.error) {
                model.confirmPendingDelete()
            }
            KeyHintButton(key: "esc", label: "Cancel", tint: Token.Palette.fogLow) {
                model.cancelPendingDelete()
            }
        }
    }
}

private struct KeyHintButton: View {
    let key: String
    let label: String
    let tint: Color
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(key)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .opacity(0.75)
                Text(label)
                    .font(Token.Typo.controlActive)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, Token.Metric.chipPaddingH)
            .frame(height: Token.Metric.iconButtonSize)
            .glassEffect(
                isHovering ? Token.Surface.control : Token.Surface.none,
                in: Capsule(style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.hoverOverlay) { isHovering = hovering }
        }
    }
}

@MainActor
private struct SelectionBar {
    let model: AppModel

    private var count: Int { model.state.selection.count }
    private var willStar: Bool { model.selectionHasUnfavorited }

    var statement: some View {
        Text("\(count) selected")
            .font(Token.Typo.control)
            .foregroundStyle(Token.Palette.boneWhite)
            .monospacedDigit()
    }

    var controls: some View {
        HStack(spacing: Token.Metric.base) {
            IconButton(
                symbol: "arrow.triangle.merge",
                help: "Merge into one clip (⌥M — the originals move into it; hold ⌥ to keep them)"
            ) {
                model.mergeSelected(
                    keepingSources: NSEvent.modifierFlags.contains(.option)
                )
            }

            IconButton(
                symbol: willStar ? "star" : "star.slash",
                help: willStar ? "Add all to favorites" : "Remove all from favorites"
            ) {
                model.toggleFavoriteSelected()
            }

            IconButton(symbol: "trash", help: "Delete selected") {
                withAnimation(Motion.contentFade) { model.deleteSelected() }
            }

            IconButton(symbol: "xmark", help: "Deselect all") {
                model.send(.clearSelection)
            }
        }
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var isActive = false
    /// A `.foregroundStyle` from outside cannot set this: the glyph sets its own, and the innermost style wins.
    var tint: Color? = nil
    let action: () -> Void

    @State private var isHovering = false
    @State private var isPressed = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Token.Metric.iconGlyph, weight: .medium))
                .foregroundStyle(foreground)
                .frame(width: Token.Metric.iconButtonSize, height: Token.Metric.iconButtonSize)
                .background {
                    if isActive {
                        control.fill(Token.Palette.boneWhite)
                    }
                }
                // Unconditional, with `.none` at rest: an `if` would swap the view and the glaze would pop instead of growing.
                .glassEffect(glass, in: control)
                .scaleEffect(isPressed ? 0.94 : 1)
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering in
            withAnimation(Motion.hoverOverlay) { isHovering = hovering }
        }
        .onLongPressGesture(minimumDuration: 0, pressing: { pressing in
            withAnimation(Motion.hoverOverlay) { isPressed = pressing }
        }, perform: {})
    }

    private var control: RoundedRectangle {
        RoundedRectangle(cornerRadius: Token.Metric.controlRadius, style: .continuous)
    }

    private var glass: Glass {
        isHovering && !isActive ? Token.Surface.control : Token.Surface.none
    }

    private var foreground: Color {
        if isActive { return Token.Palette.slateSink }
        if let tint { return isHovering ? tint : tint.opacity(0.8) }
        return isHovering ? Token.Palette.boneWhite : Token.Palette.fogLow
    }
}
