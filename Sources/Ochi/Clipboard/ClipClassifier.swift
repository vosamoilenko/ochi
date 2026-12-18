import Foundation

enum ClipPayload: Equatable, Sendable {
    case file(names: [String], urls: [URL], byteSize: Int64)
    case image(data: Data, type: String)
    case color(hex: String, source: String? = nil)
    case link(url: String)
    case text(String)

    var kind: ClipKind {
        switch self {
        case .file: .file
        case .image: .image
        case .color: .color
        case .link: .link
        case .text: .text
        }
    }
}

enum ClipClassifier {
    static func classify(_ snapshot: PasteboardSnapshot) -> ClipPayload? {
        guard !snapshot.isConcealed, !snapshot.isEmpty else { return nil }
        return ClipTypes.probes.lazy.compactMap { $0.payload(from: snapshot) }.first
    }
}

enum LinkParser {
    private static let maxLength = 2000

    static func url(from raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= maxLength else { return nil }
        guard !value.contains(where: \.isWhitespace) else { return nil }

        let candidate = value.lowercased().hasPrefix("www.") ? "https://" + value : value

        guard var components = URLComponents(string: candidate) else { return nil }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(), isPlausibleHost(host)
        else { return nil }

        components.scheme = scheme
        components.host = host
        return components.url?.absoluteString
    }

    private static func isPlausibleHost(_ host: String) -> Bool {
        if host == "localhost" { return true }
        let labels = host.split(separator: ".")
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2 else { return false }
        return tld.allSatisfy(\.isLetter)
    }

