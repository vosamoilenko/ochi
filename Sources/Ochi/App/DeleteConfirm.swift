import Foundation

enum DeleteConfirm {
    static func required(forTargetCount count: Int, undoAvailable: Bool) -> Bool {
        count > 1 && !undoAvailable
    }

    /// While a question is pending, a tap-driven panel swallows Return and Esc system-wide, so it must expire.
    static let expiry: Duration = .seconds(10)
}
