import Foundation

enum AddressParser {
    static let maxLength = 300

    static let minimumCoverage = 0.5

    static func candidate(in raw: String) -> String? {
        var copy = raw
        let check = copy.withUTF8 { buf -> (plausible: Bool, hasLowerWordStart: Bool) in
            var s = 0
            var e = buf.count
            while s < e, (buf[s] == 0x20 || buf[s] == 0x09 || buf[s] == 0x0A || buf[s] == 0x0D) { s &+= 1 }
            while e > s, (buf[e &- 1] == 0x20 || buf[e &- 1] == 0x09 || buf[e &- 1] == 0x0A || buf[e &- 1] == 0x0D) { e &-= 1 }
            let len = e - s
            guard len >= 5, len <= maxLength * 4 else { return (false, false) }

            var hasSpace = false
            var hasDigitOrComma = false
            var hasLowerWordStart = false
            var atWordStart = true
            var i = s
            while i < e {
                let b = buf[i]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                    hasSpace = true
                    atWordStart = true
                } else {
                    // Reject URLs and code syntax immediately before touching NSDataDetector.
                    if b == 0x7B || b == 0x7D || b == 0x3B || b == 0x3D { return (false, false) }
                    if b == 0x3A && i + 2 < e && buf[i &+ 1] == 0x2F && buf[i &+ 2] == 0x2F { return (false, false) }
                    if (b >= 0x30 && b <= 0x39) || b == 0x2C { hasDigitOrComma = true }
                    if atWordStart && b >= 0x61 && b <= 0x7A { hasLowerWordStart = true }
                    atWordStart = (b == 0x2C || b == 0x2D || b == 0x2F)
                }
                i &+= 1
            }
            return (hasSpace && hasDigitOrComma, hasLowerWordStart)
        }
        guard check.plausible else { return nil }

        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= maxLength else { return nil }
        if let hit = match(in: value) { return hit }
        // `NSDataDetector` does not match an all-lowercase address, so a miss is retried on a capitalised copy
        // only when at least one word actually starts lowercase.
        guard check.hasLowerWordStart else { return nil }
        return match(in: value.capitalized)
    }

    private static func match(in value: String) -> String? {
        guard let detector = Self.detector else { return nil }

        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = detector.firstMatch(in: value, range: range),
              let components = match.addressComponents,
              isStructured(components),
              let matched = Range(match.range, in: value)
        else { return nil }

        let text = String(value[matched])
        guard Double(text.count) >= Double(value.count) * minimumCoverage else { return nil }
        return text
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue)

    private static func isStructured(_ components: [NSTextCheckingKey: String]) -> Bool {
        if components[.street] != nil { return true }
        guard components[.city] != nil else { return false }
        return components[.state] != nil || components[.zip] != nil
    }
}

struct ResolvedAddress: Sendable, Equatable, Codable {
    var title: String
    var subtitle: String
    var latitude: Double
    var longitude: Double
}
