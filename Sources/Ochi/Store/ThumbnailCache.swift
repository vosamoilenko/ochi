import AppKit
import ImageIO
import Observation

@MainActor
@Observable
final class ThumbnailCache {
    private let blobs: BlobStore?
    private var images: [String: NSImage] = [:]
    private var failed: Set<String> = []

    init(blobs: BlobStore?) {
        self.blobs = blobs
    }

    private var annotated: [String: NSImage] = [:]

    /// A counter, not a flag: views keep the decoded image in `@State` keyed on the blob filename, which annotation never changes,
    /// so each replacement needs a distinct `task(id:)` to re-run their load.
    private var annotatedRevisions: [String: Int] = [:]

    func annotatedRevision(_ name: String?) -> Int {
        name.flatMap { annotatedRevisions[$0] } ?? 0
    }

    func setAnnotated(_ data: Data?, for name: String) {
        guard let data else {
            // Bump only when a render was dropped, or every view keyed on this blob invalidates.
            guard annotated[name] != nil else { return }
            annotated[name] = nil
            annotatedRevisions[name, default: 0] += 1
            return
        }
        guard let image = Self.thumbnail(from: data) else { return }
        annotated[name] = image
        annotatedRevisions[name, default: 0] += 1
    }

    private static func thumbnail(from data: Data) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: BlobStore.thumbnailMaxPixel
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    func cached(_ name: String) -> NSImage? { annotated[name] ?? images[name] }

    func aspect(_ name: String) -> CGFloat? {
        guard let size = images[name]?.size, size.height > 0, size.width > 0 else { return nil }
        return size.width / size.height
    }

    // MARK: Lifecycle

    /// `liveBlobFilenames` must include link banner and favicon names: both are drawn from this cache.
    func prune(keeping liveBlobFilenames: Set<String>) {
        images = images.filter { liveBlobFilenames.contains($0.key) }
        failed = failed.filter(liveBlobFilenames.contains)
        annotated = annotated.filter { liveBlobFilenames.contains($0.key) }
        annotatedRevisions = annotatedRevisions.filter { liveBlobFilenames.contains($0.key) }
    }

    func removeAll() {
        images = [:]
        failed = []
        annotated = [:]
        annotatedRevisions = [:]
    }

    func load(_ name: String) async -> NSImage? {
        if let hit = annotated[name] ?? images[name] { return hit }
        guard !failed.contains(name), let blobs else { return nil }

        guard let data = await blobs.thumbnailData(name), let image = NSImage(data: data) else {
            failed.insert(name)
            return nil
        }
        images[name] = image
        return image
    }
}

@MainActor
enum FileTypeIcon {
    private static var cache: [String: NSImage] = [:]

    static func icon(for url: URL?) -> NSImage? {
        guard let url else { return nil }
        let key = url.pathExtension.lowercased()
        if let hit = cache[key] { return hit }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        // macOS returns a generic icon for a path that does not exist, which would poison the extension-keyed cache.
        guard FileManager.default.fileExists(atPath: url.path) else { return icon }
        cache[key] = icon
        return icon
    }
}
