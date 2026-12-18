import Foundation

struct VaultInventoryEntry: Sendable, Equatable, Identifiable {
    var entry: VaultEntry

    var clipID: UUID?

    var mask: String?
    var sourceBundleID: String?

    var isOrphan: Bool { clipID == nil }

    var id: String { entry.ref }
}
