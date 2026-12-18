import Foundation

struct ClipVariant: Equatable, Sendable, Identifiable {
    let id: String
    let label: String
}

enum VariantMove: Equatable {
    case previous
    case next
}
