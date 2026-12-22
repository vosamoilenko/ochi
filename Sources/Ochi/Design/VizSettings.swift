import SwiftUI

enum VizIndicator: String, Codable, Sendable, CaseIterable, Identifiable {
    case exposure
    case eyes
    case waveform

    var id: String { rawValue }

    var title: String {
        switch self {
        case .exposure: "Exposure"
        case .eyes: "Eyes"
        case .waveform: "Waveform"
        }
    }
}

struct VizSettings: Codable, Equatable, Sendable {
    var isEnabled = true
    var showsLiveTranscript = true
    var indicator: VizIndicator = .exposure
    var palette: VizPaletteKind = .notch
    var grain: Double = 0
    var height: Double = 26
    var amp: Double = 0.8
    var thickness: Double = 0.45
    var glow: Double = 0.4
    var speed: Double = 1.0
    var gain: Double = 1.0

    // MARK: Codable

    init() {}

    /// Every key optional: the synthesized decoder is all-or-nothing, so a new field would reset every stored value.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func stored<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decode(T.self, forKey: key)) ?? fallback
        }
        let defaults = VizSettings()
        isEnabled = stored(.isEnabled, defaults.isEnabled)
        showsLiveTranscript = stored(.showsLiveTranscript, defaults.showsLiveTranscript)
        indicator = stored(.indicator, defaults.indicator)
        palette = stored(.palette, defaults.palette)
        grain = stored(.grain, defaults.grain)
        height = stored(.height, defaults.height)
        amp = stored(.amp, defaults.amp)
        thickness = stored(.thickness, defaults.thickness)
        glow = stored(.glow, defaults.glow)
        speed = stored(.speed, defaults.speed)
        gain = stored(.gain, defaults.gain)
    }

    // MARK: Clamping

    var clamped: VizSettings {
        var copy = self
        copy.height = Self.heightRange.clamp(height)
        copy.amp = Self.ampRange.clamp(amp)
        copy.thickness = Self.thicknessRange.clamp(thickness)
        copy.glow = Self.glowRange.clamp(glow)
        copy.speed = Self.speedRange.clamp(speed)
        copy.gain = Self.gainRange.clamp(gain)
        copy.grain = Self.grainRange.clamp(grain)
        return copy
    }

    // MARK: Bands

    static let heightRange: ClosedRange<Double> = 14...60
    static let ampRange: ClosedRange<Double> = 0.2...1.0
    static let thicknessRange: ClosedRange<Double> = 0...1
    static let glowRange: ClosedRange<Double> = 0...0.95
    static let speedRange: ClosedRange<Double> = 0.5...2
    static let gainRange: ClosedRange<Double> = 0.5...3
    static let grainRange: ClosedRange<Double> = 0...0.7
}
