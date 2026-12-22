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
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // `JSONEncoder` escapes newlines inside strings, so the appended terminator is the only newline in the message.
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    public static func decode<T: Decodable>(_: T.Type, from line: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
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
