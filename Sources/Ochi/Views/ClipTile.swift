import SwiftUI

struct ClipTile: View, Equatable {
    /// Hand-written: `Clip` carries a `Color` existential, which stops SwiftUI's reflective comparison.
    /// `nonisolated` because `View` is main-actor isolated and `Equatable` is not.
    nonisolated static func == (lhs: ClipTile, rhs: ClipTile) -> Bool {
        lhs.clip == rhs.clip
            && lhs.shelf == rhs.shelf
            && lhs.model === rhs.model
    }

    let clip: Clip
    let shelf: ShelfSettings
    let model: AppModel

    @State private var pull: CGFloat = 0
    @State private var isPressing = false
    @State private var isHolding = false
    @State private var didHold = false
    @State private var holdTimer: Task<Void, Never>?
    @State private var isPointingAtFormatLabel = false
    @State private var isPointingAtSecretBand = false
    @State private var isPointingAtBitwardenChip = false
    @State private var isPointingAtMoreButton = false
    @State private var isTileHovered = false
    @State private var isMoreMenuOpen = false

    private var isSelected: Bool { model.gatheredIDs.contains(clip.id) }

    private var isDoomed: Bool { model.isPendingDelete(clip) }

    /// A gesture, not a `Button`: a `Button` consumes mouse-down/up and reports only a click, which loses the pull.
    /// Split in two to keep the type checker within its time budget.
    var body: some View {
        if PerfProbe.shared.printsViewChanges { Self._printChanges() }
        return PerfProbe.shared.measure("ClipTile.body") { accessible(interactive) }
    }

    private var interactive: some View {
        LitChrome(
            clip: clip,
            shelf: shelf,
            model: model,
            isSelected: isSelected,
            pull: pull
        ) {
            mount
        }
        .saturation(isDoomed ? 0 : 1)
        .opacity(isDoomed ? 0.4 : 1)
        .animation(Motion.contentFade, value: isDoomed)
        .animation(Motion.contentFade, value: cardWidth)
        .scaleEffect(isHolding ? 0.97 : 1)
        .animation(Motion.hoverOverlay, value: isHolding)
        .gesture(press)
        .overlay(alignment: .topTrailing) { moreButtonOverlay }
        .help(helpText)
        .onHover { hovering in
            isTileHovered = hovering
            model.send(.hover(hovering ? clip.id : nil))
        }
        .onDisappear(perform: endGesture)
    }

    private func accessible(_ view: some View) -> some View {
        view
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(isSelected ? "Selected" : "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Paste") { model.copyFromCard(clip) }
            .accessibilityAction(
                named: clip.isFavorite ? "Remove from favorites" : "Add to favorites"
            ) {
                model.favoriteFromCard(clip)
            }
            .accessibilityAction(named: "Delete") {
                withAnimation(Motion.contentFade) {
                    model.delete(model.targets(of: clip).map(\.id))
                }
            }
            .accessibilityActions {
                if type.variants(for: clip).count > 1 {
                    Button("Next reading") { model.cycleVariant(clip, .next) }
                    Button("Previous reading") { model.cycleVariant(clip, .previous) }
                }
            }
    }

    // MARK: Gesture

