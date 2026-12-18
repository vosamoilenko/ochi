import AppKit
import SwiftUI

struct BottomPaneSlab: View {
    let model: AppModel
    let pane: PanelState.BottomPane
    let shelf: ShelfSettings
    let preferences: Preferences

    @State private var dragOrigin: CGFloat?
    @State private var isHovering = false
    @State private var hasPushedCursor = false

    var body: some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(height: preferences.bottomPaneHeight, alignment: .top)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Token.Palette.slateSink.opacity(0.92))
            .overlay(
                RoundedRectangle(cornerRadius: Token.Metric.panelRadius, style: .continuous)
                    .strokeBorder(Token.Palette.hairline, lineWidth: 1)
            )
            .clipShape(
                RoundedRectangle(cornerRadius: Token.Metric.panelRadius, style: .continuous)
            )
            .overlay(alignment: .bottom) { grip }
    }

    private var grip: some View {
        Rectangle()
            .fill(.clear)
            .frame(height: Token.Metric.bottomPaneGripHeight)
            .contentShape(Rectangle())
            .overlay {
                Capsule()
                    .fill(Token.Palette.fogLow.opacity(dragOrigin == nil ? 0.35 : 0.7))
                    .frame(width: 28, height: 3)
                    .opacity(isHovering || dragOrigin != nil ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: isHovering)
            }
            .onHover { hovering in
                isHovering = hovering
                // Borderless panel with no resize edges, so AppKit does not manage this cursor. Balanced by the flag:
                // an unpaired `pop` removes another cursor, and a hover ended by the slab closing never sends `false`.
                if hovering, !hasPushedCursor {
                    NSCursor.resizeUpDown.push()
                    hasPushedCursor = true
                } else if !hovering, hasPushedCursor {
                    NSCursor.pop()
                    hasPushedCursor = false
                }
            }
            .onDisappear {
                if hasPushedCursor {
                    NSCursor.pop()
                    hasPushedCursor = false
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let origin = dragOrigin ?? preferences.bottomPaneHeight
                        if dragOrigin == nil { dragOrigin = origin }
                        preferences.bottomPaneHeight = Token.Metric.clampBottomPaneHeight(
                            origin + value.translation.height
                        )
                    }
                    .onEnded { _ in dragOrigin = nil }
            )
    }

    @ViewBuilder
    private var content: some View {
        switch pane {
        case .content: ContentPane(model: model, shelf: shelf)
        case .vault: VaultPane(model: model)
        }
    }
}

struct BottomPaneHeader<Detail: View>: View {
    let title: String
    let model: AppModel
    @ViewBuilder var detail: Detail

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: title)
                .font(.system(size: 9, weight: .semibold).monospaced())
                .foregroundStyle(Token.Palette.fogLow)
                .tracking(0.6)

            detail

            Spacer(minLength: 6)

            IconButton(symbol: "xmark", help: "Close (esc)") {
                model.send(.escape)
            }
        }
        .lineLimit(1)
        .padding(.bottom, 4)
    }
}
