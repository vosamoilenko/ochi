import Foundation

/// Only images are pruned, and by size: every other kind is a few hundred bytes a row, so history is kept.
enum Retention {
    static let defaultImageBudget = bytes(gigabytes: Preferences.defaultImageStorageGB)

    static func bytes(gigabytes: Int) -> Int64 { Int64(gigabytes) * 1_000_000_000 }

    /// The newest image always survives, even when it alone is over the budget.
    static func idsToPrune(_ images: [Row], budget: Int64) -> Set<UUID> {
        var total: Int64 = 0
        var nonFavCount = 0
        var isDescending = true
        var lastDate = Date.distantFuture
        for row in images where !row.isFavorite {
            nonFavCount &+= 1
            total &+= row.byteSize
            if row.lastCopiedAt > lastDate { isDescending = false }
            lastDate = row.lastCopiedAt
        }
        guard nonFavCount > 1, total > budget else { return [] }

        var newestFirst: [Row] = []
        newestFirst.reserveCapacity(nonFavCount)
        for row in images where !row.isFavorite {
            newestFirst.append(row)
        }
        if !isDescending {
            newestFirst.sort { $0.lastCopiedAt > $1.lastCopiedAt }
        }
        var used: Int64 = 0
        var doomed: Set<UUID> = []
        for (index, row) in newestFirst.enumerated() {
            used &+= row.byteSize
            if index > 0, used > budget { doomed.insert(row.id) }
        }
        return doomed
    }

    struct Row: Sendable, Equatable {
        let id: UUID
        let isFavorite: Bool
        let lastCopiedAt: Date
        let byteSize: Int64
    }
}
