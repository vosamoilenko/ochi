import SwiftUI
import Testing

@testable import Ochi

@Suite struct EdgeFadeTests {
    private func settings(leading: Bool, trailing: Bool, extent: Double = 0.08) -> ShelfSettings {
        var shelf = ShelfSettings()
        shelf.fadeLeading = leading
        shelf.fadeTrailing = trailing
        shelf.fadeExtent = extent
        return shelf
    }

    @Test("an unfaded end is hard")
    func unfadedEndIsHard() {
        let shelf = settings(leading: false, trailing: false)
        let mask = shelf.edgeStops(inside: .black, outside: .clear)
        #expect(mask.count == 4)
        #expect(mask.allSatisfy { $0.color == .black })
        #expect(mask.map(\.location) == [0, 0, 1, 1])
    }

    @Test("an out-of-range extent is clamped")
    func extentIsClamped() {
        let shelf = settings(leading: true, trailing: true, extent: 99)
        let stops = shelf.edgeStops(inside: .black, outside: .clear)
        let clamped = ShelfSettings.fadeExtentRange.upperBound
        // Tolerance: `Gradient.Stop` round-trips its location through `Float`.
        #expect(abs(stops[1].location - clamped) < 1e-6)
        #expect(abs(stops[2].location - (1 - clamped)) < 1e-6)
    }
}
