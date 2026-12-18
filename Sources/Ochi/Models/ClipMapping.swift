import AppKit
import CoreLocation
import SwiftUI

extension Clip {
    /// `createdAt` is fed from `lastCopiedAt` on purpose: dedupe pushes the original creation time arbitrarily far back.
    init(_ record: ClipRecord) {
        self.init(
            id: record.id,
            kind: record.kind,
            createdAt: record.lastCopiedAt,
            isFavorite: record.isFavorite,
            sourceBundleID: record.sourceBundleID,
            text: record.previewText,
            color: record.colorHex.flatMap(Color.init(hexString:)),
            colorHex: record.colorHex,
            colorStops: Self.stops(in: record),
            blobFilename: record.blobFilename,
            fileName: record.fileNames?.first,
            filePaths: record.filePaths,
            byteSize: record.fileNames != nil || record.blobFilename != nil ? record.byteSize : nil,
            imageText: record.imageText,
            linkTitle: record.linkTitle,
            linkSiteName: record.linkSiteName,
            linkImageFilename: record.linkImageFilename,
            linkIconFilename: record.linkIconFilename,
            linkFetchAttempted: record.isRefined(by: LinkUnfurlRefiner.stampKey),
            codeLanguage: record.codeLanguage,
            addressTitle: record.addressTitle,
            addressSubtitle: record.addressSubtitle,
            latitude: record.latitude,
            longitude: record.longitude,
            isVaulted: record.vaultRef != nil,
            // Resolved here, not in the tile: the shelf re-renders on a timer, and `fileExists` per tile per tick is a syscall storm.
            isMissing: record.kind == .file && !Self.allExist(record.filePaths)
        )
    }

    private static func stops(in record: ClipRecord) -> [String] {
        guard record.kind == .color, let source = record.previewText else { return [] }
        return ColorParser.tokens(in: source).map(\.hex)
    }

    private static func allExist(_ paths: [String]?) -> Bool {
        guard let paths, !paths.isEmpty else { return false }
        return paths.contains { FileManager.default.fileExists(atPath: $0) }
    }
}

extension Color {
    init?(hexString: String) {
        let digits = hexString.hasPrefix("#") ? String(hexString.dropFirst()) : hexString
        guard digits.count == 6 || digits.count == 8, let value = UInt32(digits, radix: 16)
        else { return nil }
        let hasAlpha = digits.count == 8
        let rgb = hasAlpha ? value >> 8 : value
        self.init(hex: rgb)
        if hasAlpha {
            self = self.opacity(Double(value & 0xFF) / 255)
        }
    }
}
