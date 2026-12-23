import SwiftUI

struct NotchRootView: View {
    let model: AppModel
    var preferences: Preferences = .shared
    var keyboard: KeyboardOwner?
    var measuredSeamHeight: CGFloat = Token.Metric.seamHeight
    var measuredNotchWidth: CGFloat = Token.Metric.syntheticNotchWidth
    var hasHardwareNotch = false

    @State private var keepShellMounted = false
    @State private var collapseUnmountTask: Task<Void, Never>?

    private var showsShell: Bool { model.isExpanded || keepShellMounted }

    var body: some View {
        VStack(spacing: 0) {
            if showsShell {
                shell
            }
            if let pane = model.bottomPane, model.isExpanded {
                Spacer(minLength: Token.Metric.shelfToBottomPane)
                    .frame(height: Token.Metric.shelfToBottomPane)
                BottomPaneSlab(
                    model: model,
                    pane: pane,
                    shelf: preferences.shelf,
                    preferences: preferences
                )
                    .padding(.horizontal, preferences.glass.paddingHorizontal)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: model.isExpanded) { _, isExpanded in
            collapseUnmountTask?.cancel()
            collapseUnmountTask = nil
            if isExpanded {
                keepShellMounted = true
                if PerfProbe.shared.isEnabled {
                    // A turn later: the expanded frame is committed to the render server only when this run-loop turn ends.
                    DispatchQueue.main.async { PerfProbe.shared.end("panel.toFirstFrame") }
                }
            } else {
                // Keep mounted through the collapse spring, then tear down `.glassEffect` & shelf surfaces while idle.
                collapseUnmountTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(420))
                    guard !Task.isCancelled, !model.isExpanded else { return }
                    keepShellMounted = false
                }
            }
        }
        .environment(\.keyboardOwner, keyboard)
    }

    private var panelHeight: CGFloat {
        preferences.shellHeight
    }

    private var shell: some View {
        let glass = preferences.glass
        return content
            .frame(height: panelHeight, alignment: .top)
            .frame(height: model.isExpanded ? panelHeight : 0, alignment: .top)
            .background(alignment: .top) {
                Token.Palette.notchVoid
                    .frame(height: glass.seamHeight(measured: measuredSeamHeight))
            }
            .background {
                shellShape(glass).fill(glass.scrim)
            }
            .glassEffect(glass.glass, in: shellShape(glass))
            .overlay {
                shellShape(glass, isClosed: false)
                    .stroke(glass.rim, lineWidth: 1)
                    .mask(glass.rimMask)
            }
            .clipShape(shellShape(glass))
    }

    private func shellShape(_ glass: GlassSettings, isClosed: Bool = true) -> NotchShape {
        NotchShape(
            flare: model.isExpanded ? CGFloat(glass.flare) : 0,
            bottomRadius: CGFloat(glass.cornerRadius),
            isClosed: isClosed
        )
    }

    private var content: some View {
        VStack(spacing: 0) {
            NotchToolbar(model: model, notchWidth: measuredNotchWidth, hasHardwareNotch: hasHardwareNotch)
                .frame(height: Token.Metric.toolbarHeight)

            Spacer(minLength: preferences.glass.toolbarToShelf)
                .frame(height: preferences.glass.toolbarToShelf)

            ClipShelf(model: model, shelf: preferences.shelf)
                .frame(height: preferences.shelf.rowHeight)

            if preferences.isDebugPanelEnabled {
                Spacer(minLength: Token.Metric.shelfToDebug)
                    .frame(height: Token.Metric.shelfToDebug)
                DebugPanel()
            }
        }
        .padding(.top, preferences.glass.paddingTop)
        .padding(.horizontal, preferences.glass.paddingHorizontal)
        .padding(.bottom, preferences.glass.paddingBottom)
        .opacity(model.isExpanded ? 1 : 0)
        .animation(
            Motion.contentFade.delay(model.isExpanded ? Motion.contentLeadIn : 0),
            value: model.isExpanded
        )
    }
}
