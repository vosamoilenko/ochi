import AppKit
import SwiftUI

enum ClipKind: String, CaseIterable, Sendable {
    case text, code, address, link, image, color, file
}

enum ClipFilter: String, CaseIterable, Identifiable, Sendable {
    case recent, images, links, colors, text, files, favorites

    var id: String { rawValue }

    var emptySymbol: String {
        switch self {
        case .recent: "clock"
        case .images: "photo"
        case .links: "link"
        case .colors: "paintpalette"
        case .text: "text.alignleft"
        case .files: "doc"
        case .favorites: "star"
        }
    }

    var emptyMessage: String {
        switch self {
        case .recent: "Copy something and it lands here."
        case .images: "Copy an image and it lands here."
        case .links: "Copy a URL and it lands here as a card."
        case .colors: "Copy a hex value and it lands here."
        case .text: "Copy some text and it lands here."
        case .files: "Copy a file in Finder and it lands here."
        case .favorites: "Pull a clip upward — or hold it — to keep it here."
        }
    }

    func matches(_ clip: Clip) -> Bool {
        switch self {
        case .recent: true
        case .favorites: clip.isFavorite
        default: clip.kind.type.filterFamily == self
        }
    }
}

struct Clip: Identifiable, Equatable {
    let id: UUID
    let kind: ClipKind
    var createdAt: Date
    var isFavorite: Bool
    let sourceBundleID: String

    var text: String?
    var color: Color?

    /// Computed, not stored: a stored property would become a memberwise-init default that does not match `text`.
    var textStamp: SourceStamp { SourceStamp(text) }

    var colorHex: String?
    var colorStops: [String] = []
    var blobFilename: String?
    var fileName: String?
    var filePaths: [String]?
    var byteSize: Int64?

    var imageText: String?

    var linkTitle: String?
    var linkSiteName: String?
    var linkImageFilename: String?
    var linkIconFilename: String?
    var linkFetchAttempted: Bool = false

    var codeLanguage: String?

    var addressTitle: String?
    var addressSubtitle: String?
    var latitude: Double?
    var longitude: Double?

    var isVaulted: Bool = false

    var isMissing: Bool = false

    /// Class-backed so passing `needle` across 10k–50k clips fits in a single register without
    /// spilling past Swift's 3-word register ABI when holding both `lowered` and `asciiPrefilter`.
    final class SearchNeedle: Sendable {
        let lowered: String
        let asciiBytes: [UInt8]?
        /// Boyer-Moore-Horspool shift table indexed by lowercased ASCII byte (0..<128); non-ASCII bytes shift by `len`.
        let asciiShift: [Int]
        /// Longest contiguous run of ASCII bytes inside a non-ASCII query that cannot fold from any non-ASCII scalar
        /// (everything `< 0x80` except `'k'` -> `U+212A` and `'s'` -> `U+017F`).
        let asciiPrefilter: [UInt8]?
        let prefilterShift: [Int]

        init?(_ query: String) {
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let lowered = trimmed.lowercased()
            self.lowered = lowered
            if lowered.utf8.allSatisfy({ $0 < 0x80 }) {
                let bytes = Array(lowered.utf8)
                self.asciiBytes = bytes
                self.asciiShift = Self.buildShiftTable(bytes)
                self.asciiPrefilter = nil
                self.prefilterShift = []
            } else {
                self.asciiBytes = nil
                self.asciiShift = []
                let pre = Self.longestSafeASCIIRun(in: lowered)
                self.asciiPrefilter = pre
                self.prefilterShift = pre.map(Self.buildShiftTable) ?? []
            }
        }

        private static func buildShiftTable(_ needle: [UInt8]) -> [Int] {
            let len = needle.count
            guard len > 1 else { return [] }
            var table = [Int](repeating: len, count: 128)
            for i in 0..<(len - 1) {
                let b = Int(needle[i])
                if b < 128 { table[b] = len - 1 - i }
            }
            return table
        }

        func matches(_ field: String?) -> Bool {
            guard let field, !field.isEmpty else { return false }
            if let needle = asciiBytes {
                return Self.asciiContains(field, lowerNeedleUTF8: needle, shift: asciiShift)
            }
            if let prefilter = asciiPrefilter,
               !Self.asciiContains(field, lowerNeedleUTF8: prefilter, shift: prefilterShift)
            {
                return false
            }
            // A non-ASCII needle cannot match a purely-ASCII haystack; skip pure-ASCII fields with zero allocations.
            guard Self.hasNonASCIIByte(field) else { return false }
            return field.range(of: lowered, options: .caseInsensitive) != nil
        }

