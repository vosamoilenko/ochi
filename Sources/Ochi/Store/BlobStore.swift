import Foundation

actor BlobStore {
    static let thumbnailMaxPixel = 400

    private let blobs: URL
    private let thumbs: URL
    private let fileManager = FileManager.default

    init(root: URL) throws {
        blobs = root.appending(path: "blobs", directoryHint: .isDirectory)
        thumbs = root.appending(path: "thumbs", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: blobs, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: thumbs, withIntermediateDirectories: true)
    }

    func store(imageData: Data, type: String) throws -> String {
        let name = "\(UUID().uuidString).\(Self.fileExtension(for: type))"
        try imageData.write(to: blobURL(name), options: .atomic)
        if let thumbnail = Thumbnailer.png(from: imageData, maxPixel: Self.thumbnailMaxPixel) {
            try? thumbnail.write(to: thumbnailURL(name), options: .atomic)
        }
        return name
    }

    /// For a clip whose original lives outside the store: only `thumbs/` gets a file.
    func store(thumbnail png: Data) throws -> String {
        let name = "\(UUID().uuidString).png"
        try png.write(to: thumbnailURL(name), options: .atomic)
        return name
    }

    func blobData(_ name: String) -> Data? {
        try? Data(contentsOf: blobURL(name))
    }

    func thumbnailData(_ name: String) -> Data? {
        (try? Data(contentsOf: thumbnailURL(name))) ?? blobData(name)
    }

    @discardableResult
    func collectGarbage(keeping live: Set<String>) -> Int {
        var removed = 0
        for directory in [blobs, thumbs] {
            let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names where !live.contains(name) {
                try? fileManager.removeItem(at: directory.appending(path: name))
                removed += 1
            }
        }
        return removed
    }

    // MARK: - Private

    func blobURL(_ name: String) -> URL { blobs.appending(path: name) }

    /// Thumbnails reuse the blob's name so GC compares one name set against both directories; `thumbs/x.tiff` holds PNG bytes and readers sniff content.
    private func thumbnailURL(_ name: String) -> URL { thumbs.appending(path: name) }

    private static func fileExtension(for type: String) -> String {
        ClipFile.fileExtension(forPasteboardType: type)
    }
}
