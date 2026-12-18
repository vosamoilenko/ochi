import Foundation

enum PasteHint: Equatable {
    case needsAccessibility
    case contentGone

    var message: String {
        switch self {
        case .needsAccessibility: "Copied. Allow Accessibility to paste automatically."
        case .contentGone: "That file is no longer there."
        }
    }

    var actionLabel: String? {
        switch self {
        case .needsAccessibility: "Open Settings"
        case .contentGone: nil
        }
    }
}
