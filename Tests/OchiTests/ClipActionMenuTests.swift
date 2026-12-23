import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Ochi

@MainActor
@Suite("Clip actions menu and video editing")
struct ClipActionMenuTests {
    private func videoClip(at url: URL) -> Clip {
        Clip(
            id: UUID(),
            kind: .file,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.ochi.app",
            blobFilename: "thumb.png",
            fileName: url.lastPathComponent,
            filePaths: [url.path],
            byteSize: 1024
        )
    }

    private func imageClip() -> Clip {
        Clip(
            id: UUID(),
            kind: .image,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.ochi.app",
            blobFilename: "shot.png",
            imageText: "Hello"
        )
    }

    private func textClip() -> Clip {
        Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.apple.Notes",
            text: "Hello world"
        )
    }

    @Test func tabOrBeginEditingOnAVideoClipOpensTheVideoEditor() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "Capture.mp4")
        try Data([0x00]).write(to: url)

        let clip = videoClip(at: url)
        let model = AppModel(clips: [clip])
        model.send(.hotkey)
        var editedURL: URL?
        model.editVideoClip = { editedURL = $0 }

        model.beginEditing()

        #expect(editedURL == url)
        #expect(!model.state.isExpanded)
    }

    @Test func videoClipMenuOffersCopyTrimAndCaptureActions() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "Capture.mp4")
        try Data([0x00]).write(to: url)

        let clip = videoClip(at: url)
        let model = AppModel(clips: [clip], startExpanded: true)
        let menu = ClipActionMenu.build(for: clip, model: model, anchorView: nil)
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)

        #expect(titles.contains("Copy"))
        #expect(titles.contains("Trim…"))
        #expect(titles.contains("Copy Path"))
        #expect(titles.contains("Reveal in Finder"))
        #expect(titles.contains("Save As…"))
        #expect(titles.contains("Fit Under…"))
        #expect(titles.contains("Share…"))
        #expect(titles.contains("Favorite"))
        #expect(titles.contains("Delete"))
    }

    @Test func imageClipMenuOffersCopyAnnotateAndImageActions() {
        let clip = imageClip()
        let model = AppModel(clips: [clip], startExpanded: true)
        let menu = ClipActionMenu.build(for: clip, model: model, anchorView: nil)
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)

        #expect(titles.contains("Copy"))
        #expect(titles.contains("Annotate"))
        #expect(titles.contains("Copy Text"))
        #expect(titles.contains("Save As…"))
        #expect(titles.contains("Pin Above Windows"))
        #expect(titles.contains("Share…"))
        #expect(!titles.contains("Trim…"))
    }

    @Test func textClipMenuOffersCopyAndEditActions() {
        let clip = textClip()
        let model = AppModel(clips: [clip], startExpanded: true)
        let menu = ClipActionMenu.build(for: clip, model: model, anchorView: nil)
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)

        #expect(titles.contains("Copy"))
        #expect(titles.contains("Edit"))
        #expect(titles.contains("Open in Editor"))
        #expect(!titles.contains("Trim…"))
        #expect(!titles.contains("Annotate"))
    }

    @Test func clickingTheMoreButtonDoesNotPropagateToPasteTheClip() async throws {
        let clip = textClip()
        let model = AppModel(clips: [clip], startExpanded: true)
        model.modifierFlags = { [] }
        let pasteboard = NSPasteboard(name: .init("ClipActionMenuTests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        model.attach(paste: PasteService(
            blobs: nil,
            pasteboard: pasteboard,
            autoPasteEnabled: { false },
            markOwnWrite: { _ in }
        ))

        let shelf = ShelfSettings()
        let window = NSWindow(
            contentRect: NSRect(x: -4_000, y: -4_000, width: 300, height: 240),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 240))
        let hosting = NSHostingView(rootView: ClipTile(clip: clip, shelf: shelf, model: model))
        hosting.frame = container.bounds
        container.addSubview(hosting)

        var openedMenuTitles: [String] = []
        let more = ClipMoreButtonView(frame: NSRect(x: 200, y: 180, width: 22, height: 22))
        more.clip = clip
        more.model = model
        more.presentMenu = { menu, _ in
            openedMenuTitles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        }
        container.addSubview(more)
        window.contentView = container
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        let before = pasteboard.changeCount
        let point = NSPoint(x: 211, y: 191)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            ) {
                window.sendEvent(event)
            }
        }
        try await Task.sleep(for: .milliseconds(80))
        #expect(openedMenuTitles.contains("Copy"))
        #expect(pasteboard.changeCount == before)
        #expect(!model.isClipMenuOpen)
    }
}
