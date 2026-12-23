import Darwin
import Foundation

// MARK: - Version

public enum WireVersion {
    /// Bumped when a request or response shape changes; a mismatch is a refusal, never a best-effort parse.
    /// **2**: todo verbs joined `WireRequest`, `todos`/`projects` joined `WireResponse`.
    /// **3**: project verbs joined `WireRequest`; `projects` became objects instead of names.
    /// **4**: `emote` and `look` joined `WireRequest`.
    /// **5**: `look` gained a `screen` flag.
    /// **6**: `agent` joined `WireRequest`.
    /// **7**: `tint` joined `WireRequest`.
    /// **8**: `todoList` gained an optional kind filter.
    /// **9**: todo and project verbs removed.
    /// **10**: `emote`, `look`, `agent` and `tint` removed.
    /// **11**: `fetch` joined `WireRequest`.
    /// **12**: `list` and `search` gained optional `WireClipFilter`; `fetchMedia` and `media` joined for multimodal clips.
    public static let current = 12
}

// MARK: - Requests

public struct WireClipFilter: Codable, Sendable, Equatable {
    public var kind: String?
    public var since: Date?
    public var sourceBundleID: String?
    public var offset: Int?
    public var excludeVaulted: Bool

    public init(
        kind: String? = nil,
        since: Date? = nil,
        sourceBundleID: String? = nil,
        offset: Int? = nil,
        excludeVaulted: Bool = false
    ) {
        self.kind = kind
        self.since = since
        self.sourceBundleID = sourceBundleID
        self.offset = offset
        self.excludeVaulted = excludeVaulted
    }
}

public enum WireRequest: Codable, Sendable, Equatable {
    case list(limit: Int, filter: WireClipFilter? = nil)
    case get(index: Int, reveal: Bool)
    /// By id, not position: positions move whenever something is copied.
    case fetch(id: String)
    /// Full clip payload including optional image bytes for multimodal clients (e.g. `ochi mcp`).
    case fetchMedia(id: String, includeImage: Bool = false)
    case push(text: String)
    case paste(index: Int)
    case search(query: String, limit: Int, filter: WireClipFilter? = nil)
    case remove(index: Int)
    case star(index: Int, on: Bool?)
    case ping
    case watch

    /// True when the request cannot mutate history, settings, or the pasteboard.
    public var isReadOnly: Bool {
        switch self {
        case .ping, .list, .get, .fetch, .fetchMedia, .search, .watch:
            true
        case .push, .paste, .remove, .star:
            false
        }
    }

    public struct Envelope: Codable, Sendable, Equatable {
        public var version: Int
        public var request: WireRequest

        public init(version: Int = WireVersion.current, request: WireRequest) {
            self.version = version
            self.request = request
        }
    }
}

// MARK: - Responses

public struct WireClipMedia: Codable, Sendable, Equatable {
    public var id: String
    public var kind: String
    public var createdAt: Date
    public var sourceBundleID: String
    public var text: String?
    public var filePath: String?
    public var imageData: Data?
    public var imageMimeType: String?

    public init(
        id: String,
        kind: String,
        createdAt: Date,
        sourceBundleID: String,
        text: String? = nil,
        filePath: String? = nil,
        imageData: Data? = nil,
        imageMimeType: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.sourceBundleID = sourceBundleID
        self.text = text
        self.filePath = filePath
        self.imageData = imageData
        self.imageMimeType = imageMimeType
    }
}

public enum WireResponse: Codable, Sendable, Equatable {
    case clips([WireClip])
    case text(String)
    case clip(WireClip)
    case media(WireClipMedia)
    case ok
    case error(WireError)

    public struct Envelope: Codable, Sendable, Equatable {
        public var version: Int
        public var response: WireResponse

        public init(version: Int = WireVersion.current, response: WireResponse) {
            self.version = version
            self.response = response
        }
    }
}

public struct WireClip: Codable, Sendable, Equatable {
    public var id: String
    public var index: Int
    public var kind: String
    public var preview: String
    public var isFavorite: Bool
    public var isVaulted: Bool
    public var byteSize: Int?
    public var createdAt: Date
    public var sourceBundleID: String

    public init(
        id: String,
        index: Int,
        kind: String,
        preview: String,
        isFavorite: Bool,
        isVaulted: Bool,
        byteSize: Int? = nil,
        createdAt: Date,
        sourceBundleID: String
    ) {
        self.id = id
        self.index = index
        self.kind = kind
        self.preview = preview
        self.isFavorite = isFavorite
        self.isVaulted = isVaulted
        self.byteSize = byteSize
        self.createdAt = createdAt
        self.sourceBundleID = sourceBundleID
    }

