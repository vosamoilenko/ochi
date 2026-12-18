import AnnotationCore
import AnnotationEditor
import AnnotationTools
import CaptureCore
import ScreenCaptureKit
import SwiftUI

// Not `StudioOwned`: marks drawn on the screen belong in recordings and screenshots taken while it is up.
final class DrawPanel: NSPanel {
    var onEscape: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape() } else { super.keyDown(with: event) }
    }
}

/// The overlay's weights and colours, kept between openings. It always opens on the pen.
struct DrawTools: ToolStateStore {
    func loadToolState() -> ToolState? {
        var state = UserDefaults.standard.data(forKey: CaptureKey.drawTools)
            .flatMap { try? JSONDecoder().decode(ToolState.self, from: $0) } ?? ToolState()
        state.arm(.pen)
        return state
    }

    func saveToolState(_ state: ToolState) {
        UserDefaults.standard.set(try? JSONEncoder().encode(state), forKey: CaptureKey.drawTools)
    }
}

@MainActor
struct DrawOverlay {
    let panel: DrawPanel
    let screen: NSScreen
}

@MainActor
extension CaptureStudio {
    public var drawGestureEnabled: Bool {
        defaults.object(forKey: CaptureKey.drawGesture) as? Bool ?? true
    }

    public var isDrawing: Bool { draw != nil }

    public func toggleDraw() {
        if draw != nil {
            closeDraw()
            return
        }
        guard let screen = activeScreen else { return }
        let scale = screen.backingScaleFactor
        let profile = HostProfile(
            tools: [.select, .pen, .marker, .arrow, .line, .rectangle, .ellipse, .path, .text, .badge, .eraser],
            selectionTint: .purple,
            canvasSize: CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale),
            surface: .overlay(toolbarTop: screen.frame.maxY - screen.visibleFrame.maxY + 8),
            // Without `.escape` the key skips the editor's tool and selection rungs and closes the overlay.
            commands: EditorCommand.everything.subtracting([
                .save, .open, .paste, .escape, .zoomIn, .zoomOut, .zoomActual, .zoomFit, .zoomSelection,
            ]),
            deliver: { [weak self] drawing in
                self?.shootDraw(drawing)
                return ""
            })
        let model = CanvasModel(profile: profile, toolStates: DrawTools())
        let panel = DrawPanel(
            contentRect: screen.frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
            defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Set explicitly: a borderless window otherwise passes clicks on clear pixels to the window below.
        panel.ignoresMouseEvents = false
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onEscape = { [weak self] in self?.closeDraw() }
        panel.contentView = NSHostingView(
            rootView: AnnotationEditorView(model: model, showsStatusBar: false).ignoresSafeArea())
        panel.setFrame(screen.frame, display: true)
        panel.makeKeyAndOrderFront(nil)
        draw = DrawOverlay(panel: panel, screen: screen)
    }

    func closeDraw() {
        guard let draw else { return }
        self.draw = nil
        draw.panel.orderOut(nil)
        draw.panel.contentView = nil
    }

    private func shootDraw(_ drawing: Data) {
        guard let draw else { return }
        guard access() else {
            closeDraw()
            return
        }
        let screen = draw.screen
        let overlay = CGWindowID(draw.panel.windowNumber)
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                let displayID = Region(screen: screen, rect: .zero).displayID
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw CocoaError(.fileReadUnknown)
                }
                let hidden = Exclusion.windowIDs.union([overlay])
                let scale = screen.backingScaleFactor
                let pixels = Preset.current.fit(
                    CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale), even: true)
                let config = SCStreamConfiguration()
                config.width = Int(pixels.width)
                config.height = Int(pixels.height)
                config.showsCursor = false
                config.captureResolution = .best
                let shot = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(
                        display: display, excludingWindows: content.windows.filter { hidden.contains($0.windowID) }),
                    configuration: config)
                closeDraw()
                recorder.publish(try Self.flatten(drawing, onto: shot), screen: screen)
            } catch { toast("Screenshot failed: \(error.localizedDescription)") }
        }
    }

    private static func flatten(_ drawing: Data, onto shot: CGImage) throws -> CGImage {
        let bounds = CGRect(x: 0, y: 0, width: shot.width, height: shot.height)
        guard let source = CGImageSourceCreateWithData(drawing as CFData, nil),
            let marks = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let context = CGContext(
                data: nil, width: shot.width, height: shot.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileReadCorruptFile) }
        context.draw(shot, in: bounds)
        context.draw(marks, in: bounds)
        guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return image
    }
}
