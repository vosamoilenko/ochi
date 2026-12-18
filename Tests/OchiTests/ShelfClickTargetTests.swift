import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Ochi

/// Drives the real `ClipShelf` in a window with synthetic mouse events, so SwiftUI's own
/// hit-testing runs.
@MainActor
@Suite(.serialized) struct ShelfClickTargetTests {
    private static let colors: [NSColor] = [.systemRed, .systemGreen, .systemBlue, .systemYellow]

    @Test func everyPositionPastesTheClickedImage() async throws {
        let host = try await Host()
        defer { host.window.orderOut(nil) }
        for trial in 0..<20 {
            for position in 0..<Self.colors.count {
                try await host.settle()
                let expected = host.model.visibleClips[position].id
                let pasted = try await host.click(position)
                #expect(
                    pasted == host.colorIndex[expected],
                    "trial \(trial), position \(position)"
                )
            }
        }
    }

    // MARK: Fixture

    @MainActor private final class Host {
        let model: AppModel
        let shelf = ShelfSettings()
        let window: NSWindow
        let pasteboard = NSPasteboard(name: .init("ShelfClickTargetTests.\(UUID().uuidString)"))
        let colorIndex: [UUID: Int]

        init() async throws {
            let root = FileManager.default.temporaryDirectory
                .appending(path: "ShelfClickTargetTests-\(UUID().uuidString)")
            let blobs = try BlobStore(root: root)
            var clips: [Clip] = []
            var colorIndex: [UUID: Int] = [:]
            for (index, color) in ShelfClickTargetTests.colors.enumerated() {
                let clip = Clip(
                    id: UUID(),
                    kind: .image,
                    createdAt: Date(timeIntervalSince1970: 1_000 - Double(index)),
                    isFavorite: false,
                    sourceBundleID: "com.apple.Preview",
                    blobFilename: try await blobs.store(
                        imageData: ShelfClickTargetTests.wide(color), type: "public.png"
                    )
                )
                clips.append(clip)
                colorIndex[clip.id] = index
            }
            self.colorIndex = colorIndex
            // Pinned, so the panel does not collapse after each paste.
            model = AppModel(clips: clips, blobs: blobs, startExpanded: true)
            model.modifierFlags = { [] }
            pasteboard.clearContents()
            // Auto-paste off, so `.auto` stops at the pasteboard and never posts ⌘V into the
            // frontmost app.
            model.attach(paste: PasteService(
                blobs: blobs,
                pasteboard: pasteboard,
                autoPasteEnabled: { false },
                markOwnWrite: { _ in }
            ))
            // Every card has to be on screen, or the lazy row never builds the last ones.
            let width = shelf.leadingPadding + shelf.trailingPadding
                + CGFloat(clips.count) * (Self.pitch(shelf) + shelf.cardGap)
            window = NSWindow(
                contentRect: NSRect(x: -4_000, y: -4_000, width: width, height: 240),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.contentView = NSHostingView(rootView: ClipShelf(model: model, shelf: shelf))
            window.orderFrontRegardless()
            // Thumbnails load in each card's `.task`.
            try await Task.sleep(for: .milliseconds(600))
        }

        private static func pitch(_ shelf: ShelfSettings) -> CGFloat {
            shelf.cardWidth + 2 * shelf.frameInset
        }

        /// Waits out the previous paste's 220 ms flash and the row reordering; a click during
        /// either lands on a moving card.
        func settle() async throws {
            try await poll { self.model.flashingClipIDs.isEmpty }
            try await Task.sleep(for: .milliseconds(300))
        }

        func click(_ position: Int) async throws -> Int? {
            let pitch = Self.pitch(shelf)
            let x = shelf.leadingPadding + CGFloat(position) * (pitch + shelf.cardGap) + pitch / 2
            let point = NSPoint(x: x, y: window.frame.height / 2)
            let before = pasteboard.changeCount
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: type,
                    location: point,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )
                if let event { window.sendEvent(event) }
            }
            try await poll { self.pasteboard.changeCount != before }
            return pastedColor()
        }

        private func pastedColor() -> Int? {
            guard let image = NSImage(pasteboard: pasteboard),
                  let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let pixel = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?
                      .usingColorSpace(.deviceRGB)
            else { return nil }
            return ShelfClickTargetTests.colors.indices.min { a, b in
                distance(pixel, ShelfClickTargetTests.colors[a])
                    < distance(pixel, ShelfClickTargetTests.colors[b])
            }
        }

        private func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
            guard let b = b.usingColorSpace(.deviceRGB) else { return .infinity }
            return pow(a.redComponent - b.redComponent, 2)
                + pow(a.greenComponent - b.greenComponent, 2)
                + pow(a.blueComponent - b.blueComponent, 2)
        }

        private func poll(_ done: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(2)
            while !done(), Date() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    private static func wide(_ color: NSColor) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 400,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: 1600, height: 400).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }
}