        private static func longestSafeASCIIRun(in lowered: String) -> [UInt8]? {
            var best: [UInt8] = []
            var current: [UInt8] = []
            for b in lowered.utf8 {
                // Exclude `'k'` (0x6B, Kelvin U+212A) and `'s'` (0x73, long s U+017F) so simple case folding stays exact.
                if b < 0x80 && b != 0x6B && b != 0x73 {
                    current.append(b)
                } else {
                    if current.count > best.count { best = current }
                    current.removeAll(keepingCapacity: true)
                }
            }
            if current.count > best.count { best = current }
            return best.count >= 2 ? best : nil
        }

        private static func hasNonASCIIByte(_ string: String) -> Bool {
            let result: Bool? = string.utf8.withContiguousStorageIfAvailable { buf in
                for b in buf where b >= 0x80 { return true }
                return false
            }
            if let result { return result }
            return string.utf8.contains { $0 >= 0x80 }
        }

        /// Zero-allocation Boyer-Moore-Horspool case-folding UTF-8 byte scan for ASCII needles.
        private static func asciiContains(
            _ haystack: String,
            lowerNeedleUTF8 needle: [UInt8],
            shift: [Int]
        ) -> Bool {
            let needleCount = needle.count
            guard needleCount > 0 else { return true }
            let found: Bool? = haystack.utf8.withContiguousStorageIfAvailable { buf in
                let haystackCount = buf.count
                guard needleCount <= haystackCount else { return false }
                guard let hBase = buf.baseAddress else { return false }
                return needle.withUnsafeBufferPointer { nBuf in
                    guard let nBase = nBuf.baseAddress else { return false }
                    if needleCount == 1 {
                        let target = nBase[0]
                        for i in 0..<haystackCount {
                            let b = hBase[i]
                            let folded = (b >= 65 && b <= 90) ? (b &+ 32) : b
                            if folded == target { return true }
                        }
                        return false
                    }
                    return shift.withUnsafeBufferPointer { sBuf in
                        guard let sBase = sBuf.baseAddress else { return false }
                        let lastIdx = needleCount &- 1
                        let lastByte = nBase[lastIdx]
                        var i = 0
                        let limit = haystackCount &- needleCount
                        while i <= limit {
                            let hb = hBase[i &+ lastIdx]
                            let foldedLast = (hb >= 65 && hb <= 90) ? (hb &+ 32) : hb
                            if foldedLast == lastByte {
                                var j = lastIdx &- 1
                                while j >= 0 {
                                    let c = hBase[i &+ j]
                                    let fc = (c >= 65 && c <= 90) ? (c &+ 32) : c
                                    if fc != nBase[j] { break }
                                    j &-= 1
                                }
                                if j < 0 { return true }
                            }
                            i &+= foldedLast < 128 ? sBase[Int(foldedLast)] : needleCount
                        }
                        return false
                    }
                }
            }
            return found ?? haystack.lowercased().contains(String(decoding: needle, as: UTF8.self))
        }
    }

    func matchesSearch(_ query: String) -> Bool {
        guard let needle = SearchNeedle(query) else { return true }
        return matchesSearch(needle)
    }

    func matchesSearch(_ needle: borrowing SearchNeedle) -> Bool {
        needle.matches(text)
            || needle.matches(imageText)
            || needle.matches(colorHex)
            || needle.matches(fileName)
            || needle.matches(linkTitle)
            || needle.matches(linkSiteName)
            || needle.matches(addressTitle)
            || needle.matches(addressSubtitle)
            || (filePaths?.contains(where: { needle.matches($0) }) ?? false)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - Relative time

extension Date {
    func compactAgo(from reference: Date = Date()) -> String {
        let seconds = Int(reference.timeIntervalSince(self))
        return switch seconds {
        case ..<60: "\(max(seconds, 0))s ago"
        case ..<3600: "\(seconds / 60)m ago"
        case ..<86_400: "\(seconds / 3600)h ago"
        default: "\(seconds / 86_400)d ago"
        }
    }
}

// MARK: - Byte formatting

extension Int64 {
    /// `.useBytes` is needed: without it a small file rounds up to "1 KB".
    var formattedBytes: String {
        Self.byteFormatter.string(fromByteCount: self)
    }

    /// `nonisolated(unsafe)`: `ByteCountFormatter` is not `Sendable`, but it is never mutated after setup.
    /// Not `ByteCountFormatStyle`: it prints different strings ("Zero kB", "999 bytes" as "1 kB").
    nonisolated(unsafe) private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        return formatter
    }()
}

// MARK: - Source app icons

/// A bundle ID with no installed app is cached as `nil` too, or each miss is a Launch Services query per tile per render.
@MainActor
enum SourceIcon {
    private static var cache: [String: NSImage?] = [:]

    static func icon(forBundleID bundleID: String) -> NSImage? {
        if let hit = cache[bundleID] { return hit }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache[bundleID] = .some(icon)
        return icon
    }
}
