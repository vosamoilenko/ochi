import AnnotationCore
import Foundation

/// Main-actor isolated so saves reach the store in issue order: hopping to the global executor
/// could let two writes swap places.
@MainActor
final class AnnotationSaves: AnnotationStorage {
    private let store: AnnotationStore
    private let landed: @MainActor (Doc, DocumentKey) -> Void
    /// A save that lands after a newer one was issued is not reported, so a slow early save cannot override a later one.
    private var issued: [DocumentKey: Int] = [:]

    init(store: AnnotationStore, landed: @escaping @MainActor (Doc, DocumentKey) -> Void) {
        self.store = store
        self.landed = landed
    }

    func load(_ document: DocumentKey) async throws -> Doc? {
        try await store.load(document)
    }

    func save(_ doc: Doc, assets: [String: Data], for document: DocumentKey) async throws {
        let ticket = (issued[document] ?? 0) + 1
        issued[document] = ticket
        try await store.save(doc, assets: assets, for: document)
        guard issued[document] == ticket else { return }
        landed(doc, document)
    }

    func remove(_ document: DocumentKey) async throws {
        try await store.remove(document)
    }

    func assetData(_ filename: String, for document: DocumentKey) async throws -> Data? {
        await store.assetData(filename, for: document)
    }
}