    static func host(of urlString: String) -> String? {
        guard let host = URL(string: urlString)?.host() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

enum ColorParser {
    static func hex(from raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 64, not 32: the app writes `oklab(51.1% 0.0279 -0.2284 / 0.8)` at 33 characters and must read its own output back.
        guard value.count <= 64 else { return nil }
        return bareHex(value) ?? functional(value)
    }

    // MARK: Hex

    private static func bareHex(_ value: String) -> String? {
        let hadHash = value.hasPrefix("#")
        let digits = hadHash ? String(value.dropFirst()) : value
        guard digits.allSatisfy(\.isHexDigit) else { return nil }

        // Without a `#`, words like "facade" are valid hex, so require a digit.
        if !hadHash, !digits.contains(where: \.isNumber) { return nil }

        switch digits.count {
        case 3, 4:
            let expanded = digits.flatMap { [$0, $0] }
            return "#" + String(expanded).uppercased()
        case 6, 8:
            return "#" + digits.uppercased()
        default:
            return nil
        }
    }

    // MARK: rgb() / rgba() / hsl() / hsla() / hsb() / hsba() / oklch() / oklab()
    // Keep this list equal to what `ColorFormat` writes: a notation the app pastes but cannot read back files a text clip.

    private static func functional(_ value: String) -> String? {
        let lower = value.lowercased()
        guard let open = lower.firstIndex(of: "("), lower.hasSuffix(")") else { return nil }
        let function = String(lower[lower.startIndex..<open])
        let body = String(lower[lower.index(after: open)..<lower.index(before: lower.endIndex)])
        let parts = body
            .replacingOccurrences(of: "/", with: " ")
            .split(whereSeparator: { $0 == "," || $0 == " " })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard parts.count == 3 || parts.count == 4 else { return nil }

        let alpha = parts.count == 4 ? channel(parts[3], scale: 1) : 255

        switch function {
        case "rgb", "rgba":
            let rgb = parts.prefix(3).map { channel($0, scale: 255) }
            guard let alpha, rgb.allSatisfy({ $0 != nil }) else { return nil }
            return format(rgb.compactMap { $0 }, alpha: alpha)
        case "hsl", "hsla":
            guard let h = degrees(parts[0]), let s = percent(parts[1]), let l = percent(parts[2]),
                  let alpha
            else { return nil }
            return format(hslToRGB(h: h, s: s, l: l), alpha: alpha)
        case "hsb", "hsba", "hsv", "hsva":
            guard let h = degrees(parts[0]), let s = percent(parts[1]), let b = percent(parts[2]),
                  let alpha
            else { return nil }
            return format(ColorSpace.rgb(h: h, s: s, b: b), alpha: alpha)
        case "oklch":
            guard let l = lightness(parts[0]), let c = Double(parts[1]), let h = degrees(parts[2]),
                  let alpha
            else { return nil }
            return format(ColorSpace.rgb(l: l, c: c, h: h), alpha: alpha)
        case "oklab":
            guard let l = lightness(parts[0]), let a = axis(parts[1]), let b = axis(parts[2]),
                  let alpha
            else { return nil }
            return format(ColorSpace.rgb(l: l, a: a, b: b), alpha: alpha)
        default:
            return nil
        }
    }

    private static func degrees(_ raw: String) -> Double? {
        Double(raw.replacingOccurrences(of: "deg", with: ""))
    }

    /// The bare form is already 0...1 and must not be divided again.
    private static func lightness(_ raw: String) -> Double? {
        raw.hasSuffix("%") ? Double(raw.dropLast()).map { $0 / 100 } : Double(raw)
    }

    /// `100%` on an OKLab `a`/`b` axis means 0.4 by the spec, not 1.
    private static func axis(_ raw: String) -> Double? {
        raw.hasSuffix("%") ? Double(raw.dropLast()).map { $0 / 100 * 0.4 } : Double(raw)
    }

    private static func channel(_ raw: String, scale: Double) -> Int? {
        let number: Double?
        if raw.hasSuffix("%") {
            number = Double(raw.dropLast()).map { $0 / 100 * scale }
        } else {
            number = Double(raw).map { scale == 1 ? $0 * 255 : $0 }
        }
        guard let number else { return nil }
        return Int(number.rounded().clamped(to: 0...255))
    }

    private static func percent(_ raw: String) -> Double? {
        Double(raw.hasSuffix("%") ? String(raw.dropLast()) : raw).map { $0 / 100 }
    }

    private static func format(_ rgb: [Int], alpha: Int) -> String? {
        guard rgb.count == 3 else { return nil }
        let base = String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
        return alpha == 255 ? base : base + String(format: "%02X", alpha)
    }

    private static func hslToRGB(h: Double, s: Double, l: Double) -> [Int] {
        let hue = h.truncatingRemainder(dividingBy: 360) / 360
        let saturation = s.clamped(to: 0...1)
        let lightness = l.clamped(to: 0...1)
        guard saturation > 0 else {
            let grey = Int((lightness * 255).rounded())
            return [grey, grey, grey]
        }
        let q = lightness < 0.5
            ? lightness * (1 + saturation)
            : lightness + saturation - lightness * saturation
        let p = 2 * lightness - q
        return [hue + 1.0 / 3, hue, hue - 1.0 / 3].map { component in
            Int((hueToChannel(p: p, q: q, t: component) * 255).rounded())
        }
    }

    private static func hueToChannel(p: Double, q: Double, t: Double) -> Double {
        var t = t
        if t < 0 { t += 1 }
        if t > 1 { t -= 1 }
        if t < 1.0 / 6 { return p + (q - p) * 6 * t }
        if t < 1.0 / 2 { return q }
        if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
        return p
    }

    // MARK: - Palettes

    struct Token: Equatable, Sendable {
        let range: Range<String.Index>
        let hex: String
    }

    static func tokens(in text: String) -> [Token] {
        var found: [Token] = []
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "#" {
                let start = index
                var end = text.index(after: index)
                while end < text.endIndex, text[end].isHexDigit { end = text.index(after: end) }
                if let hex = bareHex(String(text[start..<end])) {
                    found.append(Token(range: start..<end, hex: hex))
                }
                index = end
                continue
            }
            guard text[index].isLetter else {
                index = text.index(after: index)
                continue
            }
            let start = index
            var end = index
            while end < text.endIndex, text[end].isLetter { end = text.index(after: end) }
            let name = text[start..<end].lowercased()
            guard functionNames.contains(name), end < text.endIndex, text[end] == "(",
                  let close = text[end...].firstIndex(of: ")")
            else {
                index = end
                continue
            }
            let after = text.index(after: close)
            if let hex = functional(String(text[start..<after])) {
                found.append(Token(range: start..<after, hex: hex))
            }
            index = after
        }
        return found
    }

    /// `ColorProbe` runs ahead of `TextProbe`, so anything accepted here stops being a text clip.
    /// Distinct unrecognised words, not occurrences: syntax like `calc` repeats, prose does not.
    static func palette(from raw: String) -> [Token]? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= 2000, !value.contains(where: \.isNewline) else { return nil }
        let found = tokens(in: value)
        guard found.count >= 2 else { return nil }

        var residue = value
        // Back to front, so the earlier ranges stay valid as the later ones are cut out.
        for token in found.reversed() { residue.removeSubrange(token.range) }
        let unknown = Set(
            residue
                .split(whereSeparator: { !$0.isLetter })
                .map { $0.lowercased() }
                .filter { $0.count >= 2 && !paletteWords.contains($0) }
        )
        return unknown.count <= 2 ? found : nil
    }

    static func rewrite(_ text: String, in format: ColorFormat) -> String {
        var result = text
        for token in tokens(in: text).reversed() {
            guard let replacement = format.string(fromHex: token.hex) else { continue }
            result.replaceSubrange(token.range, with: replacement)
        }
        return result
    }

    /// Keep in step with the names `functional` switches on.
    private static let functionNames: Set<String> = [
        "rgb", "rgba", "hsl", "hsla", "hsb", "hsba", "hsv", "hsva", "oklch", "oklab"
    ]

    private static let paletteWords: Set<String> = [
        "background", "image", "linear", "radial", "conic", "repeating", "gradient", "gradients",
        "color", "colors", "colour", "colours", "stop", "stops", "palette",
        "deg", "turn", "rad", "grad", "px", "em", "rem", "calc", "min", "max", "clamp",
        "to", "at", "in", "from", "via", "top", "bottom", "left", "right", "center", "centre",
        "circle", "ellipse", "closest", "farthest", "side", "corner",
        "srgb", "oklch", "oklab", "hsl", "lab", "lch", "hue", "shorter", "longer",
        "increasing", "decreasing", "transparent", "none", "var", "style", "css"
    ]
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
