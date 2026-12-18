import SwiftUI

struct ClipShelf: View {
    let model: AppModel
    let shelf: ShelfSettings

    var body: some View {
        PerfProbe.shared.measure("ClipShelf.body") {
            Group {
                if model.visibleClips.isEmpty {
                    EmptyShelf(filter: model.state.filter)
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
            .scrollIndicators(.hidden)
            // A scroll view clips its content to the row height, which cuts off the lit card's 2pt lift and ring.
            .scrollClipDisabled()
            // In a leaf: `onChange(of:)` evaluates its value during body construction, so reading `state` here
            // makes every hover write rebuild this closure and every realized tile.
            .background(ScrollFollow(proxy: proxy, model: model, order: model.visibleClips))
        }
    }

    private struct ScrollFollow: View {
        let proxy: ScrollViewProxy
        let model: AppModel
        let order: [Clip]

        var body: some View {
            Color.clear
                .onChange(of: model.cursorClipID) { previous, id in
                    guard let id, model.lastInput == .keyboard else { return }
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
        LazyHStack(spacing: shelf.cardGap) {
            ForEach(Array(model.visibleClips.enumerated()), id: \.element.id) { index, clip in
                tile(clip)
                    .id(clip.id)
                    .transition(
                        .opacity.combined(with: .offset(y: 6))
                        .animation(Motion.contentFade.delay(Motion.tileDelay(index: index)))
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
