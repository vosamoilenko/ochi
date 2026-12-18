import AnnotationTools
import Foundation

/// Documents as files, in the place a Mac app puts its files — what a host gets for free.
///
/// One directory per host, `documents/<key>.json` for the layer and `documents/<key>.assets/` for
/// the pictures it points at. The layout is notch's, one root shallower: notch keys its layers on the
/// blob they are drawn on and conforms where it stands, so this one is free to be the boring one a
/// host with nowhere particular to put a document can simply take.
///
/// An actor because a document is a file: two saves racing on the same key is a half-written JSON,
/// and a half-written JSON is the drawing gone.
public actor FileAnnotationStorage: AnnotationStorage, ToolStateStore {
    public static let documentSuffix = ".json"
    public static let assetDirectorySuffix = ".assets"

    private let documents: URL
    private let toolStateFile: URL
    private let files = FileManager.default

    public init(root: URL) throws {
        documents = root.appending(path: "documents", directoryHint: .isDirectory)
        toolStateFile = root.appending(path: "tools.json")
        try files.createDirectory(at: documents, withIntermediateDirectories: true)
    }

    /// `~/Library/Application Support/<name>`, made if it is not there yet.
    public static func applicationSupport(named name: String) throws -> FileAnnotationStorage {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appending(path: name, directoryHint: .isDirectory)
        return try FileAnnotationStorage(root: root)
    }

    // MARK: Documents

    /// The layer for a key, or `nil` when nobody has drawn on it.
    ///
    /// A file that will not decode is `nil` too, deliberately: a corrupt sidecar means the markup is
    /// gone, and refusing to open the picture at all because of it loses more than it saves.
    public func load(_ document: DocumentKey) async throws -> Doc? {
        guard let data = try? Data(contentsOf: url(for: document)) else { return nil }
        return try? JSONDecoder().decode(Doc.self, from: data)
    }

    /// Writes a layer, atomically, with its pictures beside it. An empty doc removes the lot.
    ///
    /// **Assets land first.** A crash between the two leaves an unreferenced file for the next save
    /// to prune; the other order would leave a document naming pixels that were never written.
    public func save(_ doc: Doc, assets staged: [String: Data], for document: DocumentKey) async throws {
        guard !doc.isEmpty else { return try await remove(document) }
        let referenced = doc.assetFilenames
        for filename in referenced.union(staged.keys) { try AssetName.validate(filename) }

        if !staged.isEmpty {
            let directory = assetDirectory(for: document)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            for (filename, bytes) in staged where referenced.contains(filename) {
                try bytes.write(to: directory.appending(path: filename), options: .atomic)
            }
        }
        for filename in referenced
        where !files.fileExists(atPath: assetURL(filename, for: document).path) {
            throw StorageError.missingAsset(filename)
        }
        try JSONEncoder().encode(doc).write(to: url(for: document), options: .atomic)
        try pruneAssets(for: document, keeping: referenced)
    }

    public func remove(_ document: DocumentKey) async throws {
        for target in [url(for: document), assetDirectory(for: document)]
        where files.fileExists(atPath: target.path) {
            try files.removeItem(at: target)
        }
    }

    /// Bytes for one picture. An invalid name reads as missing rather than being allowed to walk out
    /// of the document's own directory.
    public func assetData(_ filename: String, for document: DocumentKey) async throws -> Data? {
        try AssetName.validate(filename)
        return try? Data(contentsOf: assetURL(filename, for: document))
    }

    // MARK: Tool state

    public func loadToolState() async throws -> ToolState? {
        guard let data = try? Data(contentsOf: toolStateFile) else { return nil }
        return try? JSONDecoder().decode(ToolState.self, from: data)
    }

    public func saveToolState(_ state: ToolState) async throws {
        try JSONEncoder().encode(state).write(to: toolStateFile, options: .atomic)
    }

    // MARK: Private

    private func url(for document: DocumentKey) -> URL {
        documents.appending(path: document + Self.documentSuffix)
    }

    private func assetDirectory(for document: DocumentKey) -> URL {
        documents.appending(path: document + Self.assetDirectorySuffix, directoryHint: .isDirectory)
    }

    private func assetURL(_ filename: String, for document: DocumentKey) -> URL {
        assetDirectory(for: document).appending(path: filename)
    }

    /// Pictures nothing points at any more — an image layer deleted, or undone away — go with the
    /// save that stopped naming them, so a long session does not leave a directory of orphans.
    private func pruneAssets(for document: DocumentKey, keeping referenced: Set<String>) throws {
        let directory = assetDirectory(for: document)
        guard files.fileExists(atPath: directory.path) else { return }
        for filename in try files.contentsOfDirectory(atPath: directory.path)
        where !referenced.contains(filename) {
            try files.removeItem(at: directory.appending(path: filename))
        }
        if try files.contentsOfDirectory(atPath: directory.path).isEmpty {
            try files.removeItem(at: directory)
        }
    }
}