    public static let previewLimit = 120

    public static func preview(_ text: String) -> String {
        // Zero-copy ASCII fast path: most clipboard previews are short single-line ASCII strings.
        var copy = text
        let fast: String? = copy.withUTF8 { buf in
            let n = buf.count
            guard n > 0 else { return "" }
            var s = 0
            var e = n
            while s < e, (buf[s] == 0x20 || buf[s] == 0x09 || buf[s] == 0x0A || buf[s] == 0x0D) { s &+= 1 }
            while e > s, (buf[e &- 1] == 0x20 || buf[e &- 1] == 0x09 || buf[e &- 1] == 0x0A || buf[e &- 1] == 0x0D) { e &-= 1 }
            guard s < e else { return "" }
            let trimmedLen = e - s
            let checkEnd = min(e, s &+ previewLimit &+ 1)
            var i = s
            while i < checkEnd {
                let b = buf[i]
                if b >= 0x80 || b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C { return nil }
                i &+= 1
            }
            if trimmedLen <= previewLimit {
                if s == 0 && e == n { return text }
                return String(decoding: buf[s..<e], as: UTF8.self)
            }
            // Longer than previewLimit, pure single-line ASCII across the prefix.
            let cut = s &+ (previewLimit - 1)
            return String(decoding: buf[s..<cut], as: UTF8.self) + "…"
        }
        if let fast { return fast }

        // Stream only until `previewLimit + 1` collapsed characters are seen so multi-MB copies stay O(previewLimit).
        var out = ""
        out.reserveCapacity(previewLimit + 4)
        var count = 0
        var started = false
        var sawNewline = false
        var pendingWS: [Character] = []
        var pendingCount = 0

        @inline(__always)
        func isHorizontalWhitespace(_ ch: Character) -> Bool {
            if ch == " " || ch == "\t" { return true }
            if ch.isASCII { return false }
            return ch.unicodeScalars.allSatisfy(CharacterSet.whitespaces.contains)
        }

        for ch in text {
            if ch.isNewline {
                if started { sawNewline = true }
                continue
            }
            if isHorizontalWhitespace(ch) {
                guard started else { continue }
                if sawNewline {
                    if count + pendingWS.count < previewLimit { pendingWS.append(" ") }
                    pendingCount += 1
                    sawNewline = false
                }
                if count + pendingWS.count < previewLimit { pendingWS.append(ch) }
                pendingCount += 1
                continue
            }

            if sawNewline {
                if count + pendingWS.count < previewLimit { pendingWS.append(" ") }
                pendingCount += 1
                sawNewline = false
            }

            if count + pendingCount + 1 > previewLimit {
                let keep = max(0, (previewLimit - 1) - count)
                if keep > 0 {
                    for ws in pendingWS.prefix(keep) { out.append(ws) }
                } else if count >= previewLimit {
                    out.removeLast(count - (previewLimit - 1))
                }
                out.append("…")
                return out
            }

            if !pendingWS.isEmpty {
                for ws in pendingWS { out.append(ws) }
                count += pendingCount
                pendingWS.removeAll(keepingCapacity: true)
                pendingCount = 0
            }

            started = true
            out.append(ch)
            count += 1
        }
        return out
    }
}

// MARK: - Errors

public struct WireError: Codable, Sendable, Equatable, Error {
    public enum Code: String, Codable, Sendable {
        case badRequest
        case noSuchClip
        case refused
        case secretWithheld
        case versionMismatch
    }

    public var code: Code
    public var message: String

    public init(code: Code, message: String) {
        self.code = code
        self.message = message
    }
}

// MARK: - Framing

