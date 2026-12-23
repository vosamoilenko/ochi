import Foundation

struct OpenGraphCard: Equatable, Sendable {
    var title: String?
    var siteName: String?
    var summary: String?
    var imageURL: URL?
    var iconURL: URL?

    var isEmpty: Bool {
        title == nil && siteName == nil && summary == nil && imageURL == nil && iconURL == nil
    }
}

/// A regex rather than a parser: `XMLParser` rejects most real-world HTML.
enum OpenGraphParser {
    static let maxFieldLength = 400

    static func card(from html: String, baseURL: URL) -> OpenGraphCard {
        let parsed = scanHead(html)

        var card = OpenGraphCard(
            title: parsed.meta.value(forAny: ["og:title", "twitter:title"]) ?? parsed.title,
            siteName: parsed.meta.value(forAny: ["og:site_name", "twitter:site", "application-name"]),
            summary: parsed.meta.value(forAny: ["og:description", "twitter:description", "description"]),
            imageURL: parsed.meta
                .value(forAny: ["og:image:secure_url", "og:image", "twitter:image", "twitter:image:src"])
                .flatMap { absolute($0, against: baseURL) },
            iconURL: parsed.iconHref.flatMap { absolute($0, against: baseURL) }
        )

        if card.iconURL == nil {
            card.iconURL = URL(string: "/favicon.ico", relativeTo: baseURL)?.absoluteURL
        }
        if let siteName = card.siteName, siteName.hasPrefix("@") { card.siteName = nil }
        return card
    }

    // MARK: - Single-pass UTF-8 Head Scanner

    private struct HeadScan {
        var meta: [String: String] = [:]
        var title: String?
        var iconHref: String?
    }

    private static let iconRels: Set<String> = ["icon", "shortcut", "apple-touch-icon", "mask-icon"]

    private static func scanHead(_ html: String) -> HeadScan {
        var copy = html
        return copy.withUTF8 { buf in
            let total = buf.count
            guard total > 0 else { return HeadScan() }
            // Stop at `</head>` if present: OpenGraph, favicon links, and `<title>` live in `<head>`,
            // skipping 95% of large HTML bodies.
            let limit = findHeadEnd(buf, count: total) ?? total

            var out = HeadScan()
            var i = 0
            while i < limit {
                guard buf[i] == 0x3C else { i &+= 1; continue } // '<'
                // Skip HTML comments `<!-- ... -->`
                if i + 3 < limit && buf[i &+ 1] == 0x21 && buf[i &+ 2] == 0x2D && buf[i &+ 3] == 0x2D {
                    i &+= 4
                    while i + 2 < limit, !(buf[i] == 0x2D && buf[i &+ 1] == 0x2D && buf[i &+ 2] == 0x3E) { i &+= 1 }
                    i = (i + 2 < limit) ? (i &+ 3) : limit
                    continue
                }

                let tagStart = i &+ 1
                guard tagStart < limit else { break }
                let b0 = buf[tagStart] | 0x20

                if b0 == 0x6D && matchesTagNameCI(buf, at: tagStart, limit: limit, "meta") {
                    guard let close = findTagClose(buf, from: tagStart &+ 4, limit: limit) else { break }
                    parseMetaTag(buf, start: tagStart &+ 4, end: close, into: &out.meta)
                    i = close &+ 1
                } else if b0 == 0x6C && out.iconHref == nil && matchesTagNameCI(buf, at: tagStart, limit: limit, "link") {
                    guard let close = findTagClose(buf, from: tagStart &+ 4, limit: limit) else { break }
                    if let href = parseLinkIcon(buf, start: tagStart &+ 4, end: close) {
                        out.iconHref = href
                    }
                    i = close &+ 1
                } else if b0 == 0x74 && out.title == nil && matchesTagNameCI(buf, at: tagStart, limit: limit, "title") {
                    guard let close = findTagClose(buf, from: tagStart &+ 5, limit: limit) else { break }
                    let bodyStart = close &+ 1
                    if let endTag = findClosingTitle(buf, from: bodyStart, limit: limit) {
                        let rawTitle = String(decoding: buf[bodyStart..<endTag], as: UTF8.self)
                        let cleaned = clean(rawTitle)
                        if !cleaned.isEmpty { out.title = cleaned }
                        i = endTag &+ 8
                    } else {
                        i = bodyStart
                    }
                } else {
                    i &+= 1
                }
            }
            return out
        }
    }

    private static func findHeadEnd(_ buf: UnsafeBufferPointer<UInt8>, count: Int) -> Int? {
        guard count >= 7 else { return nil }
        let limit = count - 7
        var i = 0
        while i <= limit {
            if buf[i] == 0x3C && buf[i &+ 1] == 0x2F // "</"
                && (buf[i &+ 2] | 0x20) == 0x68 // h
                && (buf[i &+ 3] | 0x20) == 0x65 // e
                && (buf[i &+ 4] | 0x20) == 0x61 // a
                && (buf[i &+ 5] | 0x20) == 0x64 // d
            {
                return i
            }
            i &+= 1
        }
        return nil
    }

