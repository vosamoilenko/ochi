import Foundation

struct CodeSettings: Codable, Equatable, Sendable {
    enum Sensitivity: String, Codable, CaseIterable, Sendable, Identifiable {
        case strict
        case balanced
        case loose

        var id: String { rawValue }

        var label: String {
            switch self {
            case .strict: "Strict"
            case .balanced: "Balanced"
            case .loose: "Loose"
            }
        }

        var tuning: CodeHeuristic.Tuning {
            switch self {
            case .strict: .strict
            case .balanced: .balanced
            case .loose: .loose
            }
        }

        var detail: String {
            switch self {
            case .strict: "Multi-line only, two thirds of the lines structural."
            case .balanced: "Half the lines structural. One sentence vetoes the clip."
            case .loose: "A third of the lines is enough. Sentences no longer veto."
            }
        }
    }

    var isEnabled = true
    var sensitivity: Sensitivity = .balanced

    var tuning: CodeHeuristic.Tuning { sensitivity.tuning }

    // MARK: Codable

    init() {}

    /// Every key optional: the synthesized decoder is all-or-nothing, and one added field would reset the rest.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = CodeSettings()
        isEnabled = (try? container.decode(Bool.self, forKey: .isEnabled)) ?? defaults.isEnabled
        sensitivity = (try? container.decode(Sensitivity.self, forKey: .sensitivity))
            ?? defaults.sensitivity
    }
}
