import CoreGraphics

enum PullIntent: Equatable {
    case none
    case favorite
    case delete

    static func resolve(
        _ offset: CGFloat,
        threshold: CGFloat = Token.Metric.pullThreshold
    ) -> PullIntent {
        if offset <= -threshold { return .favorite }
        if offset >= threshold { return .delete }
        return .none
    }

    static func resisted(
        _ translation: CGFloat,
        threshold: CGFloat = Token.Metric.pullThreshold
    ) -> CGFloat {
        guard abs(translation) > threshold else { return translation }
        let overshoot = min((abs(translation) - threshold) / 3, threshold)
        return (threshold + overshoot) * (translation < 0 ? -1 : 1)
    }

    static func progress(
        _ offset: CGFloat,
        threshold: CGFloat = Token.Metric.pullThreshold
    ) -> CGFloat {
        min(1, abs(offset) / threshold)
    }

    static func isClick(
        dx: CGFloat,
        dy: CGFloat,
        slop: CGFloat = Token.Metric.pressSlop
    ) -> Bool {
        max(abs(dx), abs(dy)) <= slop
    }
}

struct PullGlyph: Equatable {
    enum Kind: Equatable {
        case delete
        case favorite
        case unfavorite
        case locked
    }

    let kind: Kind
    let count: Int

    static func resolve(
        pull: CGFloat,
        targetCount: Int,
        unfavoritedCount: Int
    ) -> PullGlyph? {
        guard pull != 0 else { return nil }
        guard pull < 0 else {
            guard unfavoritedCount > 0 else {
                return PullGlyph(kind: .locked, count: targetCount)
            }
            return PullGlyph(kind: .delete, count: unfavoritedCount)
        }
        return PullGlyph(
            kind: unfavoritedCount > 0 ? .favorite : .unfavorite,
            count: targetCount
        )
    }
}
