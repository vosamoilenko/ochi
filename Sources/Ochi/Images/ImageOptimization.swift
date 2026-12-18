import Foundation

enum ImageFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case jpeg
    case heic
    case webp

    var id: String { rawValue }

    var label: String {
        switch self {
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        case .webp: "WebP"
        }
    }
}

/// Identity is a UUID: two rows may be the same format at the same quality mid-edit.
struct ImageOptimization: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var format: ImageFormat
    var quality: Double

    init(id: UUID = UUID(), format: ImageFormat, quality: Double) {
        self.id = id
        self.format = format
        self.quality = quality
    }

    var label: String { "\(format.label) \(Int((quality * 100).rounded()))%" }

    /// No prefix needed: reserved ids are dotted names like `text.original`, which no UUID parses as.
    var variantID: String { id.uuidString }

    static func optimizationID(for variantID: String) -> UUID? {
        UUID(uuidString: variantID)
    }

    static let qualityRange: ClosedRange<Double> = 0.1...1.0

    static var defaults: [ImageOptimization] {
        [
            ImageOptimization(format: .jpeg, quality: 0.8),
            ImageOptimization(format: .webp, quality: 0.8),
            ImageOptimization(format: .heic, quality: 0.8)
        ]
    }

    static func clamped(_ optimizations: [ImageOptimization]) -> [ImageOptimization] {
        optimizations.map {
            ImageOptimization(
                id: $0.id,
                format: $0.format,
                quality: min(max($0.quality, qualityRange.lowerBound), qualityRange.upperBound)
            )
        }
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case id, format, quality
    }

    /// Every key optional: the synthesized decoder is all-or-nothing, so a later field would empty every stored list.
    /// An unknown `format` decodes as `.jpeg` for the same reason.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        format = (try? container.decode(ImageFormat.self, forKey: .format)) ?? .jpeg
        quality = (try? container.decode(Double.self, forKey: .quality)) ?? 0.8
    }
}
