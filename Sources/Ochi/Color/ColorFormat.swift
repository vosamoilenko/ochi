import Foundation

struct RGBA: Equatable, Sendable {
    var red: Int
    var green: Int
    var blue: Int
    var alpha: Double = 1

    var isOpaque: Bool { alpha >= 1 }

    init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6 || digits.count == 8,
              let value = UInt32(digits, radix: 16)
        else { return nil }
        let rgb = digits.count == 8 ? value >> 8 : value
        red = Int((rgb >> 16) & 0xFF)
        green = Int((rgb >> 8) & 0xFF)
        blue = Int(rgb & 0xFF)
        alpha = digits.count == 8 ? Double(value & 0xFF) / 255 : 1
    }

    var unit: (r: Double, g: Double, b: Double) {
        (Double(red) / 255, Double(green) / 255, Double(blue) / 255)
    }
}

enum ColorFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case hex
    case rgb
    case hsl
    case hsb
    case oklch
    case oklab

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hex: "Hex"
        case .rgb: "RGB"
        case .hsl: "HSL"
        case .hsb: "HSB"
        case .oklch: "OKLCH"
        case .oklab: "OKLab"
        }
    }

    var next: ColorFormat {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + 1) % all.count]
    }

    func string(fromHex hex: String) -> String? {
        RGBA(hex: hex).map(string(for:))
    }

    func string(for color: RGBA) -> String {
        switch self {
        case .hex:
            return hexString(color)
        case .rgb:
            let body = "\(color.red), \(color.green), \(color.blue)"
            return color.isOpaque
                ? "rgb(\(body))"
                : "rgba(\(body), \(decimal(color.alpha, places: 2)))"
        case .hsl:
            let hsl = ColorSpace.hsl(color)
            let body = "\(round0(hsl.h)), \(percent(hsl.s)), \(percent(hsl.l))"
            return color.isOpaque
                ? "hsl(\(body))"
                : "hsla(\(body), \(decimal(color.alpha, places: 2)))"
        case .hsb:
            let hsb = ColorSpace.hsb(color)
            let body = "\(round0(hsb.h)), \(percent(hsb.s)), \(percent(hsb.b))"
            return color.isOpaque
                ? "hsb(\(body))"
                : "hsba(\(body), \(decimal(color.alpha, places: 2)))"
        // Four decimals, not three: at three, `#4F46E5` came back from its own `oklab()` string four bytes off and filed a second row.
        case .oklch:
            let lch = ColorSpace.oklch(color)
            let body = "\(percent1(lch.l)) \(decimal(lch.c, places: 4)) \(decimal(lch.h, places: 1))"
            return wrap("oklch", body, alpha: color.alpha)
        case .oklab:
            let lab = ColorSpace.oklab(color)
            let body = "\(percent1(lab.l)) \(decimal(lab.a, places: 4)) \(decimal(lab.b, places: 4))"
            return wrap("oklab", body, alpha: color.alpha)
        }
    }

    // MARK: Formatting

    private func hexString(_ color: RGBA) -> String {
        let base = String(format: "#%02X%02X%02X", color.red, color.green, color.blue)
        guard !color.isOpaque else { return base }
        return base + String(format: "%02X", Int((color.alpha * 255).rounded()))
    }

    private func wrap(_ function: String, _ body: String, alpha: Double) -> String {
        let tail = alpha >= 1 ? "" : " / \(decimal(alpha, places: 2))"
        return "\(function)(\(body)\(tail))"
    }

    private func decimal(_ value: Double, places: Int) -> String {
        let text = String(format: "%.\(places)f", value)
        guard text.contains(".") else { return text }
        let trimmed = text.reversed().drop { $0 == "0" }.drop { $0 == "." }
        let result = String(trimmed.reversed())
        // An OKLab channel that rounded to nothing prints `0`, not `-0`.
        return result.isEmpty || result == "-" || result == "-0" ? "0" : result
    }

    private func round0(_ value: Double) -> String { decimal(value, places: 0) }

    private func percent(_ unit: Double) -> String { "\(Int((unit * 100).rounded()))%" }

    private func percent1(_ unit: Double) -> String { "\(decimal(unit * 100, places: 1))%" }
}

enum ColorSpace {
    // MARK: HSL / HSB

    static func hsl(_ color: RGBA) -> (h: Double, s: Double, l: Double) {
        let (max, min, hue) = extent(color)
        let lightness = (max + min) / 2
        let chroma = max - min
        guard chroma > 0 else { return (0, 0, lightness) }
        let saturation = chroma / (1 - abs(2 * lightness - 1))
        return (hue, saturation.clampedUnit, lightness)
    }

    static func hsb(_ color: RGBA) -> (h: Double, s: Double, b: Double) {
        let (max, min, hue) = extent(color)
        guard max > 0 else { return (0, 0, 0) }
        return (hue, (max - min) / max, max)
    }

