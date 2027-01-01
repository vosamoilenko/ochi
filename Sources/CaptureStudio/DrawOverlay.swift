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
    let ground: NSView
    var frozen: CGImage?
    var spaceObserver: (any NSObjectProtocol)?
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
        let ground = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        ground.wantsLayer = true
        ground.layer?.contentsGravity = .resize
        let editor = NSHostingView(
            rootView: AnnotationEditorView(model: model, showsStatusBar: false).ignoresSafeArea())
        editor.frame = ground.bounds
        editor.autoresizingMask = [.width, .height]
        ground.addSubview(editor)
        panel.contentView = ground
        panel.setFrame(screen.frame, display: true)
        panel.makeKeyAndOrderFront(nil)
        draw = DrawOverlay(panel: panel, screen: screen, ground: ground)
        freeze(panel)
    }

    /// Holds the screen still under the marks: an app below that keeps moving, such as a game whose
    /// camera glides, would otherwise slide away from them. The overlay is already up by then, so a
    /// stroke never waits for the picture, and without the picture it works over the live screen.
    private func freeze(_ panel: DrawPanel) {
        guard CGPreflightScreenCaptureAccess(), let screen = draw?.screen else { return }
        // The panel is on every space, so on another one the picture would hide what is there.
        draw?.spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.thaw() }
        }
        let overlay = CGWindowID(panel.windowNumber)
        // Kept out of a recording, so kept out of the picture the recording is about to see.
        let hidden = recorder.isRecording ? Exclusion.windowIDs.union([overlay]) : [overlay]
        Task {
            // Windows above the overlay still show live, so in the picture they would be doubled.
            guard let shot = try? await Self.picture(of: screen, size: Self.pixels(of: screen), hiding: {
                hidden.contains($0.windowID) || $0.windowLayer > NSWindow.Level.statusBar.rawValue
            }), let draw, draw.panel === panel, draw.spaceObserver != nil else { return }
            self.draw?.frozen = shot
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            draw.ground.layer?.contents = shot
            CATransaction.commit()
        }
    }

    private func thaw() {
        if let observer = draw?.spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        draw?.spaceObserver = nil
        draw?.frozen = nil
        draw?.ground.layer?.contents = nil
    }

    func closeDraw() {
        guard let draw else { return }
        thaw()
        self.draw = nil
        draw.panel.onEscape = {}
        draw.panel.orderOut(nil)
        draw.panel.contentView = nil
        draw.panel.close()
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
                let size = Preset.current.fit(Self.pixels(of: screen), even: true)
                let shot: CGImage
                if let frozen = draw.frozen {
                    shot = frozen
                } else {
                    let hidden = Exclusion.windowIDs.union([overlay])
                    shot = try await Self.picture(of: screen, size: size) { hidden.contains($0.windowID) }
                }
                closeDraw()
                recorder.publish(try Self.flatten(drawing, onto: shot, size: size), screen: screen)
            } catch { toast("Screenshot failed: \(error.localizedDescription)") }
        }
    }

    private static func pixels(of screen: NSScreen) -> CGSize {
        let scale = screen.backingScaleFactor
        return CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale)
    }

    private static func picture(
        of screen: NSScreen, size: CGSize, hiding isHidden: (SCWindow) -> Bool
    ) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let displayID = Region(screen: screen, rect: .zero).displayID
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CocoaError(.fileReadUnknown)
        }
        let config = SCStreamConfiguration()
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.showsCursor = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: content.windows.filter(isHidden)),
            configuration: config)
    }

    private static func flatten(_ drawing: Data, onto shot: CGImage, size: CGSize) throws -> CGImage {
        let bounds = CGRect(x: 0, y: 0, width: Int(size.width), height: Int(size.height))
        guard let source = CGImageSourceCreateWithData(drawing as CFData, nil),
            let marks = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileReadCorruptFile) }
        context.interpolationQuality = .high
        context.draw(shot, in: bounds)
        context.draw(marks, in: bounds)
        guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return image
    }
}
