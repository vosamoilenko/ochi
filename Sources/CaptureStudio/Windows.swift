import AnnotationEditor
import AnnotationTools
import CaptureCore
import SwiftUI
import UniformTypeIdentifiers

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// The host is an `LSUIElement` app with no main menu, so AppKit routes no editing chords; views get the key first.
final class StudioWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        guard let selector = EditingChord.selector(for: event.charactersIgnoringModifiers, flags: flags) else {
            return false
        }
        return NSApp.sendAction(selector, to: nil, from: self)
    }
}

// An `NSAlert` window cannot be subclassed, so its accessory field routes the editing chords itself.
final class EditingField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if currentEditor() != nil,
            let selector = EditingChord.selector(for: event.charactersIgnoringModifiers, flags: flags),
            NSApp.sendAction(selector, to: nil, from: self)
        {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
extension CaptureStudio {
    func show<V: View>(_ title: String, _ size: CGSize, _ view: V, floating: Bool = false) {
        if let existing = windows[title] {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = StudioWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.setContentSize(size)
        window.center()
        if floating {
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.titlebarAppearsTransparent = true
        }
        window.delegate = self
        windows[title] = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows = windows.filter { $0.value !== window }
        pins.removeAll { $0 === window }
        window.contentView = nil
    }

    func panel<V: View>(_ view: V, size: CGSize) -> FloatingPanel {
        let p = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .popUpMenu
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: view)
        p.setContentSize(size)
        return p
    }

    func toast(_ message: String) {
        library.report(message)
        guard let screen = activeScreen else { return }
        toastPanel?.orderOut(nil)
        let view = Text(message).font(.system(size: 13, weight: .medium)).multilineTextAlignment(.center)
            .lineLimit(3).padding(.horizontal, 16).padding(.vertical, 10)
            .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 14))
        let p = panel(view, size: CGSize(width: 400, height: 74))
        p.ignoresMouseEvents = true
        p.setFrameOrigin(.init(x: screen.visibleFrame.midX - 200, y: screen.visibleFrame.minY + 30))
        p.orderFrontRegardless()
        toastPanel = p
        Task { [weak p] in
            try? await Task.sleep(for: .seconds(3))
            p?.orderOut(nil)
        }
    }

    func ready(_ item: RecentFile, screen: NSScreen? = nil, preview: Bool = true) {
        library.remember(item)
        guard preview, let screen = screen ?? activeScreen, !recorder.isRecording else { return }
        let p = panel(Corner(app: self, item: item), size: .init(width: 242, height: 152))
        let key = CaptureKey.corner(Region(screen: screen, rect: .zero).displayID)
        let location = defaults.string(forKey: key) ?? "Bottom left"
        let frame = screen.visibleFrame
        let x = location.contains("right") ? frame.maxX - 262 : frame.minX + 20
        let y = location.contains("Top") ? frame.maxY - 172 : frame.minY + 20
        let direction: CGFloat = location.contains("Top") ? -1 : 1
        let stack = tiles.filter { $0.1.screen == screen }
        for (index, tile) in stack.enumerated() {
            if index >= min(2, Int(frame.height / 164) - 1) {
                dismiss(tile.0)
                continue
            }
            tile.1.setFrameOrigin(.init(x: x, y: y + direction * 164 * CGFloat(index + 1)))
        }
        tiles.insert((item.id, p), at: 0)
        p.setFrameOrigin(.init(x: x, y: y))
        p.alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            p.animator().alphaValue = 1
        }
        hold(item.id, false)
    }

    func hold(_ id: UUID, _ holding: Bool) {
        timers.removeValue(forKey: id)?.cancel()
        let timeout = defaults.object(forKey: CaptureKey.timeout) as? Int ?? 8
        guard !holding, timeout > 0 else { return }
        timers[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
            self?.dismiss(id)
        }
    }

    func dismiss(_ id: UUID) {
        timers.removeValue(forKey: id)?.cancel()
        tiles.first { $0.0 == id }?.1.orderOut(nil)
        tiles.removeAll { $0.0 == id }
    }

    func pin(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else {
            toast("Image unavailable")
            return
        }
        let title = "Pin · " + url.lastPathComponent
        show(
            title, .init(width: 380, height: 300),
            Image(nsImage: image).resizable().scaledToFit().frame(minWidth: 100, minHeight: 80), floating: true)
        if let window = windows[title], !pins.contains(window) { pins.append(window) }
    }

    func togglePins() {
        let hide = pins.contains { $0.isVisible }
        for pin in pins { if hide { pin.orderOut(nil) } else { pin.orderFrontRegardless() } }
    }

    func share(_ url: URL) {
        guard let view = anchor() else { return }
        sharing = NSSharingServicePicker(items: [url])
        sharing?.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    func copy(_ item: RecentFile) {
        let pb = NSPasteboard.general
        if item.video {
            guard item.exists else {
                toast("File unavailable")
                return
            }
            pb.clearContents()
            pb.writeObjects([item.url as NSURL])
        } else {
            guard let image = NSImage(contentsOf: item.url) else {
                toast("Image unavailable")
                return
            }
            pb.clearContents()
            pb.writeObjects([image])
        }
        toast(item.video ? "File copied" : "Image copied")
    }

    func readText(from url: URL? = nil, image: CGImage? = nil, data: Data? = nil) {
        Task {
            do {
                let level: TextRecognizer.Level = defaults.bool(forKey: CaptureKey.accurateOCR) ? .accurate : .fast
                let text = try await Task.detached(priority: .userInitiated) {
                    if let image {
                        return try await TextRecognizer.text(in: image, level: level)
                    }
                    let bytes: Data
                    if let data {
                        bytes = data
                    } else if let url {
                        bytes = try Data(contentsOf: url)
                    } else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    return try await TextRecognizer.text(in: bytes, level: level)
                }.value
                guard !text.isEmpty else {
                    toast("No text found")
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                toast("Text copied")
            } catch { toast(error.localizedDescription) }
        }
    }

    func saveAs(_ item: RecentFile) {
        let save = NSSavePanel()
        save.nameFieldStringValue = item.url.lastPathComponent
        save.directoryURL = Folders.output
        NSApp.activate(ignoringOtherApps: true)
        guard save.runModal() == .OK, let url = save.url else { return }
        do {
            let dst = try Output.publish(item.url, to: url, tag: "saved", copy: !item.recovery)
            if item.recovery { library.entries.removeAll { $0.id == item.id } }
            ready(RecentFile(url: dst, description: Shrink.formatBytes(Shrink.fileSize(dst))))
        } catch { toast(error.localizedDescription) }
    }

    func restore(_ item: RecentFile) {
        guard let url = item.original, item.canRestore else {
            toast("The original is no longer available")
            return
        }
        saveAs(RecentFile(url: url, description: "Restored original"))
    }

    func edit(_ item: RecentFile) {
        if item.video {
            editVideo(item.url)
            return
        }
        guard let src = CGImageSourceCreateWithURL(item.url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else {
            toast("Image unavailable")
            return
        }
        let title = "Markup · " + item.url.lastPathComponent
        let sink = MarkupDestination()
        let profile = HostProfile(
            tools: [.select, .arrow, .pen, .marker, .text, .rectangle, .ellipse, .blur, .pixelate, .badge, .crop],
            selectionTint: .purple, canvasSize: .init(width: image.width, height: image.height),
            commands: EditorCommand.everything.subtracting([.save, .open]),
            freshStyle: { tool, size in
                var style = ToolStyle.preset(for: tool, canvasSize: size)
                if tool == .rectangle {
                    style.fill = Paint(color: .black)
                    style.hasStroke = false
                    style.opacity = 1
                }
                return style
            },
            deliver: { [weak self] data in
                guard let self else { return "" }
                let destination = sink.next
                sink.next = .copy
                switch destination {
                case .copy:
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setData(data, forType: .png)
                    self.toast("Edited image copied")
                case .text: self.readText(data: data)
                case .drag:
                    sink.flattened = data
                case .save:
                    let url = Folders.uniqueURL(
                        for: item.url.deletingLastPathComponent()
                            .appendingPathComponent(
                                "Edited • " + item.url.deletingPathExtension().lastPathComponent + ".png"))
                    try data.write(to: url, options: .withoutOverwriting)
                    Shrink.markProcessed(url, tag: "edited")
                    self.ready(RecentFile(url: url, description: Shrink.formatBytes(Int64(data.count))))
                    self.windows[title]?.close()
                }
                return "Done"
            })
        let model = CanvasModel(profile: profile)
        model.setBackdrop(image)
        show(title, .init(width: 940, height: 640), Markup(model: model, sink: sink))
    }
}

final class MarkupDestination {
    enum Target { case copy, text, save, drag }
    var flattened: Data?
    var next: Target = .copy
}

struct Markup: View {
    let model: CanvasModel
    let sink: MarkupDestination
    var body: some View {
        VStack(spacing: 0) {
            AnnotationEditorView(model: model)
            HStack {
                Button("Black rectangle", systemImage: "rectangle.fill") {
                    _ = model.handle(KeyStroke(key: "b"), isTyping: false)
                }.help("Draw a solid cover. Check opacity before sharing.")
                Spacer()
                Label("Drag PNG", systemImage: "square.and.arrow.up")
                    .onDrag {
                        sink.flattened = nil
                        sink.next = .drag
                        model.export()
                        sink.next = .copy
                        let provider = NSItemProvider()
                        guard let data = sink.flattened else { return provider }
                        sink.flattened = nil
                        provider.suggestedName = "Edited.png"
                        provider.registerFileRepresentation(
                            forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all
                        ) { completion in
                            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
                                UUID().uuidString + ".png")
                            do {
                                try data.write(to: temp, options: .withoutOverwriting)
                                completion(temp, false, nil)
                                try? FileManager.default.removeItem(at: temp)
                            } catch { completion(nil, false, error) }
                            return nil
                        }
                        return provider
                    }
                Button("Copy Text") {
                    sink.next = .text
                    model.export()
                }
                Button("Copy Image") {
                    sink.next = .copy
                    model.export()
                }
                Button("Save Copy") {
                    sink.next = .save
                    model.export()
                }
                .keyboardShortcut("s").buttonStyle(.borderedProminent)
            }.padding(12)
        }.frame(minWidth: 750, minHeight: 420)
    }
}