    private static func extent(_ color: RGBA) -> (max: Double, min: Double, hue: Double) {
        let (r, g, b) = color.unit
        let high = Swift.max(r, g, b)
        let low = Swift.min(r, g, b)
        let chroma = high - low
        guard chroma > 0 else { return (high, low, 0) }
        let hue: Double = switch high {
        case r: (g - b) / chroma
        case g: (b - r) / chroma + 2
        default: (r - g) / chroma + 4
        }
        return (high, low, (hue * 60).truncatingRemainder(dividingBy: 360).positiveDegrees)
    }

    // MARK: OKLab / OKLch

    /// Björn Ottosson's published OKLab matrices. They encode the sRGB primaries; do not edit.
    static func oklab(_ color: RGBA) -> (l: Double, a: Double, b: Double) {
        let (sr, sg, sb) = color.unit
        let r = linearized(sr), g = linearized(sg), b = linearized(sb)

        let long = 0.412_221_470_8 * r + 0.536_332_536_3 * g + 0.051_445_992_9 * b
        let medium = 0.211_903_498_2 * r + 0.680_699_545_1 * g + 0.107_396_956_6 * b
        let short = 0.088_302_461_9 * r + 0.281_718_837_6 * g + 0.629_978_700_5 * b

        let l = cbrt(long), m = cbrt(medium), s = cbrt(short)

        return (
            l: 0.210_454_255_3 * l + 0.793_617_785_0 * m - 0.004_072_046_8 * s,
            a: 1.977_998_495_1 * l - 2.428_592_205_0 * m + 0.450_593_709_9 * s,
            b: 0.025_904_037_1 * l + 0.782_771_766_2 * m - 0.808_675_766_0 * s
        )
    }

    static func oklch(_ color: RGBA) -> (l: Double, c: Double, h: Double) {
        let lab = oklab(color)
        let chroma = (lab.a * lab.a + lab.b * lab.b).squareRoot()
        // The printing threshold, not an epsilon: white comes out with chroma ~2.6e-5 and an epsilon let it print a hue.
        // If the chroma prints as 0, so does the hue.
        guard chroma >= 0.000_5 else { return (lab.l, 0, 0) }
        let hue = atan2(lab.b, lab.a) * 180 / .pi
        return (lab.l, chroma, hue.positiveDegrees)
    }

    /// The linear segment near black is required; without it dark colors come out visibly wrong.
    private static func linearized(_ channel: Double) -> Double {
        channel <= 0.040_45
            ? channel / 12.92
            : pow((channel + 0.055) / 1.055, 2.4)
    }

    // MARK: Back to sRGB
    // Every notation `ColorFormat` writes needs an inverse here, or pasting it back files a text clip.

    static func rgb(h: Double, s: Double, b: Double) -> [Int] {
        let hue = h.positiveDegrees / 60
        let saturation = s.clampedUnit
        let value = b.clampedUnit
        let sector = Int(hue.rounded(.down)) % 6
        let fraction = hue - hue.rounded(.down)
        let p = value * (1 - saturation)
        let q = value * (1 - saturation * fraction)
        let t = value * (1 - saturation * (1 - fraction))
        let unit: (Double, Double, Double) = switch sector {
        case 0: (value, t, p)
        case 1: (q, value, p)
        case 2: (p, value, t)
        case 3: (p, q, value)
        case 4: (t, p, value)
        default: (value, p, q)
        }
        return bytes(unit)
    }

    static func rgb(l: Double, c: Double, h: Double) -> [Int] {
        let radians = h.positiveDegrees * .pi / 180
        return rgb(l: l, a: c * cos(radians), b: c * sin(radians))
    }

    static func rgb(l: Double, a: Double, b: Double) -> [Int] {
        let long = l + 0.396_337_777_4 * a + 0.215_803_757_3 * b
        let medium = l - 0.105_561_345_8 * a - 0.063_854_172_8 * b
        let short = l - 0.089_484_177_5 * a - 1.291_485_548_0 * b

        let L = long * long * long
        let M = medium * medium * medium
        let S = short * short * short

        return bytes((
            gammaEncoded(4.076_741_662_1 * L - 3.307_711_591_3 * M + 0.230_969_929_2 * S),
            gammaEncoded(-1.268_438_004_6 * L + 2.609_757_401_1 * M - 0.341_319_396_5 * S),
            gammaEncoded(-0.004_196_086_3 * L - 0.703_418_614_7 * M + 1.707_614_701_0 * S)
        ))
    }

    private static func gammaEncoded(_ channel: Double) -> Double {
        channel <= 0.003_130_8
            ? channel * 12.92
            : 1.055 * pow(channel, 1 / 2.4) - 0.055
    }

    private static func bytes(_ unit: (Double, Double, Double)) -> [Int] {
        [unit.0, unit.1, unit.2].map { Int(($0.clampedUnit * 255).rounded()) }
    }
}

private extension Double {
    var positiveDegrees: Double {
        let wrapped = truncatingRemainder(dividingBy: 360)
        return wrapped < 0 ? wrapped + 360 : wrapped
    }

    var clampedUnit: Double { Swift.min(Swift.max(self, 0), 1) }
}
