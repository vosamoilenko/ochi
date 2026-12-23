import AppKit
import SwiftUI

enum HorizontalWheelScroll {
    static let lineStep: CGFloat = 28

    /// Maps a vertical scroll-wheel delta to a horizontal scroll offset delta (in points)
    /// when the event is vertical-only (standard notched mouse wheel, smooth vertical mouse wheel,
    /// or a purely vertical trackpad swipe). Returns `nil` for horizontal/diagonal trackpad swipes
    /// so native horizontal trackpad physics pass through untouched.
    static func horizontalDelta(
        deltaX: CGFloat,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool,
        isTrackpadGesture: Bool
    ) -> CGFloat? {
        guard deltaY != 0 else { return nil }
        if abs(deltaX) >= abs(deltaY) { return nil }
        if isTrackpadGesture && abs(deltaX) > 0.5 { return nil }
        let scale: CGFloat = hasPreciseDeltas ? 1.0 : lineStep
        return -deltaY * scale
    }

    static func nextOffset(
        current: CGFloat,
        delta: CGFloat,
        contentWidth: CGFloat,
        containerWidth: CGFloat
    ) -> CGFloat {
        let maxOffset = max(0, contentWidth - containerWidth)
        return min(max(0, current + delta), maxOffset)
    }
}

private struct ShelfScrollMetrics: Equatable {
    var offsetX: CGFloat = 0
    var contentWidth: CGFloat = 0
    var containerWidth: CGFloat = 0

    var maxOffset: CGFloat { max(0, contentWidth - containerWidth) }
}

struct ClipShelf: View {
    let model: AppModel
    let shelf: ShelfSettings

    @State private var scrollPosition = ScrollPosition(edge: .leading)
    @State private var scrollMetrics = ShelfScrollMetrics()
    @State private var wheelTargetX: CGFloat?

    private var visiblePendingRecordings: [AppModel.PendingRecording] {
        // Short-circuit before touching `model.state` so ordinary hover churn does not subscribe `ClipShelf.body` to `state`.
        let pending = model.pendingRecordings
        guard !pending.isEmpty,
              model.activeFilter == .recent || model.activeFilter == .files,
              model.state.searchQuery.isEmpty
        else { return [] }
        return pending
    }

    var body: some View {
        PerfProbe.shared.measure("ClipShelf.body") {
            Group {
                if model.visibleClips.isEmpty && visiblePendingRecordings.isEmpty {
                    EmptyShelf(filter: model.activeFilter)
                } else {
                    let _ = PerfProbe.shared.end("launch.toFirstShelf")
                    row
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var row: some View {
        scroller.mask(shelf.edgeMask.padding(.vertical, -Self.hoverOverhang))
    }

    private var scroller: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                cards
            }
            .scrollPosition($scrollPosition)
            .scrollIndicators(.hidden)
            // A scroll view clips its content to the row height, which cuts off the lit card's 2pt lift and ring.
            .scrollClipDisabled()
            .onScrollGeometryChange(for: ShelfScrollMetrics.self) { geo in
                ShelfScrollMetrics(
                    offsetX: geo.contentOffset.x + geo.contentInsets.leading,
                    contentWidth: geo.contentSize.width,
                    containerWidth: geo.containerSize.width
                )
            } action: { _, metrics in
                scrollMetrics = metrics
                if let target = wheelTargetX, abs(metrics.offsetX - target) < 1 {
                    wheelTargetX = nil
                }
            }
            // In a leaf: `onChange(of:)` evaluates its value during body construction, so reading `state`
            // or `cursorClipID` here would make every hover write rebuild this closure and every realized tile.
            .background(
                ScrollFollow(
                    proxy: proxy,
                    model: model,
                    order: model.visibleClips,
                    onResetWheel: { wheelTargetX = nil }
                )
            )
            .background(
                ShelfWheelBridge { sample in
                    handleWheelSample(sample)
                }
            )
        }
    }

    @MainActor
    private func handleWheelSample(_ sample: WheelSample) -> Bool {
        guard let dx = HorizontalWheelScroll.horizontalDelta(
            deltaX: sample.deltaX,
            deltaY: sample.deltaY,
            hasPreciseDeltas: sample.hasPreciseDeltas,
            isTrackpadGesture: sample.isTrackpad
        ) else {
            wheelTargetX = nil
            return false
        }
        guard scrollMetrics.maxOffset > 0.5 else { return false }

        let base = wheelTargetX ?? scrollMetrics.offsetX
        let target = HorizontalWheelScroll.nextOffset(
            current: base,
            delta: dx,
            contentWidth: scrollMetrics.contentWidth,
            containerWidth: scrollMetrics.containerWidth
        )
        wheelTargetX = target
        if sample.hasPreciseDeltas {
            scrollPosition.scrollTo(x: target)
        } else {
            withAnimation(.easeOut(duration: 0.12)) {
                scrollPosition.scrollTo(x: target)
            }
        }
        return true
    }

    private struct ScrollFollow: View {
        let proxy: ScrollViewProxy
        let model: AppModel
        let order: [Clip]
        let onResetWheel: () -> Void

        var body: some View {
            Color.clear
                .onChange(of: model.activeFilter) { _, _ in
                    onResetWheel()
                }
                .onChange(of: model.cursorClipID) { previous, id in
                    guard model.lastInput == .keyboard else { return }
                    onResetWheel()
                    guard let id else { return }
                    // No anchor: `.center` re-centres the row on every arrow press and restarts the animation at key-repeat rate;
                    // anchorless `scrollTo` scrolls the minimum distance and does nothing while the card is visible.
                    guard isNeighbour(of: previous, id) else {
                        // Unanimated: animating a long jump makes the `LazyHStack` build and lay out every card in between.
                        proxy.scrollTo(id)
                        return
                    }
                    withAnimation(Motion.contentFade) { proxy.scrollTo(id) }
                }
        }

        private func isNeighbour(of previous: UUID?, _ id: UUID) -> Bool {
            guard let previous else { return false }
            guard let from = order.firstIndex(where: { $0.id == previous }),
                  let to = order.firstIndex(where: { $0.id == id })
            else { return false }
            return abs(from - to) == 1
        }
    }

    private var cards: some View {
        let visible = model.visibleClips
        // Stagger delay only applies to the leading cards; avoid copying the whole history via `Array(enumerated())`.
        let headIndex = Dictionary(
            uniqueKeysWithValues: visible.prefix(8).enumerated().map { ($0.element.id, $0.offset) }
        )
        return LazyHStack(spacing: shelf.cardGap) {
            ForEach(visiblePendingRecordings) { pending in
                PendingRecordingTile(pending: pending, shelf: shelf)
                    .id(pending.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            ForEach(visible) { clip in
                let delay = headIndex[clip.id].map { Motion.tileDelay(index: $0) } ?? 0
                tile(clip)
                    .id(clip.id)
                    .transition(
                        .opacity.combined(with: .offset(y: 6))
                        .animation(Motion.contentFade.delay(delay))
                    )
            }
        }
        .padding(.leading, shelf.leadingPadding)
        .padding(.trailing, shelf.trailingPadding)
        .environment(\.shelfStampsTicking, model.isExpanded)
    }

    private func tile(_ clip: Clip) -> some View {
        ClipTile(clip: clip, shelf: shelf, model: model).equatable()
    }

    private static let hoverOverhang: CGFloat = 6
}

private struct WheelSample: Sendable {
    let deltaX: CGFloat
    let deltaY: CGFloat
    let hasPreciseDeltas: Bool
    let isTrackpad: Bool
}

/// Captures vertical mouse-wheel events directed at the shelf bounds so standard scroll-wheel mice
/// can slide the horizontal clip strip without holding Shift.
private struct ShelfWheelBridge: NSViewRepresentable {
    var onWheel: @MainActor (WheelSample) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onWheel = onWheel
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onWheel = onWheel
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.tearDown()
    }

    @MainActor
    final class MonitorView: NSView {
        var onWheel: (@MainActor (WheelSample) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installIfNeeded()
            } else {
                tearDown()
            }
        }

        private func installIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let windowNumber = event.windowNumber
                let locationInWindow = event.locationInWindow
                let sample = WheelSample(
                    deltaX: event.scrollingDeltaX,
                    deltaY: event.scrollingDeltaY,
                    hasPreciseDeltas: event.hasPreciseScrollingDeltas,
                    isTrackpad: !event.phase.isEmpty || !event.momentumPhase.isEmpty
                )
                let consumed = MainActor.assumeIsolated {
                    guard let self, let window = self.window, window.windowNumber == windowNumber else {
                        return false
                    }
                    let local = self.convert(locationInWindow, from: nil)
                    guard self.bounds.contains(local) else { return false }
                    return self.onWheel?(sample) ?? false
                }
                return consumed ? nil : event
            }
        }