    /// One `DragGesture(minimumDistance: 0)` instead of tap + long press + drag: a fired `LongPressGesture`
    /// still lets the following `TapGesture` recognise, so a hold would star and paste.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isPressing {
                    isPressing = true
                    beginHold()
                }
                if !PullIntent.isClick(dx: value.translation.width, dy: value.translation.height) {
                    cancelHold()
                }
                pull = PullIntent.resisted(value.translation.height)
            }
            .onEnded { value in
                cancelHold()
                isPressing = false
                let intent = PullIntent.resolve(pull)
                let wasClick = PullIntent.isClick(
                    dx: value.translation.width,
                    dy: value.translation.height
                )
                let held = didHold
                didHold = false

                withAnimation(Motion.pullRelease) { pull = 0 }

                switch intent {
                case .delete:
                    withAnimation(Motion.contentFade) { _ = model.deleteFromCard(clip) }
                case .favorite:
                    model.favoriteFromCard(clip)
                case .none:
                    guard !held, wasClick else { break }
                    let modifiers = model.modifierFlags()
                    if modifiers.contains(.shift) {
                        model.extendSelection(to: clip)
                    } else if modifiers.contains(.command) {
                        model.toggleSelection(of: clip)
                    } else if isPointingAtMoreButton {
                        // Guard in case a click reaches the tile gesture while over the `⋯` control.
                        break
                    } else if isPointingAtBitwardenChip {
                        // A `Button` on the card face does not reliably win against `minimumDistance: 0`; one that lost would paste the key.
                        model.sendToBitwarden(clip)
                    } else if isPointingAtFormatLabel {
                        // Resolved by pointer location at mouse-up: a child `TapGesture` does not reliably lose to this recogniser,
                        // so both fired and the card cycled and pasted.
                        model.cycleVariant(clip, .next)
                    } else {
                        model.copyFromCard(clip)
                    }
                }
            }
    }

    private func endGesture() {
        cancelHold()
        isPressing = false
        withAnimation(Motion.pullRelease) { pull = 0 }
    }

    /// The band has no gesture: a simultaneous `LongPressGesture` there revealed and starred on one hold, and a
    /// higher-priority one risks the click that pastes. The band reports hover and this timer checks it.
    private func beginHold() {
        holdTimer?.cancel()
        isHolding = true
        holdTimer = Task { @MainActor in
            try? await Task.sleep(for: Motion.longPress)
            guard !Task.isCancelled else { return }
            didHold = true
            isHolding = false
            if isPointingAtSecretBand, clip.isVaulted {
                model.revealFromCard(clip)
            } else {
                model.favoriteFromCard(clip)
            }
        }
    }

    private func cancelHold() {
        holdTimer?.cancel()
        holdTimer = nil
        isHolding = false
    }

    private var mount: some View {
        VStack(spacing: 0) {
            card
            if shelf.footerOnMat {
                footer.frame(
                    maxWidth: .infinity,
                    minHeight: shelf.footerBandHeight,
                    alignment: .leading
                )
            }
        }
        .padding(shelf.frameInset)
        .background(shelf.frameFill, in: frameShape)
    }

    private var card: some View {
        type.card(clip, context)
            .frame(width: cardWidth, height: shelf.cardHeight)
            .clipShape(cardShape)
            // `clipShape` clips the drawing but not the hit area; without this a `.fill` overflow takes hover and clicks for the neighbouring card.
            .contentShape(cardShape)
            .overlay(alignment: .bottomLeading) {
                if !shelf.footerOnMat { footer }
            }
            .overlay { actionOverlay }
    }

    @ViewBuilder
    private var footnoteBadge: some View {
        if let footnote = type.footnote(clip, context) {
            HStack(spacing: 2) {
                Image(systemName: footnote.symbol)
                if let text = footnote.text { Text(text) }
            }
            .font(shelf.metaFont)
            .foregroundStyle(footerTint.opacity(0.62))
        }
    }

    private var cardWidth: CGFloat {
        type.width(in: shelf, imageAspect: imageAspect)
    }

    private var imageAspect: CGFloat? {
        guard shelf.imageFit == .aspect, let name = clip.blobFilename else { return nil }
        return model.thumbnails?.aspect(name)
    }

    // MARK: The kind

    private var type: any ClipType { clip.kind.type }

    private var context: CardContext {
        CardContext(
            shelf: shelf,
            thumbnails: model.thumbnails,
            variant: model.variant(for:),
            colorFormat: model.colorFormat(for:),
            colorText: model.colorText(for:),
            compression: model.compression(for:),
            annotationCount: model.annotationCount(for:),
            isPointingAtFormatLabel: isPointingAtFormatLabel,
            onFormatLabelHover: { isPointingAtFormatLabel = $0 },
            onSecretBandHover: { isPointingAtSecretBand = $0 },
            onBitwardenChipHover: { isPointingAtBitwardenChip = $0 },
            sendToBitwarden: clip.isVaulted && Preferences.shared.bitwardenEnabled
                ? { model.sendToBitwarden(clip) }
                : nil
        )
    }

    // MARK: Chrome

    private var cardShape: RoundedRectangle { tileCardShape(shelf) }

    private var frameShape: RoundedRectangle { tileFrameShape(shelf) }

    private var footerTint: Color {
        if shelf.footerOnMat { return shelf.frameContrast }
        guard clip.kind == .color, let fill = clip.color else { return Token.Palette.boneWhite }
        return Token.Palette.contrasting(on: fill)
    }

    private var footer: some View {
        HStack(spacing: Token.Metric.base + 2) {
            if let icon = SourceIcon.icon(forBundleID: clip.sourceBundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: shelf.footerIconSize, height: shelf.footerIconSize)
            }
            StampText(createdAt: clip.createdAt, font: shelf.metaFont, tint: footerTint)

            if clip.kind == .file, let bytes = clip.byteSize {
                Text(bytes.formattedBytes)
                    .font(shelf.metaFont)
                    .foregroundStyle(footerTint.opacity(0.62))
            }

            footnoteBadge
        }
        .lineLimit(1)
        .padding(.horizontal, shelf.footerOnMat ? Token.Metric.base : shelf.contentInset)
        .padding(.bottom, shelf.footerOnMat ? 0 : shelf.contentInset)
        .frame(width: cardWidth, alignment: .leading)
    }

    private var moreButtonOverlay: some View {
        MoreButtonOverlay(
            clip: clip,
            shelf: shelf,
            model: model,
            pull: pull,
            isVisible: isTileHovered || isPointingAtMoreButton || isMoreMenuOpen,
            onHoverChange: { isPointingAtMoreButton = $0 },
            onMenuOpenChange: { isMoreMenuOpen = $0 }
        )
    }

    @ViewBuilder
    private var actionOverlay: some View {
        if hasBadge {
            // A removal with no transition cuts its children's transitions short, so the star would snap away instead of fading.
            glass.transition(.opacity)
        }
    }

    private var glass: some View {
        GlassEffectContainer(spacing: Token.Metric.glassMergeNone) { badges }
    }

    private var hasBadge: Bool { clip.isFavorite || isSelected || pull != 0 }

    private var badges: some View {
        // An overlay sizes to its content; without filling the tile every badge collapses to the centre.
        ZStack {
            Color.clear

            if clip.isFavorite {
                star.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            if isSelected {
                check.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }

            pullGlyph
        }
        .padding(Token.Metric.base)
    }

    /// The transition is required: a glass view in a `GlassEffectContainer` whose `if` flips with no transaction
    /// leaves the container drawing the badge after un-starring. The transaction is opened by `AppModel.toggleFavorite`.
    private var star: some View {
        Image(systemName: "star.fill")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Token.Palette.amberPin)
            .frame(width: Token.Metric.overlayChipSize, height: Token.Metric.overlayChipSize)
            .glassEffect(Token.Surface.overlay, in: Circle())
            .transition(.opacity)
    }

    private var check: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Token.Palette.slateSink)
            .frame(width: Token.Metric.selectionBadgeSize, height: Token.Metric.selectionBadgeSize)
            .background(Token.Palette.boneWhite, in: Circle())
            .transition(.opacity)
    }

    @ViewBuilder
    private var pullGlyph: some View {
        if let hint = pullHint {
            HStack(spacing: 3) {
                Image(systemName: hint.symbol)
                    .font(.system(size: 12, weight: .semibold))
                if hint.count > 1 {
                    Text(verbatim: "\(hint.count)")
                        .font(Token.Typo.meta)
                }
            }
            .foregroundStyle(hint.tint)
            .frame(minWidth: Token.Metric.pullGlyphSize, minHeight: Token.Metric.pullGlyphSize)
            .padding(.horizontal, hint.count > 1 ? Token.Metric.base : 0)
            .glassEffect(Token.Surface.overlay, in: Capsule(style: .continuous))
            .scaleEffect(0.7 + 0.3 * glyphProgress)
            .opacity(Double(glyphProgress))
        }
    }

    private var glyphProgress: CGFloat { PullIntent.progress(pull) }

    private var pullHint: (symbol: String, tint: Color, count: Int)? {
        guard pull != 0 else { return nil }
        let targets = model.targets(of: clip)
        guard let glyph = PullGlyph.resolve(
            pull: pull,
            targetCount: targets.count,
            unfavoritedCount: targets.count(where: model.isDeletable)
        ) else { return nil }
        switch glyph.kind {
        case .delete:
            return ("trash.fill", Token.Palette.error, glyph.count)
        case .favorite:
            return ("star.fill", Token.Palette.amberPin, glyph.count)
        case .unfavorite:
            return ("star.slash.fill", Token.Palette.amberPin, glyph.count)
        case .locked:
            return ("lock.fill", Token.Palette.amberPin, glyph.count)
        }
    }

    private var helpText: String { type.helpText(clip, context) }

    private var accessibilityLabel: String { type.accessibilityLabel(clip, context) }
}

