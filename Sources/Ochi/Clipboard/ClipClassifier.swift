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
        // Fast UTF-8 pre-check: 99% of clipboard strings do not start with http://, https://, or www.
        var copy = raw
        let pre = copy.withUTF8 { buf -> (start: Int, end: Int, needsScheme: Bool)? in
            var s = 0
            var e = buf.count
            while s < e, (buf[s] == 0x20 || buf[s] == 0x09 || buf[s] == 0x0A || buf[s] == 0x0D) { s &+= 1 }
            while e > s, (buf[e &- 1] == 0x20 || buf[e &- 1] == 0x09 || buf[e &- 1] == 0x0A || buf[e &- 1] == 0x0D) { e &-= 1 }
            let len = e - s
            guard len >= 5, len <= maxLength * 4 else { return nil }
            let b0 = buf[s] | 0x20
            let needsScheme: Bool
            if b0 == 0x68 { // 'h' -> http:// or https://
                guard len >= 8,
                      (buf[s &+ 1] | 0x20) == 0x74,
                      (buf[s &+ 2] | 0x20) == 0x74,
                      (buf[s &+ 3] | 0x20) == 0x70
                else { return nil }
                let next = buf[s &+ 4]
                if next == 0x3A {
                    guard buf[s &+ 5] == 0x2F, buf[s &+ 6] == 0x2F else { return nil }
                } else if (next | 0x20) == 0x73 {
                    guard len >= 9, buf[s &+ 5] == 0x3A, buf[s &+ 6] == 0x2F, buf[s &+ 7] == 0x2F else { return nil }
                } else {
                    return nil
                }
                needsScheme = false
            } else if b0 == 0x77 { // 'w' -> www.
                guard (buf[s &+ 1] | 0x20) == 0x77,
                      (buf[s &+ 2] | 0x20) == 0x77,
                      buf[s &+ 3] == 0x2E
                else { return nil }
                needsScheme = true
            } else {
                return nil
            }
            // Reject any embedded ASCII whitespace immediately.
            var i = s
            while i < e {
                let c = buf[i]
                if c <= 0x20 { return nil }
                i &+= 1
            }
            return (s, e, needsScheme)
        }
        guard let pre else { return nil }

        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= maxLength else { return nil }
        guard !value.contains(where: \.isWhitespace) else { return nil }

        let candidate = pre.needsScheme ? "https://" + value : value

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
        // Fast UTF-8 reject before Foundation whitespace trimming and lowercasing.
        var copy = raw
        enum QuickKind { case bareHex(String), functional, none }
        let quick = copy.withUTF8 { buf -> QuickKind in
            var s = 0
            var e = buf.count
            while s < e, (buf[s] == 0x20 || buf[s] == 0x09 || buf[s] == 0x0A || buf[s] == 0x0D) { s &+= 1 }
            while e > s, (buf[e &- 1] == 0x20 || buf[e &- 1] == 0x09 || buf[e &- 1] == 0x0A || buf[e &- 1] == 0x0D) { e &-= 1 }
            let len = e - s
            guard len >= 3, len <= 64 else { return .none }
            let b0 = buf[s]
            if b0 == 0x23 || isASCIIHex(b0) {
                if let hex = bareHexUTF8(buf, s, e) { return .bareHex(hex) }
            }
            if buf[e &- 1] == 0x29 { // ')'
                let lc = b0 | 0x20
                if lc == 0x72 || lc == 0x68 || lc == 0x6F { // r(gb), h(sl/sb/sv), o(klch/klab)
                    return .functional
                }
            }
            return .none
        }
        switch quick {
        case .bareHex(let hex): return hex
        case .none: return nil
        case .functional:
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.count <= 64 else { return nil }
            return functional(value)
        }
    }

    @inline(__always)
    private static func isASCIIHex(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }

    private static func bareHexUTF8(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> String? {
        let hadHash = buf[s] == 0x23
        let ds = hadHash ? s &+ 1 : s
        let count = e - ds
        guard count == 3 || count == 4 || count == 6 || count == 8 else { return nil }
        var hasDigit = false
        for i in ds..<e {
            let c = buf[i]
            if c >= 0x30 && c <= 0x39 {
                hasDigit = true
            } else if !((c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66)) {
                return nil
            }
        }
        if !hadHash && !hasDigit { return nil }
        var out = [UInt8]()
        out.reserveCapacity(count <= 4 ? (count * 2 + 1) : (count + 1))
        out.append(0x23) // '#'
        if count <= 4 {
            for i in ds..<e {
                let c = buf[i]
                let up = (c >= 0x61 && c <= 0x66) ? (c &- 32) : c
                out.append(up)
                out.append(up)
            }
        } else {
            for i in ds..<e {
                let c = buf[i]
                out.append((c >= 0x61 && c <= 0x66) ? (c &- 32) : c)
            }
        }
        return String(decoding: out, as: UTF8.self)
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

    private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    private static func format(_ rgb: [Int], alpha: Int) -> String? {
        guard rgb.count == 3 else { return nil }
        var bytes: [UInt8] = [
            0x23,
            hexDigits[(rgb[0] >> 4) & 0xF], hexDigits[rgb[0] & 0xF],
            hexDigits[(rgb[1] >> 4) & 0xF], hexDigits[rgb[1] & 0xF],
            hexDigits[(rgb[2] >> 4) & 0xF], hexDigits[rgb[2] & 0xF]
        ]
        if alpha != 255 {
            bytes.append(hexDigits[(alpha >> 4) & 0xF])
            bytes.append(hexDigits[alpha & 0xF])
        }
        return String(decoding: bytes, as: UTF8.self)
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
        // Fast UTF-8 pre-filter: a palette must have at least 2 color tokens (`#` or `(`) and no embedded newlines.
        var copy = raw
        let plausible = copy.withUTF8 { buf -> Bool in
            var s = 0
            var e = buf.count
            while s < e, (buf[s] == 0x20 || buf[s] == 0x09 || buf[s] == 0x0A || buf[s] == 0x0D) { s &+= 1 }
            while e > s, (buf[e &- 1] == 0x20 || buf[e &- 1] == 0x09 || buf[e &- 1] == 0x0A || buf[e &- 1] == 0x0D) { e &-= 1 }
            guard e - s >= 7, e - s <= 2000 * 4 else { return false }
            var markers = 0
            var i = s
            while i < e {
                let c = buf[i]
                if c == 0x0A || c == 0x0D { return false }
                if c == 0x23 || c == 0x28 { markers &+= 1 }
                i &+= 1
            }
            return markers >= 2
        }
        guard plausible else { return nil }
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