    private static func matchesTagNameCI(
        _ buf: UnsafeBufferPointer<UInt8>,
        at start: Int,
        limit: Int,
        _ name: StaticString
    ) -> Bool {
        let len = name.utf8CodeUnitCount
        guard start + len < limit else { return false }
        let ok = name.withUTF8Buffer { lit in
            for j in 0..<len where (buf[start &+ j] | 0x20) != lit[j] { return false }
            return true
        }
        guard ok else { return false }
        let next = buf[start &+ len]
        return next == 0x20 || next == 0x09 || next == 0x0A || next == 0x0D || next == 0x3E || next == 0x2F
    }

    private static func findTagClose(_ buf: UnsafeBufferPointer<UInt8>, from start: Int, limit: Int) -> Int? {
        var i = start
        var quote: UInt8 = 0
        while i < limit {
            let b = buf[i]
            if quote != 0 {
                if b == quote { quote = 0 }
            } else if b == 0x22 || b == 0x27 {
                quote = b
            } else if b == 0x3E {
                return i
            }
            i &+= 1
        }
        return nil
    }

    private static func findClosingTitle(_ buf: UnsafeBufferPointer<UInt8>, from start: Int, limit: Int) -> Int? {
        guard limit >= 8 else { return nil }
        var i = start
        let end = limit - 8
        while i <= end {
            if buf[i] == 0x3C && buf[i &+ 1] == 0x2F
                && (buf[i &+ 2] | 0x20) == 0x74 // t
                && (buf[i &+ 3] | 0x20) == 0x69 // i
                && (buf[i &+ 4] | 0x20) == 0x74 // t
                && (buf[i &+ 5] | 0x20) == 0x6C // l
                && (buf[i &+ 6] | 0x20) == 0x65 // e
            {
                return i
            }
            i &+= 1
        }
        return nil
    }

    private static func parseMetaTag(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        into tags: inout [String: String]
    ) {
        var propertyVal: String?
        var nameVal: String?
        var contentVal: String?
        var valueVal: String?

        scanAttributes(buf, start: start, end: end) { nameStart, nameEnd, valStart, valEnd in
            let len = nameEnd - nameStart
            guard len >= 4 && len <= 8 else { return }
            let val = clean(String(decoding: buf[valStart..<valEnd], as: UTF8.self))
            guard !val.isEmpty else { return }
            if len == 8 && eqCI(buf, nameStart, "property") && propertyVal == nil {
                propertyVal = val
            } else if len == 4 && eqCI(buf, nameStart, "name") && nameVal == nil {
                nameVal = val
            } else if len == 7 && eqCI(buf, nameStart, "content") && contentVal == nil {
                contentVal = val
            } else if len == 5 && eqCI(buf, nameStart, "value") && valueVal == nil {
                valueVal = val
            }
        }

        guard let key = (propertyVal ?? nameVal)?.lowercased(),
              let content = contentVal ?? valueVal,
              tags[key] == nil
        else { return }
        tags[key] = content
    }

    private static func parseLinkIcon(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> String? {
        var relVal: String?
        var hrefVal: String?
        scanAttributes(buf, start: start, end: end) { nameStart, nameEnd, valStart, valEnd in
            let len = nameEnd - nameStart
            if len == 3 && eqCI(buf, nameStart, "rel") && relVal == nil {
                relVal = clean(String(decoding: buf[valStart..<valEnd], as: UTF8.self))
            } else if len == 4 && eqCI(buf, nameStart, "href") && hrefVal == nil {
                hrefVal = clean(String(decoding: buf[valStart..<valEnd], as: UTF8.self))
            }
        }
        guard let rel = relVal?.lowercased(), !rel.isEmpty,
              rel.split(separator: " ").contains(where: { iconRels.contains(String($0)) }),
              let href = hrefVal, !href.isEmpty
        else { return nil }
        return href
    }

    private static func scanAttributes(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        _ visit: (Int, Int, Int, Int) -> Void
    ) {
        var i = start
        while i < end {
            while i < end, isAttrSep(buf[i]) { i &+= 1 }
            let nameStart = i
            while i < end, !isAttrSep(buf[i]) && buf[i] != 0x3D { i &+= 1 }
            let nameEnd = i
            while i < end, isAttrWS(buf[i]) { i &+= 1 }
            guard i < end, buf[i] == 0x3D else { continue } // '='
            i &+= 1
            while i < end, isAttrWS(buf[i]) { i &+= 1 }
            guard i < end else { break }
            let valStart: Int
            let valEnd: Int
            if buf[i] == 0x22 || buf[i] == 0x27 {
                let q = buf[i]
                i &+= 1
                valStart = i
                while i < end, buf[i] != q { i &+= 1 }
                valEnd = i
                if i < end { i &+= 1 }
            } else {
                valStart = i
                while i < end, !isAttrWS(buf[i]) && buf[i] != 0x3E { i &+= 1 }
                valEnd = i
            }
            if nameEnd > nameStart {
                visit(nameStart, nameEnd, valStart, valEnd)
            }
        }
    }

    @inline(__always)
    private static func isAttrWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
    }

