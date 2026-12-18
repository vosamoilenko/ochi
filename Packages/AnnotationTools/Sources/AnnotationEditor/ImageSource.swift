import AppKit
import CoreGraphics
import UniformTypeIdentifiers

/// Getting a picture in: off the pasteboard, or out of a drop.
///
/// Both roads end at `Data`, never at an `NSImage` crossing a task boundary — a bitmap is not
/// `Sendable`, and the one place allowed to build one is the main actor that will draw it.
enum ImageSource {
    /// What a drop is willing to accept.
    static let dropTypes: [UTType] = [.image, .fileURL]

    /// ⌘V. An image on the pasteboard, or a file that holds one.
    @MainActor
    static func fromPasteboard(_ board: NSPasteboard = .general) -> NSImage? {
        if let image = board.readObjects(forClasses: [NSImage.self])?.first as? NSImage {
            return image
        }
        let urls = board.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        return urls.lazy.compactMap(NSImage.init(contentsOf:)).first
    }

    /// The first of the dropped things that turns out to be a picture.
    ///
    /// Main-actor isolated because the drop handler hands the providers over from the main actor,
    /// and `NSItemProvider` is not `Sendable`: an unisolated async function would take them off it.
    @MainActor
    static func data(from providers: [NSItemProvider]) async -> Data? {
        for provider in providers {
            if let data = await self.data(from: provider) { return data }
        }
        return nil
    }

    @MainActor
    private static func data(from provider: NSItemProvider) async -> Data? {
        for type in [UTType.png, .jpeg, .tiff, .heic, .gif, .image]
        where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            if let data = await bytes(of: provider, as: type) { return data }
        }
        // A drop from the Finder is a file reference, not the bytes: read them ourselves.
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
              let raw = await bytes(of: provider, as: .fileURL),
              let url = URL(dataRepresentation: raw, relativeTo: nil)
        else { return nil }
        return try? Data(contentsOf: url)
    }

    /// The callback API, awaited. `Data` is the only thing that crosses back, which is what keeps a
    /// bitmap on the actor that will draw it.
    @MainActor
    private static func bytes(of provider: NSItemProvider, as type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(for: type) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}
