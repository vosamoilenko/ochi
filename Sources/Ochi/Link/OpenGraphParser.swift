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
        let meta = metaTags(in: html)

        var card = OpenGraphCard(
            title: meta.value(forAny: ["og:title", "twitter:title"]) ?? titleTag(in: html),
            siteName: meta.value(forAny: ["og:site_name", "twitter:site", "application-name"]),
            summary: meta.value(forAny: ["og:description", "twitter:description", "description"]),
            imageURL: meta
                .value(forAny: ["og:image:secure_url", "og:image", "twitter:image", "twitter:image:src"])
                .flatMap { absolute($0, against: baseURL) },
            iconURL: iconHref(in: html).flatMap { absolute($0, against: baseURL) }
        )

        if card.iconURL == nil {
            card.iconURL = URL(string: "/favicon.ico", relativeTo: baseURL)?.absoluteURL
        }
        if let siteName = card.siteName, siteName.hasPrefix("@") { card.siteName = nil }
        return card
    }

    // MARK: - Tags

    /// Both attribute orders appear in the wild, so the content is read by a second pass over the tag.
    private static func metaTags(in html: String) -> [String: String] {
        var tags: [String: String] = [:]
        for tag in matches(of: Pattern.metaTag, in: html) {
            guard let key = attribute(["property", "name"], in: tag)?.lowercased(),
                  let content = attribute(["content", "value"], in: tag),
                  tags[key] == nil
            else { continue }
            tags[key] = content
        }
        return tags
    }

    private static func titleTag(in html: String) -> String? {
        capture(Pattern.titleTag, in: html).map(clean)
    }

    private static func iconHref(in html: String) -> String? {
        for tag in matches(of: Pattern.linkTag, in: html) {
            guard let rel = attribute(["rel"], in: tag)?.lowercased(),
                  rel.split(separator: " ").contains(where: { Pattern.iconRels.contains(String($0)) }),
                  let href = attribute(["href"], in: tag)
            else { continue }
            return href
        }
        return nil
    }

    private static func attribute(_ names: [String], in tag: String) -> String? {
        for name in names {
            guard let regex = Pattern.attributes[name], let raw = capture(regex, in: tag)
            else { continue }
            let value = clean(unquote(raw))
            if !value.isEmpty { return value }
        }
        return nil
    }

    // MARK: - Regex plumbing

    private enum Pattern {
        static let metaTag = compile("<meta\\b[^>]*>")
        static let linkTag = compile("<link\\b[^>]*>")
        static let titleTag = compile("<title[^>]*>([\\s\\S]*?)</title>")
        static let iconRels: Set<String> = ["icon", "shortcut", "apple-touch-icon", "mask-icon"]

        /// Anchored after whitespace or `/` so that `data-content=` is not read as `content=`.
        static let attributes: [String: NSRegularExpression] = Dictionary(
            uniqueKeysWithValues: ["property", "name", "content", "value", "rel", "href"].map { name in
                (name, compile("(?<=[\\s/])\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)"))
            }
        )

        private static func compile(_ pattern: String) -> NSRegularExpression {
            // swiftlint:disable:next force_try
            try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        }
    }

    private static func matches(of regex: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    private static func capture(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let group = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[group])
    }

    // MARK: - Values

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == "\"" || first == "'",
              value.last == first
        else { return value }
        return String(value.dropFirst().dropLast())
    }

    private static func clean(_ value: String) -> String {
        let collapsed = value
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
    private static let named: [String: String] = [
        "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'",
        "&nbsp;": " ", "&#39;": "'", "&#x27;": "'", "&mdash;": "—", "&ndash;": "–",
        "&hellip;": "…", "&rsquo;": "’", "&lsquo;": "‘", "&ldquo;": "“", "&rdquo;": "”"
    ]

    // swiftlint:disable:next force_try
    private static let numericEscape = try! NSRegularExpression(
        pattern: "&#(x?)([0-9a-f]+);", options: .caseInsensitive
    )

    static func decode(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var result = named.reduce(value) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
        result = numeric(in: result)
        return result
    }

    private static func numeric(in value: String) -> String {
        let regex = numericEscape
        var result = value
        let range = NSRange(result.startIndex..<result.endIndex, in: result)
        for match in regex.matches(in: result, range: range).reversed() {
            guard let full = Range(match.range, in: result),
                  let prefix = Range(match.range(at: 1), in: result),
                  let digits = Range(match.range(at: 2), in: result),
                  let code = UInt32(result[digits], radix: result[prefix].isEmpty ? 10 : 16),
                  let scalar = Unicode.Scalar(code)
            else { continue }
            result.replaceSubrange(full, with: String(Character(scalar)))
        }
        return result
    }
}
