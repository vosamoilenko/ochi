import AnnotationTools
import Foundation

/// What names a document in a store. A string rather than a `URL` or an id: notch keys its layers
/// on the filename of the blob they are drawn on, a document-based host keys them on a path, and a
/// canvas keys them on whatever it calls a board — the store decides what the string means.
public typealias DocumentKey = String

public enum StorageError: Error, Equatable {
    /// A filename that would escape the document's own asset directory, or name nothing at all.
    case invalidAssetFilename(String)
    /// The document names a picture whose bytes are not in the store. Never silent: a drawing that
    /// loses its picture must fail loudly rather than open with a hole in it.
    case missingAsset(String)
}

/// Bytes for the pictures a document draws. Separate from `AnnotationStorage` because reading is
/// the half a *renderer* needs: an export takes a doc and an asset source, and has no business
/// being handed something that can also delete.
public protocol AssetSource: Sendable {
    func assetData(_ filename: String, for document: DocumentKey) async throws -> Data?
}

/// Documents on disk, wherever a host keeps them.
///
/// **Assets are staged, not embedded.** A picture's bytes travel beside the JSON rather than inside
/// it: a base64 screenshot in a document makes every undo-sized save rewrite megabytes, and makes
/// the layer unreadable by anything but this program.
///
/// **An empty doc is no doc.** `save` of a document with nothing on it removes it — a layer with
/// nothing drawn on it and no layer at all are the same picture, and keeping the file leaves a host
/// offering an annotated variant identical to the original.
public protocol AnnotationStorage: AssetSource {
    func load(_ document: DocumentKey) async throws -> Doc?
    func save(_ doc: Doc, assets: [String: Data], for document: DocumentKey) async throws
    func remove(_ document: DocumentKey) async throws
}

/// Where the armed tool and its remembered settings live between launches. Its own protocol because
/// it is not a document: one per host, not one per picture.
public protocol ToolStateStore: Sendable {
    func loadToolState() async throws -> ToolState?
    func saveToolState(_ state: ToolState) async throws
}

/// The filename one picture's bytes are stored under.
///
/// Derived from the id the items already carry rather than stored a second time in the document:
/// two names for the same picture is one name too many, and the one that drifts is always the one
/// nothing reads.
public enum AssetName {
    /// PNG because a staged asset is whatever arrived on the pasteboard, decoded — the original
    /// container is already gone by the time an item points at it.
    public static let fileExtension = "png"

    public static func filename(for id: UUID) -> String {
        "\(id.uuidString).\(fileExtension)"
    }

    public static func id(from filename: String) -> UUID? {
        guard filename.hasSuffix(".\(fileExtension)") else { return nil }
        return UUID(uuidString: String(filename.dropLast(fileExtension.count + 1)))
    }

    /// A filename a store may write. The check is the store's, not the caller's: a document is data
    /// from disk, and `../../../etc/passwd` is a perfectly encodable string.
    public static func validate(_ filename: String) throws {
        guard !filename.isEmpty, filename != ".", filename != "..",
              URL(fileURLWithPath: filename).lastPathComponent == filename
        else { throw StorageError.invalidAssetFilename(filename) }
    }
}

public extension Doc {
    /// Every picture the drawing points at. What a save stages and what a store prunes against.
    var assetIDs: Set<UUID> {
        Set(items.compactMap { $0.tool == .image ? $0.imageID : nil })
    }

    var assetFilenames: Set<String> {
        Set(assetIDs.map(AssetName.filename(for:)))
    }
}
