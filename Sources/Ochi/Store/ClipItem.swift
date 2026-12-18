import CryptoKit
import Foundation
import SwiftData

@Model
final class ClipItem {
    @Attribute(.unique) var contentHash: String

    var identifier: UUID
    var kindRaw: String
    var createdAt: Date
    var lastCopiedAt: Date
    var isFavorite: Bool
    var sourceBundleID: String

    var previewText: String?
    var colorHex: String?
    var fileNames: [String]?
    var filePaths: [String]?
    var byteSize: Int64
    var blobFilename: String?

    var detailJSON: Data?

    /// One dictionary, not a date column per refiner: "every higher-priority refiner has stamped this row"
    /// is not expressible as a SwiftData `#Predicate` over a dynamic set of columns, so stamps are filtered in memory.
    var refinedAt: [String: Date] = [:]

    var vaultRef: String?

    init(
        contentHash: String,
        identifier: UUID = UUID(),
        kind: ClipKind,
        createdAt: Date,
        lastCopiedAt: Date,
        isFavorite: Bool = false,
        sourceBundleID: String,
        previewText: String? = nil,
        colorHex: String? = nil,
        fileNames: [String]? = nil,
        filePaths: [String]? = nil,
        byteSize: Int64 = 0,
        blobFilename: String? = nil,
        refinedAt: [String: Date] = [:]
    ) {
        self.contentHash = contentHash
        self.identifier = identifier
        self.kindRaw = kind.rawValue
        self.createdAt = createdAt
        self.lastCopiedAt = lastCopiedAt
        self.isFavorite = isFavorite
        self.sourceBundleID = sourceBundleID
        self.previewText = previewText
        self.colorHex = colorHex
        self.fileNames = fileNames
        self.filePaths = filePaths
        self.byteSize = byteSize
        self.blobFilename = blobFilename
        self.refinedAt = refinedAt
    }

    var kind: ClipKind { ClipKind(rawValue: kindRaw) ?? .text }
}

/// `ClipItem` is bound to its `ModelContext` and cannot cross to the main actor, so the store hands out these.
struct ClipRecord: Sendable, Equatable, Identifiable {
    var id: UUID
    var contentHash: String
    var kind: ClipKind
    var createdAt: Date
    var lastCopiedAt: Date
    var isFavorite: Bool
    var sourceBundleID: String
    var previewText: String?
    var colorHex: String?
    var fileNames: [String]?
    var filePaths: [String]?
    var byteSize: Int64
    var blobFilename: String?
    var detail: ClipDetail?
    var vaultRef: String?
    var refinedAt: [String: Date] = [:]

    func isRefined(by key: String) -> Bool { refinedAt[key] != nil }
}

extension ClipRecord {
    private var linkPreview: LinkPreview? {
        if case let .link(preview) = detail { preview } else { nil }
    }

    private var resolvedAddress: ResolvedAddress? {
        if case let .address(resolved) = detail { resolved } else { nil }
    }

    var linkTitle: String? { linkPreview?.title }
    var linkSiteName: String? { linkPreview?.siteName }
    var linkImageFilename: String? { linkPreview?.imageFilename }
    var linkIconFilename: String? { linkPreview?.iconFilename }

    var codeLanguage: String? {
        if case let .code(language) = detail { language } else { nil }
    }

    var imageText: String? {
        if case let .imageText(text) = detail { text } else { nil }
    }

    var addressTitle: String? { resolvedAddress?.title }
    var addressSubtitle: String? { resolvedAddress?.subtitle }
    var latitude: Double? { resolvedAddress?.latitude }
    var longitude: Double? { resolvedAddress?.longitude }
}

extension ClipRecord {
    init(_ item: ClipItem) {
        // Counted, not timed: `measure` would emit a signpost interval per row and drown the trace.
        PerfProbe.shared.count("clipRecord.init")
        self.init(
            id: item.identifier,
            contentHash: item.contentHash,
            kind: item.kind,
            createdAt: item.createdAt,
            lastCopiedAt: item.lastCopiedAt,
            isFavorite: item.isFavorite,
            sourceBundleID: item.sourceBundleID,
            previewText: item.previewText,
            colorHex: item.colorHex,
            fileNames: item.fileNames,
            filePaths: item.filePaths,
            byteSize: item.byteSize,
            blobFilename: item.blobFilename,
            detail: ClipDetail(item.detailJSON),
            vaultRef: item.vaultRef,
            refinedAt: item.refinedAt
        )
    }
}

extension ClipDetail {
    private static let decoder = JSONDecoder()

    init?(_ data: Data?) {
        guard let data, let detail = try? Self.decoder.decode(ClipDetail.self, from: data) else {
            return nil
        }
        self = detail
    }

    var blobFilenames: [String] {
        switch self {
        case let .link(preview): [preview.imageFilename, preview.iconFilename].compactMap { $0 }
        case .code, .address, .imageText, .nothing: []
        }
    }
}

// MARK: - Content hashing

extension ClipPayload {
    /// Hash the payload's kind, never `.code`: code is recognised after the row exists, so a re-copied snippet must not fork into a second row.
    var contentHash: String {
        var hasher = SHA256()
        hasher.update(data: Data(kind.rawValue.utf8))
        switch self {
        case let .file(names, urls, _):
            hasher.update(data: Data(urls.map(\.path).joined(separator: "\n").utf8))
            if urls.isEmpty { hasher.update(data: Data(names.joined(separator: "\n").utf8)) }
        case let .image(data, _):
            hasher.update(data: data)
        // Hash the source, not the first stop: two gradients that open on the same color are two clips.
        case let .color(hex, source):
            hasher.update(data: Data((source ?? hex).utf8))
        case let .link(url):
            hasher.update(data: Data(url.utf8))
        case let .text(text):
            hasher.update(data: Data(text.utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