public enum WireCoding {
    /// Lock-free pure-integer civil date conversion (Howard Hinnant's algorithm) — zero libc
    /// timezone mutexes, ~30x faster than `ISO8601DateFormatter` and safe across threads.
    public static func formatISO8601(_ date: Date) -> String {
        let totalSeconds = Int64(floor(date.timeIntervalSince1970))
        let secsPerDay: Int64 = 86_400
        var days = totalSeconds / secsPerDay
        var rem = totalSeconds % secsPerDay
        if rem < 0 {
            rem += secsPerDay
            days -= 1
        }
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = Int(doy - (153 * mp + 2) / 5 + 1)
        let month = Int(mp < 10 ? mp + 3 : mp - 9)
        let year = Int(y + (month <= 2 ? 1 : 0))
        let hour = Int(rem / 3600)
        let minute = Int((rem % 3600) / 60)
        let second = Int(rem % 60)

        let buf: [UInt8] = [
            UInt8(48 + (year / 1000) % 10),
            UInt8(48 + (year / 100) % 10),
            UInt8(48 + (year / 10) % 10),
            UInt8(48 + year % 10),
            0x2D,
            UInt8(48 + month / 10),
            UInt8(48 + month % 10),
            0x2D,
            UInt8(48 + day / 10),
            UInt8(48 + day % 10),
            0x54,
            UInt8(48 + hour / 10),
            UInt8(48 + hour % 10),
            0x3A,
            UInt8(48 + minute / 10),
            UInt8(48 + minute % 10),
            0x3A,
            UInt8(48 + second / 10),
            UInt8(48 + second % 10),
            0x5A
        ]
        return String(decoding: buf, as: UTF8.self)
    }

    public static func parseISO8601(_ string: String) -> Date? {
        var copy = string
        return copy.withUTF8 { buf -> Date? in
            // Fast path: standard `YYYY-MM-DDTHH:MM:SSZ` (20 bytes)
            guard buf.count == 20,
                  buf[4] == 0x2D, buf[7] == 0x2D, buf[10] == 0x54,
                  buf[13] == 0x3A, buf[16] == 0x3A, buf[19] == 0x5A
            else { return nil }
            @inline(__always)
            func d(_ i: Int) -> Int64? {
                let c = buf[i]
                guard c >= 48 && c <= 57 else { return nil }
                return Int64(c - 48)
            }
            guard let y0 = d(0), let y1 = d(1), let y2 = d(2), let y3 = d(3),
                  let m0 = d(5), let m1 = d(6),
                  let d0 = d(8), let d1 = d(9),
                  let h0 = d(11), let h1 = d(12),
                  let mi0 = d(14), let mi1 = d(15),
                  let s0 = d(17), let s1 = d(18)
            else { return nil }
            var year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
            let month = m0 * 10 + m1
            let day = d0 * 10 + d1
            let hour = h0 * 10 + h1
            let minute = mi0 * 10 + mi1
            let second = s0 * 10 + s1
            guard (1...12).contains(month), (1...31).contains(day),
                  hour <= 23, minute <= 59, second <= 60
            else { return nil }
            if month <= 2 { year -= 1 }
            let era = (year >= 0 ? year : year - 399) / 400
            let yoe = year - era * 400
            let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            let days = era * 146_097 + doe - 719_468
            let epoch = days * 86_400 + hour * 3600 + minute * 60 + second
            return Date(timeIntervalSince1970: TimeInterval(epoch))
        }
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, enc in
            var container = enc.singleValueContainer()
            try container.encode(formatISO8601(date))
        }
        // `JSONEncoder` escapes newlines inside strings, so the appended terminator is the only newline in the message.
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    public static func decode<T: Decodable>(_: T.Type, from line: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let str = try container.decode(String.self)
            if let fast = parseISO8601(str) { return fast }
            if let fallback = ISO8601DateFormatter().date(from: str) { return fallback }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date: \(str)")
        }
        return try decoder.decode(T.self, from: line)
    }
}

// MARK: - Where the socket lives

public enum WirePaths {
    /// Honours `NOTCH_STORE_DIR` like `ClipStore.supportDirectory`, so a fixture run never talks to the real app's socket.
    public static func socketURL() -> URL {
        directory().appending(path: "nclip.sock", directoryHint: .notDirectory)
    }

    public static func directory() -> URL {
        if let raw = ProcessInfo.processInfo.environment["NOTCH_STORE_DIR"], !raw.isEmpty {
            return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return support.appending(path: "Ochi", directoryHint: .isDirectory)
    }

    /// `sun_path` is a fixed-size C buffer, so a longer path truncates instead of failing. Both ends check this number.
    public static let maxPathLength = 103

    public static func address(for path: String) -> sockaddr_un? {
        guard path.utf8.count <= maxPathLength else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        withUnsafeMutablePointer(to: &address.sun_path) { field in
            field.withMemoryRebound(to: CChar.self, capacity: capacity) { target in
                _ = path.withCString { strlcpy(target, $0, capacity) }
            }
        }
        return address
    }

    public static let addressSize = socklen_t(MemoryLayout<sockaddr_un>.size)
}
