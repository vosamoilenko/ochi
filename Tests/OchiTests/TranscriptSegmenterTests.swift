import Foundation
import Testing

@testable import Ochi

@Suite struct TranscriptSegmenterTests {
    private func token(_ text: String, _ start: Double, _ end: Double) -> TimedToken {
        TimedToken(token: text, start: start, end: end)
    }

    @Test func subwordPiecesRejoinIntoWords() {
        let segments = TranscriptSegmenter.segments(from: [
            token("▁Trans", 0, 0.2),
            token("crib", 0.2, 0.3),
            token("ing", 0.3, 0.4),
            token("▁works", 0.4, 0.6)
        ])
        #expect(segments.map(\.text) == ["Transcribing works"])
        #expect(segments.first?.start == 0)
    }

    @Test func aSentenceTerminatorCutsTheSegment() {
        let segments = TranscriptSegmenter.segments(from: [
            token("▁Yes", 0, 0.2),
            token(".", 0.2, 0.25),
            token("▁Next", 1.0, 1.2),
            token("▁one", 1.2, 1.4)
        ])
        #expect(segments.map(\.text) == ["Yes.", "Next one"])
        #expect(segments.last?.start == 1.0)
    }

    @Test func aLongPauseCutsWithoutPunctuation() {
        let gap = TranscriptSegmenter.pauseCut + 0.1
        let segments = TranscriptSegmenter.segments(from: [
            token("▁one", 0, 0.2),
            token("▁two", 0.2, 0.4),
            token("▁three", 0.4 + gap, 0.6 + gap)
        ])
        #expect(segments.map(\.text) == ["one two", "three"])
    }

    @Test func anUnbrokenRunIsCutAtTheLengthCeiling() {
        let tokens = (0..<60).map { index in
            token("▁word", Double(index) * 0.5, Double(index) * 0.5 + 0.4)
        }
        let segments = TranscriptSegmenter.segments(from: tokens)
        #expect(segments.count > 1)
        #expect(zip(segments, segments.dropFirst()).allSatisfy { $0.start < $1.start })
    }

    @Test func closingPunctuationStillEndsTheSentence() {
        let segments = TranscriptSegmenter.segments(from: [
            token("▁He", 0, 0.1),
            token("▁said", 0.1, 0.3),
            token("▁\"no", 0.3, 0.5),
            token(".", 0.5, 0.55),
            token("\"", 0.55, 0.6),
            token("▁Then", 0.7, 0.9)
        ])
        #expect(segments.count == 2)
        #expect(segments.last?.text == "Then")
    }

    @Test func nothingInNothingOut() {
        #expect(TranscriptSegmenter.segments(from: []).isEmpty)
    }

    @Test func fluidAudioSpacePrefixedTokensDoNotSplitBeforePunctuation() {
        // FluidAudio replaces SentencePiece `▁` with `" "`; previously `marksWords` was false and
        // any pause/length cut right before `.` or `,` produced stray `" ."` / `" ,"`.
        let gap = TranscriptSegmenter.pauseCut + 0.2
        let segments = TranscriptSegmenter.segments(from: [
            token(" This", 0.0, 0.2),
            token(" is", 0.2, 0.4),
            token(" a", 0.4, 0.5),
            token(" test", 0.5, 0.8),
            token(".", 0.8 + gap, 0.85 + gap),
            token(" Next", 0.9 + gap, 1.1 + gap),
            token(" ,", 1.1 + gap, 1.15 + gap),
            token(" right", 1.2 + gap, 1.4 + gap),
            token(" ?", 1.4 + gap, 1.45 + gap)
        ])
        #expect(segments.map(\.text) == ["This is a test.", "Next, right?"])
        #expect(TranscriptFormatter.plain(segments) == "This is a test. Next, right?")
    }

    @Test func spacePrefixedSubwordsStayJoined() {
        let segments = TranscriptSegmenter.segments(from: [
            token(" Trans", 0, 0.2),
            token("crib", 0.2, 0.3),
            token("ing", 0.3, 0.4),
            token(" works", 0.4, 0.6),
            token(".", 0.6, 0.65)
        ])
        #expect(segments.map(\.text) == ["Transcribing works."])
    }
}

