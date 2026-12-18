import Foundation
import Testing

@testable import Ochi

@Suite struct TranscriptFormatterTests {
    private let segments = [
        TranscriptSegment(start: 0, text: " Hello there. "),
        TranscriptSegment(start: 12, text: "Hi."),
        TranscriptSegment(start: 3671.4, text: "Bye.")
    ]

    @Test func plainJoinsTheWordsAndNothingElse() {
        #expect(TranscriptFormatter.plain(segments) == "Hello there. Hi. Bye.")
    }

    @Test func plainDropsEmptySegmentsRatherThanDoublingSpaces() {
        let noisy = segments + [TranscriptSegment(start: 99, text: "   ")]
        #expect(TranscriptFormatter.plain(noisy) == "Hello there. Hi. Bye.")
    }
}
