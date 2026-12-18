import Foundation

struct TimedToken: Equatable, Sendable {
    var token: String
    var start: TimeInterval
    var end: TimeInterval
}

enum TranscriptSegmenter {
    static let pauseCut: TimeInterval = 0.8
    static let lengthCut: TimeInterval = 20

    static func segments(from tokens: [TimedToken]) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        var text = ""
        var start: TimeInterval?
        var previousEnd: TimeInterval?

        func flush() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let start {
                out.append(TranscriptSegment(start: start, text: trimmed))
            }
            text = ""
            start = nil
        }

        // Scripts without spaces (Japanese) have no word marks; requiring one would give a single unbreakable segment.
        let marksWords = tokens.contains { $0.token.hasPrefix("▁") }

        for token in tokens {
            let piece = decode(token.token)
            if piece.isEmpty { continue }
            // Decide the cut before appending, and only at a word start: a mid-word cut would put the closing quote of `"no."` into the next sentence.
            let startsWord = !marksWords || token.token.hasPrefix("▁")
            if startsWord, let begun = start, let previousEnd {
                let paused = token.start - previousEnd >= pauseCut
                let long = token.end - begun >= lengthCut
                if paused || long || endsSentence(text) { flush() }
            }
            if start == nil { start = token.start }
            text += piece
            previousEnd = token.end
        }
        flush()
        return out
    }

    private static func decode(_ token: String) -> String {
        token.hasPrefix("▁") ? " " + token.dropFirst() : token
    }

    private static func endsSentence(_ text: String) -> Bool {
        let closers: Set<Character> = ["\"", "'", ")", "]", "»", "”", "’"]
        var trailing = Substring(text)
        while let last = trailing.last, last.isWhitespace || closers.contains(last) {
            trailing = trailing.dropLast()
        }
        guard let last = trailing.last else { return false }
        return last == "." || last == "?" || last == "!" || last == "。" || last == "？"
    }
}
