import AppKit
import ImageIO
import Observation

@MainActor
@Observable
final class ThumbnailCache {
    static let defaultMaxEntries = 128
    static let defaultMaxBytes = 32 * 1_048_576
    static let defaultMaxAnnotatedEntries = 32
    static let defaultMaxAnnotatedBytes = 16 * 1_048_576

    private let blobs: BlobStore?
    private let maxEntries: Int
    private let maxBytes: Int
    private let maxAnnotatedEntries: Int
    private let maxAnnotatedBytes: Int

    private var images: [String: NSImage] = [:]
    @ObservationIgnored private var imageBytes: [String: Int] = [:]
    @ObservationIgnored private var totalImageBytes = 0
    @ObservationIgnored private var lruOrder: [String] = []
    @ObservationIgnored private var aspects: [String: CGFloat] = [:]
    private var failed: Set<String> = []

    convenience init(blobs: BlobStore?) {
        self.init(
            blobs: blobs,
            maxEntries: Self.defaultMaxEntries,
            maxBytes: Self.defaultMaxBytes,
            maxAnnotatedEntries: Self.defaultMaxAnnotatedEntries,
            maxAnnotatedBytes: Self.defaultMaxAnnotatedBytes
        )
    }

    init(
        blobs: BlobStore?,
        maxEntries: Int,
        maxBytes: Int = ThumbnailCache.defaultMaxBytes,
        maxAnnotatedEntries: Int = ThumbnailCache.defaultMaxAnnotatedEntries,
        maxAnnotatedBytes: Int = ThumbnailCache.defaultMaxAnnotatedBytes
    ) {
        self.blobs = blobs
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1, maxBytes)
        self.maxAnnotatedEntries = max(1, maxAnnotatedEntries)
        self.maxAnnotatedBytes = max(1, maxAnnotatedBytes)
    }

    var cachedCount: Int { images.count }
    var cachedByteCount: Int { totalImageBytes }
    var annotatedCount: Int { annotated.count }
    var annotatedByteCount: Int { totalAnnotatedBytes }

    private var annotated: [String: NSImage] = [:]
    @ObservationIgnored private var annotatedBytes: [String: Int] = [:]
    @ObservationIgnored private var totalAnnotatedBytes = 0
    @ObservationIgnored private var annotatedLRU: [String] = []
    /// Marked pictures whose render was dropped for space. Without this list the cache would answer for them
    /// with the unmarked picture, which is stored under the same name.
    @ObservationIgnored private var evictedAnnotated: Set<String> = []
    /// Renders a marked picture again after its thumbnail was evicted.
    @ObservationIgnored var annotatedSource: (@MainActor (String) async -> Data?)?

    /// A counter, not a flag: views keep the decoded image in `@State` keyed on the blob filename, which annotation never changes,
    /// so each replacement needs a distinct `task(id:)` to re-run their load.
    private var annotatedRevisions: [String: Int] = [:]

    func annotatedRevision(_ name: String?) -> Int {
        name.flatMap { annotatedRevisions[$0] } ?? 0
    }

    func setAnnotated(_ data: Data?, for name: String) {
        guard let data else {
            // Bump only when a render was dropped, or every view keyed on this blob invalidates.
            let wasEvicted = evictedAnnotated.remove(name) != nil
            guard wasEvicted || annotated[name] != nil else { return }
            removeAnnotatedEntry(name)
            annotatedRevisions[name, default: 0] += 1
            return
        }
        guard storeAnnotated(data, for: name) != nil else { return }
        annotatedRevisions[name, default: 0] += 1
    }

    private func storeAnnotated(_ data: Data, for name: String) -> NSImage? {
        guard let image = Self.thumbnail(from: data) else { return nil }
        evictedAnnotated.remove(name)
        if let oldBytes = annotatedBytes.removeValue(forKey: name) {
            totalAnnotatedBytes = max(0, totalAnnotatedBytes - oldBytes)
        }
        let cost = Self.estimatedBitmapBytes(of: image, fallback: data.count)
        annotated[name] = image
        annotatedBytes[name] = cost
        totalAnnotatedBytes += cost
        recordAspect(for: name, image: image)
        touchAnnotatedLRU(name)
        evictAnnotatedIfNeeded(protecting: name)
        return image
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

    func cached(_ name: String) -> NSImage? {
        if let hit = annotated[name] {
            touchAnnotatedLRU(name)
            return hit
        }
        guard !evictedAnnotated.contains(name), let hit = images[name] else { return nil }
        touchLRU(name)
        return hit
    }

    func aspect(_ name: String) -> CGFloat? {
        if let known = aspects[name] { return known }
        guard let size = images[name]?.size, size.height > 0, size.width > 0 else { return nil }
        let ratio = size.width / size.height
        aspects[name] = ratio
        return ratio
    }

    // MARK: Lifecycle

    /// `liveBlobFilenames` must include link banner and favicon names: both are drawn from this cache.
    func prune(keeping liveBlobFilenames: Set<String>) {
        images = images.filter { liveBlobFilenames.contains($0.key) }
        imageBytes = imageBytes.filter { liveBlobFilenames.contains($0.key) }
        totalImageBytes = imageBytes.values.reduce(0, +)
        lruOrder.removeAll { !liveBlobFilenames.contains($0) }
        aspects = aspects.filter { liveBlobFilenames.contains($0.key) }
        failed = failed.filter(liveBlobFilenames.contains)
        annotated = annotated.filter { liveBlobFilenames.contains($0.key) }
        annotatedBytes = annotatedBytes.filter { liveBlobFilenames.contains($0.key) }
        totalAnnotatedBytes = annotatedBytes.values.reduce(0, +)
        annotatedLRU.removeAll { !liveBlobFilenames.contains($0) }
        evictedAnnotated.formIntersection(liveBlobFilenames)
        annotatedRevisions = annotatedRevisions.filter { liveBlobFilenames.contains($0.key) }
    }

    func removeAll() {
        images = [:]
        imageBytes = [:]
        totalImageBytes = 0
        lruOrder = []
        aspects = [:]
        failed = []
        annotated = [:]
        annotatedBytes = [:]
        totalAnnotatedBytes = 0
        annotatedLRU = []
        evictedAnnotated = []
        annotatedRevisions = [:]
    }

    func load(_ name: String) async -> NSImage? {
        if let hit = cached(name) { return hit }
        if evictedAnnotated.contains(name) {
            let revision = annotatedRevision(name)
            let data = await annotatedSource?(name)
            // The markup was saved again, removed, or restored by another view meanwhile: this render is out of date.
            guard evictedAnnotated.contains(name), annotatedRevision(name) == revision else {
                return await load(name)
            }
            if let data, let image = storeAnnotated(data, for: name) { return image }
            evictedAnnotated.remove(name)
        }
        guard !failed.contains(name), let blobs else { return nil }

        guard let data = await blobs.thumbnailData(name), let image = NSImage(data: data) else {
            failed.insert(name)
            return nil
        }
        storeImage(image, for: name, fallbackBytes: data.count)
        return image
    }

    // MARK: Bounded LRU

    private func storeImage(_ image: NSImage, for name: String, fallbackBytes: Int) {
        if let oldBytes = imageBytes.removeValue(forKey: name) {
            totalImageBytes = max(0, totalImageBytes - oldBytes)
        }
        let cost = Self.estimatedBitmapBytes(of: image, fallback: fallbackBytes)
        images[name] = image
        imageBytes[name] = cost
        totalImageBytes += cost
        recordAspect(for: name, image: image)
        touchLRU(name)
        evictIfNeeded(protecting: name)
    }

    private func touchLRU(_ name: String) {
        if lruOrder.last == name { return }
        if let idx = lruOrder.firstIndex(of: name) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(name)
    }

    private func evictIfNeeded(protecting current: String) {
        while (images.count > maxEntries || totalImageBytes > maxBytes), lruOrder.count > 1 {
            let victim = lruOrder.removeFirst()
            if victim == current {
                lruOrder.append(victim)
                break
            }
            images.removeValue(forKey: victim)
            if let cost = imageBytes.removeValue(forKey: victim) {
                totalImageBytes = max(0, totalImageBytes - cost)
            }
        }
    }

    private func removeAnnotatedEntry(_ name: String) {
        annotated.removeValue(forKey: name)
        if let cost = annotatedBytes.removeValue(forKey: name) {
            totalAnnotatedBytes = max(0, totalAnnotatedBytes - cost)
        }
        if let idx = annotatedLRU.firstIndex(of: name) {
            annotatedLRU.remove(at: idx)
        }
    }

    private func touchAnnotatedLRU(_ name: String) {
        if annotatedLRU.last == name { return }
        if let idx = annotatedLRU.firstIndex(of: name) {
            annotatedLRU.remove(at: idx)
        }
        annotatedLRU.append(name)
    }

    private func evictAnnotatedIfNeeded(protecting current: String) {
        while (annotated.count > maxAnnotatedEntries || totalAnnotatedBytes > maxAnnotatedBytes),
              annotatedLRU.count > 1
        {
            let victim = annotatedLRU.removeFirst()
            if victim == current {
                annotatedLRU.append(victim)
                break
            }
            annotated.removeValue(forKey: victim)
            evictedAnnotated.insert(victim)
            if let cost = annotatedBytes.removeValue(forKey: victim) {
                totalAnnotatedBytes = max(0, totalAnnotatedBytes - cost)
            }
        }
    }

    private func recordAspect(for name: String, image: NSImage) {
        let size = image.size
        if size.height > 0, size.width > 0 {
            aspects[name] = size.width / size.height
        }
    }

    private static func estimatedBitmapBytes(of image: NSImage, fallback: Int) -> Int {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return rep.pixelsWide * rep.pixelsHigh * 4
        }
        let w = Int(image.size.width.rounded())
        let h = Int(image.size.height.rounded())
        return max(fallback, max(1, w) * max(1, h) * 4)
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