private struct MoreButtonOverlay: View {
    let clip: Clip
    let shelf: ShelfSettings
    let model: AppModel
    let pull: CGFloat
    let isVisible: Bool
    let onHoverChange: (Bool) -> Void
    let onMenuOpenChange: (Bool) -> Void

    private var isLit: Bool { model.cursorClipID == clip.id }

    var body: some View {
        if isVisible {
            ClipMoreButton(
                clip: clip,
                model: model,
                onHoverChange: onHoverChange,
                onMenuOpenChange: onMenuOpenChange
            )
            .frame(width: Token.Metric.overlayChipSize, height: Token.Metric.overlayChipSize)
            .padding(shelf.frameInset + Token.Metric.base)
            .offset(y: (isLit ? -2 : 0) + pull)
            .animation(Motion.hoverOverlay, value: isLit)
            .transition(.opacity)
        }
    }
}

private struct LitChrome<Content: View>: View {
    let clip: Clip
    let shelf: ShelfSettings
    let model: AppModel
    let isSelected: Bool
    let pull: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        content
            .overlay { ring }
            .offset(y: (isLit ? -2 : 0) + pull)
            .animation(Motion.hoverOverlay, value: isLit)
    }

    private var isLit: Bool { model.cursorClipID == clip.id }

    private var isFlashing: Bool { model.flashingClipIDs.contains(clip.id) }

    private var isFailing: Bool { model.failedClipIDs.contains(clip.id) }

    private var ring: some View {
        (shelf.isFrameEnabled ? tileFrameShape(shelf) : tileCardShape(shelf))
            .strokeBorder(ringColor, lineWidth: ringWidth)
    }

    private var ringWidth: CGFloat {
        isSelected ? Token.Metric.selectionRingWidth : 1
    }

    private var ringColor: Color {
        if isFailing { return Token.Palette.error }
        if isFlashing { return Token.Palette.success }
        if isSelected {
            return shelf.isFrameEnabled ? shelf.frameContrast : Token.Palette.boneWhite
        }
        guard shelf.isFrameEnabled else {
            return isLit ? Token.Palette.hairlineHover : restingBorder
        }
        return isLit ? shelf.frameContrast : .clear
    }

    private var restingBorder: Color {
        guard clip.kind == .color, let fill = clip.color, fill.relativeLuminance < 0.04
        else { return Token.Palette.hairline }
        return Token.Palette.hairlineHover
    }
}

private struct StampText: View {
    let createdAt: Date
    let font: Font
    let tint: Color

    private static let epoch = Date()

    /// Environment, not a `ClipTile` property: a property would be compared by `==` and make every tick rebuild the card.
    @Environment(\.shelfStampsTicking) private var isTicking

    var body: some View {
        Group {
            if isTicking {
                TimelineView(.periodic(from: Self.epoch, by: Motion.stampRefreshInterval)) { tick in
                    label(tick.date)
                }
            } else {
                label(.now)
            }
        }
        .font(font)
        .foregroundStyle(tint)
    }

    private func label(_ now: Date) -> Text {
        Text(createdAt.compactAgo(from: now))
    }
}

extension EnvironmentValues {
    @Entry var shelfStampsTicking = false
}

private func tileCardShape(_ shelf: ShelfSettings) -> RoundedRectangle {
    RoundedRectangle(cornerRadius: shelf.cardRadius, style: .continuous)
}

private func tileFrameShape(_ shelf: ShelfSettings) -> RoundedRectangle {
    RoundedRectangle(cornerRadius: shelf.frameRadius, style: .continuous)
}
