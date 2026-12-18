import Foundation

enum Retention {
    static let limitPerKind = 100

    static func idsToPrune(
        _ records: [Row],
        limitPerKind limit: Int = limitPerKind
    ) -> Set<UUID> {
        var doomed: Set<UUID> = []
        for kind in ClipKind.allCases {
            let candidates = records
                .filter { $0.kind == kind && !$0.isFavorite }
                .sorted { $0.lastCopiedAt > $1.lastCopiedAt }
            guard candidates.count > limit else { continue }
            doomed.formUnion(candidates.dropFirst(limit).map(\.id))
        }
        return doomed
    }

    struct Row: Sendable, Equatable {
        let id: UUID
        let kind: ClipKind
        let isFavorite: Bool
        let lastCopiedAt: Date
    }
}

extension Retention.Row {
    init(_ record: ClipRecord) {
        self.init(
            id: record.id,
            kind: record.kind,
            isFavorite: record.isFavorite,
            lastCopiedAt: record.lastCopiedAt
        )
    }
}

extension Retention {
    static func idsToPrune(
        _ records: [ClipRecord],
        limitPerKind limit: Int = limitPerKind
    ) -> Set<UUID> {
        idsToPrune(records.map(Row.init), limitPerKind: limit)
    }
}
