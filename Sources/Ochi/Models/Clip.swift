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
        struct CompiledASCII: Sendable {
            let bytes: [UInt8]
            let first: UInt8
            let firstMask: UInt8
            let last: UInt8
            let lastMask: UInt8
            let firstVec: SIMD16<UInt8>
            let firstMaskVec: SIMD16<UInt8>
            let lastVec: SIMD16<UInt8>
            let lastMaskVec: SIMD16<UInt8>

            init(_ bytes: [UInt8]) {
                self.bytes = bytes
                let f = bytes[0]
                let fm: UInt8 = (f >= 97 && f <= 122) ? 0x20 : 0
                let l = bytes[bytes.count &- 1]
                let lm: UInt8 = (l >= 97 && l <= 122) ? 0x20 : 0
                self.first = f
                self.firstMask = fm
                self.last = l
                self.lastMask = lm
                self.firstVec = SIMD16<UInt8>(repeating: f)
                self.firstMaskVec = SIMD16<UInt8>(repeating: fm)
                self.lastVec = SIMD16<UInt8>(repeating: l)
                self.lastMaskVec = SIMD16<UInt8>(repeating: lm)
            }
        }

        let lowered: String
        let asciiCompiled: CompiledASCII?
        /// Longest contiguous run of ASCII bytes inside a non-ASCII query that cannot fold from any non-ASCII scalar
        /// (everything `< 0x80` except `'k'` -> `U+212A` and `'s'` -> `U+017F`).
        let asciiPrefilter: CompiledASCII?

        init?(_ query: String) {
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let lowered = trimmed.lowercased()
            self.lowered = lowered
            if lowered.utf8.allSatisfy({ $0 < 0x80 }) {
                self.asciiCompiled = CompiledASCII(Array(lowered.utf8))
                self.asciiPrefilter = nil
            } else {
                self.asciiCompiled = nil
                self.asciiPrefilter = Self.longestSafeASCIIRun(in: lowered).map(CompiledASCII.init)
            }
        }

        func matches(_ field: String?) -> Bool {
            guard let field, !field.isEmpty else { return false }
            if let compiled = asciiCompiled {
                return Self.asciiContains(field, needle: compiled)
            }
            if let prefilter = asciiPrefilter,
               !Self.asciiContains(field, needle: prefilter)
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
                guard let base = buf.baseAddress else { return false }
                let count = buf.count
                var i = 0
                let raw = UnsafeRawPointer(base)
                while i &+ 16 <= count {
                    let v = raw.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                    if v.max() >= 0x80 { return true }
                    i &+= 16
                }
                while i < count {
                    if base[i] >= 0x80 { return true }
                    i &+= 1
                }
                return false
            }
            if let result { return result }
            return string.utf8.contains { $0 >= 0x80 }
        }

        /// SIMD16 (NEON) first+last byte case-folding UTF-8 scan for ASCII needles.
        /// For ASCII letters `'a'...'z'`, `(b | 0x20) == lower` is exact with zero branches because
        /// clearing bit 5 of `0x61...0x7A` yields exclusively `0x41...0x5A` (`'A'...'Z'`).
        private static func asciiContains(_ haystack: String, needle: CompiledASCII) -> Bool {
            let bytes = needle.bytes
            let needleCount = bytes.count
            guard needleCount > 0 else { return true }
            let found: Bool? = haystack.utf8.withContiguousStorageIfAvailable { buf in
                let haystackCount = buf.count
                guard needleCount <= haystackCount, let hBase = buf.baseAddress else { return false }
                let limit = haystackCount &- needleCount
                let raw = UnsafeRawPointer(hBase)
                let first = needle.first
                let firstMask = needle.firstMask
                if needleCount == 1 {
                    let firstVec = needle.firstVec
                    let firstMaskVec = needle.firstMaskVec
                    var i = 0
                    while i &+ 15 <= limit {
                        let v = raw.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                        if any((v | firstMaskVec) .== firstVec) { return true }
                        i &+= 16
                    }
                    while i <= limit {
                        if (hBase[i] | firstMask) == first { return true }
                        i &+= 1
                    }
                    return false
                }
                return bytes.withUnsafeBufferPointer { nBuf in
                    guard let nBase = nBuf.baseAddress else { return false }
                    let lastIdx = needleCount &- 1
                    let last = needle.last
                    let lastMask = needle.lastMask
                    let firstVec = needle.firstVec
                    let firstMaskVec = needle.firstMaskVec
                    let lastVec = needle.lastVec
                    let lastMaskVec = needle.lastMaskVec
                    var i = 0
                    while i &+ 15 <= limit {
                        let vFirst = raw.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                        let vLast = raw.loadUnaligned(fromByteOffset: i &+ lastIdx, as: SIMD16<UInt8>.self)
                        let both = ((vFirst | firstMaskVec) .== firstVec) .& ((vLast | lastMaskVec) .== lastVec)
                        if any(both) {
                            for lane in 0..<16 where both[lane] {
                                let pos = i &+ lane
                                var j = 1
                                while j < lastIdx {
                                    let c = hBase[pos &+ j]
                                    let fc = (c >= 65 && c <= 90) ? (c &+ 32) : c
                                    if fc != nBase[j] { break }
                                    j &+= 1
                                }
                                if j == lastIdx { return true }
                            }
                        }
                        i &+= 16
                    }
                    while i <= limit {
                        if (hBase[i] | firstMask) == first && (hBase[i &+ lastIdx] | lastMask) == last {
                            var j = 1
                            while j < lastIdx {
                                let c = hBase[i &+ j]
                                let fc = (c >= 65 && c <= 90) ? (c &+ 32) : c
                                if fc != nBase[j] { break }
                                j &+= 1
                            }
                            if j == lastIdx { return true }
                        }
                        i &+= 1
                    }
                    return false
                }
            }
            return found ?? haystack.lowercased().contains(String(decoding: bytes, as: UTF8.self))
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
