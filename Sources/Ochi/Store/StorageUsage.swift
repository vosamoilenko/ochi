import Foundation

struct StorageUsage: Equatable, Sendable {
    var database: Int64
    var thumbnails: Int64
    var blobs: Int64
    var capture: Int64 = 0
    /// The search model and the vectors made with it.
    var search: Int64 = 0

    var total: Int64 { database + blobs + thumbnails + capture + search }

    static let captureFolder = "Capture"

    static let zero = StorageUsage(database: 0, thumbnails: 0, blobs: 0)

    static func current() async -> StorageUsage {
        guard let root = try? ClipStore.supportDirectory() else { return .zero }
        return await Task.detached(priority: .utility) { measure(root: root) }.value
    }

    static func measure(root: URL, fileManager: FileManager = .default) -> StorageUsage {
        StorageUsage(
            database: size(ofRemainderUnder: root, fileManager: fileManager),
            thumbnails: size(ofTreeAt: root.appending(path: "thumbs"), fileManager: fileManager),
            blobs: size(ofTreeAt: root.appending(path: "blobs"), fileManager: fileManager),
            capture: size(ofTreeAt: root.appending(path: captureFolder), fileManager: fileManager),
            search: size(ofTreeAt: root.appending(path: SearchModel.folderName), fileManager: fileManager)
                + allocatedSize(of: root.appending(path: SearchIndex.fileName))
        )
    }

    static let vaultRowLabel = "Vaulted secrets"

    static let vaultRowDetail =
        "Held in the Keychain by macOS, encrypted at rest, and not counted above."

    static func formatted(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    // MARK: - Private

    /// Allocated size, not logical: the figure has to match what the disk lost and what the Finder reports.
    private static func allocatedSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize
        return Int64(bytes ?? 0)
    }

    private static func size(ofRemainderUnder root: URL, fileManager: FileManager) -> Int64 {
        let ownBuckets: Set<String> = [
            "blobs", "thumbs", captureFolder, SearchModel.folderName, SearchIndex.fileName,
        ]
        let contents = (try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return contents.reduce(0) { running, url in
            guard !ownBuckets.contains(url.lastPathComponent) else { return running }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return running + (isDirectory
                ? size(ofTreeAt: url, fileManager: fileManager)
                : allocatedSize(of: url))
        }
    }

    private static func size(ofTreeAt directory: URL, fileManager: FileManager) -> Int64 {
        guard let walker = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker { total += allocatedSize(of: url) }
        return total
    }
}