        func tearDown() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

private struct PendingRecordingTile: View {
    let pending: AppModel.PendingRecording
    let shelf: ShelfSettings

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: shelf.cardRadius, style: .continuous)
    }

    private var frameShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: shelf.frameRadius, style: .continuous)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Token.Palette.slateSink
                if let image = pending.thumbnail {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: shelf.imageContentMode)
                        .opacity(0.65)
                }
            }
            .frame(width: shelf.cardWidth, height: shelf.cardHeight)
            .clipShape(cardShape)
            .overlay(alignment: .bottom) {
                if shelf.imageScrimHeight > 0 {
                    Token.Palette.tileScrim.frame(height: shelf.imageScrimHeight)
                }
            }
            .overlay {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                    Text("Processing…")
                        .font(shelf.metaFont)
                        .foregroundStyle(Token.Palette.boneWhite)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.black.opacity(0.62), in: Capsule(style: .continuous))
            }
            .overlay(alignment: .bottomLeading) {
                if !shelf.footerOnMat { footer }
            }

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
        .overlay {
            (shelf.isFrameEnabled ? frameShape : cardShape)
                .strokeBorder(Token.Palette.hairlineHover, lineWidth: 1)
        }
        .accessibilityLabel("Processing recording")
    }

    private var footer: some View {
        HStack(spacing: Token.Metric.base + 2) {
            Image(systemName: "video.fill")
                .font(.system(size: max(9, shelf.footerIconSize - 2), weight: .semibold))
                .foregroundStyle(Token.Palette.amberPin)
            Text("Saving…")
                .font(shelf.metaFont)
                .foregroundStyle(shelf.footerOnMat ? shelf.frameContrast : Token.Palette.boneWhite)
        }
        .lineLimit(1)
        .padding(.horizontal, shelf.footerOnMat ? Token.Metric.base : shelf.contentInset)
        .padding(.bottom, shelf.footerOnMat ? 0 : shelf.contentInset)
        .frame(width: shelf.cardWidth, alignment: .leading)
    }
}

struct EmptyShelf: View {
    let filter: ClipFilter

    var body: some View {
        VStack(spacing: Token.Metric.base * 3) {
            Image(systemName: filter.emptySymbol)
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(Token.Palette.fogLow)
            Text(filter.emptyMessage)
                .font(Token.Typo.bodyStrong)
                .foregroundStyle(Token.Palette.ashMid)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
