import Foundation

enum AddressParser {
    static let maxLength = 300

    static let minimumCoverage = 0.5

    static func candidate(in raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= maxLength else { return nil }
        // `NSDataDetector` does not match an all-lowercase address, so a miss is retried on a capitalised copy.
        return match(in: value) ?? match(in: value.capitalized)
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
