import AnnotationTools
import AnnotationUI
import AppKit
import SwiftUI

/// The editor surface: one compact docked top bar above an unobstructed canvas.
///
/// Nothing floats permanently over the picture, so the entire image stays visible even in a short
/// 240pt host pane, and wheel/pinch events over the top bar naturally stay outside `viewportFrame`.
struct AnnotateWorkspace: View {
    @Bindable var model: CanvasModel

    @State private var monitor: Any?
    @State private var viewportFrame: CGRect = .zero
    @State private var isDropTargeted = false

    var body: some View {
        surface
            .overlay {
                RoundedRectangle(cornerRadius: Token.Metric.controlRadius, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .opacity(isDropTargeted ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .animation(Motion.contentFade, value: isDropTargeted)
            .onAppear(perform: startMonitor)
            .onDisappear(perform: stopMonitor)
    }

    @ViewBuilder
    private var surface: some View {
        if case .overlay(let toolbarTop) = model.profile.surface {
            ZStack(alignment: .top) {
                viewport
                if !model.isChromeHidden {
                    EditorToolbar(model: model)
                        .fixedSize(horizontal: true, vertical: false)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 3)
                        .overlayPreferenceValue(ToolTipPreference.self) { tip in
                            if let tip {
                                GeometryReader { proxy in
                                    let button = proxy[tip.bounds]
                                    ToolTipBubble(name: tip.name, key: tip.key)
                                        .position(x: button.midX, y: proxy.size.height + 20)
                                }
                                .allowsHitTesting(false)
                            }
                        }
                        .padding(.top, toolbarTop)
                }
            }
        } else {
            VStack(spacing: 0) {
                if !model.isChromeHidden {
                    EditorToolbar(model: model)
                }
                viewport
            }
            .clipShape(RoundedRectangle(cornerRadius: Token.Metric.controlRadius, style: .continuous))
        }
    }

    private var viewport: some View {
        GeometryReader { proxy in
            ZStack {
                if model.isOverlay {
                    CanvasView(model: model)
                } else {
                    Token.Palette.slateSink
                    Checkerboard()
                    Color.clear
                        .overlay {
                            CanvasView(model: model)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .shadow(color: .black.opacity(0.45), radius: 14, y: 4)
                                .offset(x: model.viewport.pan.width, y: model.viewport.pan.height)
                        }
                        .clipped()
                }
                transformReadout
                modePill
            }
            .onContinuousHover { phase in
                guard case .active(let location) = phase else { return }
                model.movePointer(
                    to: model.artboardPoint(location),
                    modifiers: ToolModifiers(NSEvent.modifierFlags)
                )
            }
            .onDrop(of: ImageSource.dropTypes, isTargeted: $isDropTargeted) { providers, location in
                let point = model.artboardPoint(location)
                Task {
                    guard let data = await ImageSource.data(from: providers),
                          let image = NSImage(data: data) else {
                        await MainActor.run { model.status = "That drop held no picture" }
                        return
                    }
                    await MainActor.run { model.insertImage(image, at: point) }
                }
                return true
            }
            .onAppear {
                viewportFrame = proxy.frame(in: .global)
                model.setViewportSize(proxy.size)
            }
            .onChange(of: proxy.size) { _, size in model.setViewportSize(size) }
            .onChange(of: proxy.frame(in: .global)) { _, frame in viewportFrame = frame }
        }
        .clipped()
        .contentShape(Rectangle())
    }

    // MARK: - Live Mode Overlays

    @ViewBuilder
    private var transformReadout: some View {
        if let running = model.modalTransform, let pointer = model.pointer {
            let location = model.viewport.screenPoint(
                pointer, canvas: model.canvasSize, in: model.viewportSize
            )
            Text(running.readout)
                .font(Token.Typo.meta)
                .foregroundStyle(Token.Palette.boneWhite)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Token.Palette.graphiteRise.opacity(0.94), in: RoundedRectangle(cornerRadius: 5))
                .fixedSize()
                .position(x: location.x + 18, y: location.y + 22)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var modePill: some View {
        if let hint = model.perspectiveHint, model.modalTransform == nil, !model.isChromeHidden {
            HStack(spacing: 8) {
                Image(systemName: "perspective")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Token.Palette.annotateAccent)
                Text(hint)
                    .font(Token.Typo.meta)
                    .foregroundStyle(Token.Palette.boneWhite)
                if model.openPerspective != nil {
                    pillAction("Finish") { model.finishPerspective() }
                }
                if model.drawingPlane != nil {
                    pillAction("Draw flat") { model.leaveActivePlane() }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Token.Palette.graphiteRise.opacity(0.94), in: Capsule())
            .overlay(Capsule().strokeBorder(Token.Palette.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 10)
        }
    }

    private func pillAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(Token.Typo.meta)
            .foregroundStyle(Token.Palette.boneWhite)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Token.Palette.annotateAccent, in: Capsule())
    }

    // MARK: - Wheel, Pinch & Space Pan

    private func startMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .magnify, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .flagsChanged]
        ) { event in
            handle(event) ? nil : event
        }
    }

    private func stopMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    @MainActor
    private func handle(_ event: NSEvent) -> Bool {
        if event.type == .keyDown || event.type == .keyUp {
            guard event.keyCode == 49, !model.isOverlay, model.editingTextID == nil,
                  !(event.window?.firstResponder is NSText) else { return false }
            let held = event.type == .keyDown
            guard held != model.isSpacePanning else { return true }
            model.isSpacePanning = held
            if held { NSCursor.openHand.push() } else { NSCursor.pop() }
            return true
        }

        switch event.type {
        case .flagsChanged:
            model.setTransformModifiers(ToolModifiers(event.modifierFlags))
            return false
        case .leftMouseDown, .rightMouseDown:
            return endTransform(with: event)
        default:
            break
        }

        guard let point = viewportLocation(of: event) else { return false }

        switch event.type {
        case .magnify:
            model.zoom(by: 1 + event.magnification, around: point)
            return true
        case .scrollWheel where model.isOverlay:
            // An overlay has nowhere to pan to, so the wheel sets the weight. The glide after a
            // trackpad flick is dropped, or the weight keeps running once the fingers have left.
            guard event.momentumPhase.isEmpty else { return true }
            let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 5
            guard step != 0 else { return true }
            model.brushPointer = CGPoint(x: point.x / model.viewport.zoom, y: point.y / model.viewport.zoom)
            return model.resizeBrush { $0 * exp(step * 0.01) }
        case .scrollWheel:
            if event.modifierFlags.contains(.command) {
                let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 3
                guard step != 0 else { return true }
                model.zoom(by: exp(step * 0.01), around: point)
                return true
            }
            let dx = event.modifierFlags.contains(.shift) ? event.scrollingDeltaY : event.scrollingDeltaX
            let dy = event.modifierFlags.contains(.shift) ? 0 : event.scrollingDeltaY
            guard dx != 0 || dy != 0 else { return false }
            model.pan(by: CGSize(width: dx, height: dy))
            return true
        default:
            return false
        }
    }

    private func endTransform(with event: NSEvent) -> Bool {
        guard model.modalTransform != nil, let point = windowPoint(of: event),
              viewportFrame.contains(point) else { return false }
        if event.type == .rightMouseDown || event.modifierFlags.contains(.control) {
            model.cancelTransform()
            return true
        }
        model.confirmTransform()
        return true
    }

    private func viewportLocation(of event: NSEvent) -> CGPoint? {
        guard let flipped = windowPoint(of: event), viewportFrame.contains(flipped) else { return nil }
        return CGPoint(x: flipped.x - viewportFrame.minX, y: flipped.y - viewportFrame.minY)
    }

    private func windowPoint(of event: NSEvent) -> CGPoint? {
        guard let content = event.window?.contentView else { return nil }
        return CGPoint(x: event.locationInWindow.x, y: content.bounds.height - event.locationInWindow.y)
    }
}
