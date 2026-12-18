import Foundation
import Testing

@testable import Ochi

@Suite("Undo stack") struct UndoStackTests {
    private struct Removal: UndoableRemoval, Equatable {
        let name: String
        let heldBytes: Int

        init(_ name: String, megabytes: Int = 0) {
            self.name = name
            heldBytes = megabytes * 1_000_000
        }

        var blobFilenames: Set<String> { heldBytes > 0 ? [name] : [] }
    }

    private func stack(depth: Int = Undo.defaultDepth, _ names: [Removal] = []) -> UndoStack<Removal> {
        UndoStack(depth: depth, entries: names)
    }

    // MARK: Order

    @Test func anEmptyStackHasNothingToUndo() {
        let (after, entry) = stack().popped()
        #expect(entry == nil)
        #expect(after.isEmpty)
    }

    @Test func popTakesTheNewest() {
        let (after, entry) = stack(["a", "b", "c"].map { Removal($0) }).popped()
        #expect(entry == Removal("c"))
        #expect(after.entries.map(\.name) == ["a", "b"])
    }

    @Test func popsWalkBackInReverseOrder() {
        var current = stack(["a", "b", "c"].map { Removal($0) })
        var taken: [String] = []
        while case let (next, entry?) = current.popped() {
            taken.append(entry.name)
            current = next
        }
        #expect(taken == ["c", "b", "a"])
        #expect(current.isEmpty)
    }

    @Test func pushingAndPoppingLeaveTheReceiverAlone() {
        let original = stack([Removal("a")])
        _ = original.pushing(Removal("b"))
        _ = original.popped()
        #expect(original.entries.map(\.name) == ["a"])
    }

    // MARK: The depth bound

    @Test func depthIsClampedIntoTheBand() {
        #expect(stack(depth: 3).depth == Undo.depthRange.lowerBound)
        #expect(stack(depth: 9_999).depth == Undo.depthRange.upperBound)
        #expect(stack(depth: 250).depth == 250)
    }

    @Test func theDefaultIsTheFloorOfTheBand() {
        #expect(Undo.defaultDepth == 100)
        #expect(Undo.depthRange == 100...1000)
    }

    @Test func oldestGoesWhenDepthIsExceeded() {
        let full = (1...100).reduce(stack(depth: 100)) { $0.pushing(Removal("clip \($1)")) }
        #expect(full.entries.count == 100)
        #expect(full.entries.first == Removal("clip 1"))

        let overflowed = full.pushing(Removal("clip 101"))
        #expect(overflowed.entries.count == 100)
        #expect(overflowed.entries.first == Removal("clip 2"))
        #expect(overflowed.entries.last == Removal("clip 101"))
    }

    // MARK: The byte budget

    @Test func aStackUnderBudgetKeepsEverything() {
        let held = stack(depth: 100, (1...5).map { Removal("image \($0)", megabytes: 50) })
        #expect(held.entries.count == 5)
        #expect(held.heldBytes == 250_000_000)
    }

    @Test func budgetEvictsAheadOfTheDepthLimit() {
        let held = (1...12).reduce(stack(depth: 100)) {
            $0.pushing(Removal("image \($1)", megabytes: 50))
        }
        #expect(held.entries.count < 12)
        #expect(held.heldBytes <= Undo.byteBudget)
        #expect(held.entries.last == Removal("image 12", megabytes: 50))
    }

    @Test func theNewestEntrySurvivesEvenAloneOverBudget() {
        let huge = Removal("panorama", megabytes: 900)
        let held = stack(depth: 100).pushing(huge)
        #expect(held.entries == [huge])
        #expect(held.heldBytes > Undo.byteBudget)
    }

    @Test func anOversizeEntryClearsWhatCameBefore() {
        let held = stack(depth: 100, (1...4).map { Removal("image \($0)", megabytes: 50) })
            .pushing(Removal("panorama", megabytes: 900))
        #expect(held.entries.map(\.name) == ["panorama"])
    }

    @Test func weightlessEntriesNeverTripTheBudget() {
        let held = (1...100).reduce(stack(depth: 100)) { $0.pushing(Removal("text \($1)")) }
        #expect(held.entries.count == 100)
        #expect(held.heldBytes == 0)
        #expect(held.blobFilenames.isEmpty)
    }

    // MARK: The keep set

    @Test func theKeepSetNamesEveryHeldBlob() {
        let held = stack(depth: 100, [
            Removal("a.png", megabytes: 10),
            Removal("b.png", megabytes: 10),
            Removal("note")
        ])
        #expect(held.blobFilenames == ["a.png", "b.png"])
    }

    /// Driven at the depth floor: the initialiser clamps into `Undo.depthRange`, so a shallower
    /// depth becomes 100.
    @Test func anEvictedEntryReleasesItsBlob() {
        let full = (1...100).reduce(stack(depth: 100)) {
            $0.pushing(Removal("image \($1).png", megabytes: 1))
        }
        #expect(full.blobFilenames.contains("image 1.png"))

        let overflowed = full.pushing(Removal("newest.png", megabytes: 1))
        #expect(!overflowed.blobFilenames.contains("image 1.png"))
        #expect(overflowed.blobFilenames.contains("newest.png"))
        #expect(overflowed.blobFilenames.count == 100)
    }
}
