import AnnotationCore
import Foundation

enum AnnotationStoreError: Error, Equatable {
    case unreadableDocument(String)
    case invalidDocumentKey(String)
}

actor AnnotationStore: AnnotationStorage {
    /// A suffix, not a replacement extension: `x.png` and `x.tiff` are different blobs and would both become `x.json`.
    static let fileSuffix = ".json"
    static let assetDirectorySuffix = ".assets"

    private let annotations: URL
    private let fileManager = FileManager.default

    init(root: URL) throws {
        annotations = root.appending(path: "annotations", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: annotations, withIntermediateDirectories: true)
    }

    /// A file that decodes as neither format throws: answering `nil` would offer an empty canvas
    /// over the markup and overwrite it on the next save.
    func load(_ document: DocumentKey) throws -> Doc? {
        let target = try url(for: document)
        guard let data = try? Data(contentsOf: target) else { return nil }
        if let doc = try? JSONDecoder().decode(Doc.self, from: data) { return doc }
        guard let migration = try? LegacyDocument.migrate(data) else {
            throw AnnotationStoreError.unreadableDocument(document)
        }
        return try upgrade(migration, for: document)
    }

    /// The pictures move first: an orphaned asset is swept later, but a document written before its assets cannot be recovered.
    private func upgrade(
        _ migration: LegacyDocument.Migration, for document: DocumentKey
    ) throws -> Doc {
        let directory = try assetDirectory(for: document)
        for (legacy, id) in migration.assetRenames {
            try AssetName.validate(legacy)
            let source = directory.appending(path: legacy)
            guard let bytes = try? Data(contentsOf: source) else {
                throw StorageError.missingAsset(legacy)
            }
            let destination = directory.appending(path: AssetName.filename(for: id))
            try bytes.write(to: destination, options: .atomic)
        }
        try JSONEncoder().encode(migration.doc).write(to: try url(for: document), options: .atomic)
        return migration.doc
    }

    func save(
        _ doc: Doc, assets stagedAssets: [String: Data] = [:], for name: DocumentKey
    ) throws {
        guard !doc.isEmpty else {
            try remove(name)
            return
        }
        let referenced = doc.assetFilenames
        for filename in referenced { try AssetName.validate(filename) }
        for filename in stagedAssets.keys { try AssetName.validate(filename) }

        if !stagedAssets.isEmpty {
            let directory = try assetDirectory(for: name)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            // Assets land first. A crash here can leave an unreferenced file for the next sweep;
            // writing JSON first could leave a persisted item whose pixels never existed.
            for (filename, data) in stagedAssets where referenced.contains(filename) {
                try data.write(to: directory.appending(path: filename), options: .atomic)
            }
        }
        for filename in referenced where !fileManager.fileExists(atPath: try assetURL(filename, for: name).path) {
            throw StorageError.missingAsset(filename)
        }
        let data = try JSONEncoder().encode(doc)
        try data.write(to: try url(for: name), options: .atomic)
        try pruneAssets(for: name, keeping: referenced)
    }

    func remove(_ name: DocumentKey) throws {
        let target = try url(for: name)
        if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
        let assets = try assetDirectory(for: name)
        if fileManager.fileExists(atPath: assets.path) { try fileManager.removeItem(at: assets) }
    }

    func assetData(_ filename: String, for name: DocumentKey) -> Data? {
        guard (try? AssetName.validate(filename)) != nil else { return nil }
        return try? Data(contentsOf: try assetURL(filename, for: name))
    }

    func names(among candidates: Set<String>) -> Set<String> {
        let files = (try? fileManager.contentsOfDirectory(atPath: annotations.path)) ?? []
        let present = Set(files.compactMap(Self.blobFilename(fromFile:)))
        return present.intersection(candidates)
    }

    @discardableResult
    func collectGarbage(keeping live: Set<String>) -> Int {
        let files = (try? fileManager.contentsOfDirectory(atPath: annotations.path)) ?? []
        var owners = Set(files.compactMap(Self.blobFilename(fromFile:)))
        owners.formUnion(files.compactMap(Self.blobFilename(fromAssetDirectory:)))
        var removed = 0
        for name in owners {
            let hasLayer = (try? url(for: name)).map { fileManager.fileExists(atPath: $0.path) } ?? false
            guard !live.contains(name) || !hasLayer else { continue }
            try? remove(name)
            removed += 1
        }
        return removed
    }

    // MARK: - Private

    nonisolated static func validate(_ name: DocumentKey) throws {
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"), !name.contains("\0")
        else { throw AnnotationStoreError.invalidDocumentKey(name) }
    }

    private func url(for name: String) throws -> URL {
        try Self.validate(name)
        return annotations.appending(path: name + Self.fileSuffix)
    }

    private func assetDirectory(for name: String) throws -> URL {
        try Self.validate(name)
        return annotations.appending(path: name + Self.assetDirectorySuffix, directoryHint: .isDirectory)
    }

    private func assetURL(_ filename: String, for name: String) throws -> URL {
        try assetDirectory(for: name).appending(path: filename)
    }

    private func pruneAssets(for name: String, keeping referenced: Set<String>) throws {
        let directory = try assetDirectory(for: name)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        for filename in try fileManager.contentsOfDirectory(atPath: directory.path)
        where !referenced.contains(filename) {
            try fileManager.removeItem(at: directory.appending(path: filename))
        }
        if (try fileManager.contentsOfDirectory(atPath: directory.path)).isEmpty {
            try fileManager.removeItem(at: directory)
        }
    }

    nonisolated static func blobFilename(fromFile file: String) -> String? {
        guard file.hasSuffix(fileSuffix) else { return nil }
        let name = String(file.dropLast(fileSuffix.count))
        return name.isEmpty ? nil : name
    }

    nonisolated static func blobFilename(fromAssetDirectory directory: String) -> String? {
        guard directory.hasSuffix(assetDirectorySuffix) else { return nil }
        let name = String(directory.dropLast(assetDirectorySuffix.count))
        return name.isEmpty ? nil : name
    }
}