    @inline(__always)
    private static func isAttrSep(_ b: UInt8) -> Bool {
        isAttrWS(b) || b == 0x2F
    }

    @inline(__always)
    private static func eqCI(_ buf: UnsafeBufferPointer<UInt8>, _ start: Int, _ lit: StaticString) -> Bool {
        let len = lit.utf8CodeUnitCount
        return lit.withUTF8Buffer { l in
            for j in 0..<len where (buf[start &+ j] | 0x20) != l[j] { return false }
            return true
        }
    }

    // MARK: - Values

    private static func clean(_ value: String) -> String {
        // Collapse whitespace runs without regex overhead.
        var collapsed = ""
        collapsed.reserveCapacity(min(value.utf8.count, maxFieldLength + 16))
        var inWS = true
        for scalar in value.unicodeScalars {
            if scalar.properties.isWhitespace {
                if !inWS {
                    collapsed.append(" ")
                    inWS = true
                }
            } else {
                collapsed.unicodeScalars.append(scalar)
                inWS = false
            }
        }
        if collapsed.last == " " { collapsed.removeLast() }
        let decoded = HTMLEntities.decode(collapsed)
        return decoded.count <= maxFieldLength
            ? decoded
            : String(decoded.prefix(maxFieldLength)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func absolute(_ raw: String, against baseURL: URL) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = value.hasPrefix("//")
            ? URL(string: "\(baseURL.scheme ?? "https"):\(value)")
            : URL(string: value, relativeTo: baseURL)?.absoluteURL
        guard let resolved, let scheme = resolved.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return resolved
    }
}

private extension Dictionary where Key == String, Value == String {
    func value(forAny keys: [String]) -> String? {
        keys.lazy.compactMap { self[$0] }.first { !$0.isEmpty }
    }
}

/// Not `NSAttributedString(html:)`: it is a WebKit round trip that must run on the main thread.
enum HTMLEntities {
    static func decode(_ value: String) -> String {
        guard value.utf8.contains(0x26) else { return value }
        var copy = value
        return copy.withUTF8 { buf in
            let n = buf.count
            var out: [UInt8] = []
            out.reserveCapacity(n)
            var i = 0
            var runStart = 0
            while i < n {
                if buf[i] == 0x26 { // '&'
                    let horizon = min(i &+ 12, n)
                    var semi = i &+ 1
                    while semi < horizon, buf[semi] != 0x3B { semi &+= 1 }
                    if semi < horizon, let decoded = decodeEntity(buf, start: i &+ 1, end: semi) {
                        if runStart < i { out.append(contentsOf: buf[runStart..<i]) }
                        out.append(contentsOf: decoded)
                        i = semi &+ 1
                        runStart = i
                        continue
                    }
                }
                i &+= 1
            }
            if runStart < n { out.append(contentsOf: buf[runStart..<n]) }
            return String(decoding: out, as: UTF8.self)
        }
    }

    private static func decodeEntity(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> [UInt8]? {
        let len = end - start
        guard len >= 2 else { return nil }
        if buf[start] == 0x23 { // '#'
            var p = start &+ 1
            let isHex = p < end && (buf[p] == 0x78 || buf[p] == 0x58)
            if isHex { p &+= 1 }
            guard p < end else { return nil }
            var code: UInt32 = 0
            while p < end {
                let c = buf[p]
                let digit: UInt32
                if c >= 0x30 && c <= 0x39 { digit = UInt32(c - 0x30) }
                else if isHex && c >= 0x61 && c <= 0x66 { digit = UInt32(c - 0x61 + 10) }
                else if isHex && c >= 0x41 && c <= 0x46 { digit = UInt32(c - 0x41 + 10) }
                else { return nil }
                code = code &* (isHex ? 16 : 10) &+ digit
                if code > 0x10FFFF { return nil }
                p &+= 1
            }
            guard let scalar = Unicode.Scalar(code) else { return nil }
            return Array(scalar.utf8)
        }
        let name = String(decoding: buf[start..<end], as: UTF8.self)
        switch name {
        case "amp": return [0x26]
        case "lt": return [0x3C]
        case "gt": return [0x3E]
        case "quot": return [0x22]
        case "apos": return [0x27]
        case "nbsp": return [0x20]
        case "mdash": return Array("—".utf8)
        case "ndash": return Array("–".utf8)
        case "hellip": return Array("…".utf8)
        case "rsquo": return Array("’".utf8)
        case "lsquo": return Array("‘".utf8)
        case "ldquo": return Array("“".utf8)
        case "rdquo": return Array("”".utf8)
        default: return nil
        }
    }
}
