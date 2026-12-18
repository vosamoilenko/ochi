import CoreGraphics
import Testing

@testable import Ochi

@Suite struct CardPullTests {
    private let threshold = Token.Metric.pullThreshold

    // MARK: Direction

    @Test func downIsDeleteAndUpIsFavorite() {
        #expect(PullIntent.resolve(threshold) == .delete)
        #expect(PullIntent.resolve(-threshold) == .favorite)
    }

    @Test func aShortPullDoesNothing() {
        #expect(PullIntent.resolve(0) == .none)
        #expect(PullIntent.resolve(threshold - 1) == .none)
        #expect(PullIntent.resolve(-(threshold - 1)) == .none)
    }

    @Test func theThresholdItselfCommits() {
        #expect(PullIntent.resolve(threshold) != .none)
        #expect(PullIntent.progress(threshold) == 1)
    }

    // MARK: Resistance

    @Test func theCardTracksTheHandExactlyUpToTheThreshold() {
        #expect(PullIntent.resisted(0) == 0)
        #expect(PullIntent.resisted(10) == 10)
        #expect(PullIntent.resisted(-10) == -10)
        #expect(PullIntent.resisted(threshold) == threshold)
    }

    @Test func pastTheThresholdItTakesAThirdOfEveryFurtherPoint() {
        #expect(PullIntent.resisted(threshold + 30) == threshold + 10)
        #expect(PullIntent.resisted(-(threshold + 30)) == -(threshold + 10))
    }

    @Test func resistanceKeepsAWildDragBounded() {
        let far = PullIntent.resisted(900)
        #expect(far == threshold * 2)
        #expect(PullIntent.resolve(far) == .delete)
        #expect(PullIntent.resisted(-9000) == -threshold * 2)
    }

    @Test func theDrawnOffsetAgreesWithTheRawTranslation() {
        for raw in stride(from: -200.0, through: 200.0, by: 7.0) {
            let translation = CGFloat(raw)
            #expect(
                PullIntent.resolve(PullIntent.resisted(translation))
                    == PullIntent.resolve(translation)
            )
        }
    }

    // MARK: Progress

    @Test func progressRunsZeroToOneAndStopsThere() {
        #expect(PullIntent.progress(0) == 0)
        #expect(PullIntent.progress(threshold / 2) == 0.5)
        #expect(PullIntent.progress(threshold) == 1)
        #expect(PullIntent.progress(threshold * 9) == 1)
        #expect(PullIntent.progress(-threshold) == 1)
    }

    // MARK: Click discrimination

    @Test func aStillPressIsAClick() {
        #expect(PullIntent.isClick(dx: 0, dy: 0))
    }

    @Test func ordinaryJitterIsStillAClick() {
        #expect(PullIntent.isClick(dx: 2, dy: -2))
        #expect(PullIntent.isClick(dx: -3, dy: 3))
    }

    @Test func realMovementOnEitherAxisIsNotAClick() {
        #expect(!PullIntent.isClick(dx: 0, dy: 12))
        #expect(!PullIntent.isClick(dx: 12, dy: 0))
        #expect(!PullIntent.isClick(dx: -20, dy: 1))
    }

    @Test func thereIsDeadSpaceBetweenAClickAndACommittedPull() {
        let middle = (Token.Metric.pressSlop + threshold) / 2
        #expect(!PullIntent.isClick(dx: 0, dy: middle))
        #expect(PullIntent.resolve(PullIntent.resisted(middle)) == .none)
    }
}

@Suite("Pull glyph") struct PullGlyphTests {
    private let threshold = Token.Metric.pullThreshold

    @Test func aRestingCardShowsNothing() {
        #expect(PullGlyph.resolve(pull: 0, targetCount: 3, unfavoritedCount: 3) == nil)
    }

    @Test func aReleasedPullClearsOnlyOnceTheCardIsHome() {
        let stranded = PullGlyph.resolve(pull: threshold, targetCount: 4, unfavoritedCount: 4)
        #expect(stranded?.kind == .delete)
        #expect(stranded?.count == 4)

        #expect(PullGlyph.resolve(pull: 0, targetCount: 4, unfavoritedCount: 4) == nil)
    }

    @Test func downIsDeleteAndUpIsTheStar() {
        #expect(
            PullGlyph.resolve(pull: 10, targetCount: 1, unfavoritedCount: 1)?.kind == .delete
        )
        #expect(
            PullGlyph.resolve(pull: -10, targetCount: 1, unfavoritedCount: 1)?.kind == .favorite
        )
    }

    @Test func anAlreadyStarredSetShowsTheUnStar() {
        #expect(
            PullGlyph.resolve(pull: -10, targetCount: 3, unfavoritedCount: 0)?.kind
                == .unfavorite
        )
    }

    @Test func anEntirelyStarredSetShowsTheLockRatherThanTheTrash() {
        let glyph = PullGlyph.resolve(pull: 10, targetCount: 3, unfavoritedCount: 0)
        #expect(glyph?.kind == .locked)
        #expect(glyph?.count == 3)
    }

    @Test func aMixedSetCountsOnlyTheCardsThatWillGo() {
        let glyph = PullGlyph.resolve(pull: 10, targetCount: 9, unfavoritedCount: 7)
        #expect(glyph?.kind == .delete)
        #expect(glyph?.count == 7)
    }
}
