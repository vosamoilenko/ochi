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
        // FluidAudio replaces SentencePiece `▁` with `" "` in `TokenTiming.token`, so accept both word-start prefixes.
        let marksWords = tokens.contains { isWordStart($0.token) }

        for token in tokens {
            let piece = decode(token.token)
            if piece.isEmpty { continue }
            let attaching = isAttachingPunctuation(piece)
            // Decide the cut before appending, and only at a word start (never before attaching punctuation
            // like `.` or `,`, which would flush a segment right before the period and produce `" ."`).
            let startsWord = !attaching && (!marksWords || isWordStart(token.token))
            if startsWord, let begun = start, let previousEnd {
                let paused = token.start - previousEnd >= pauseCut
                let long = token.end - begun >= lengthCut
                if paused || long || endsSentence(text) { flush() }
            }
            if start == nil { start = token.start }
            if attaching {
                // Trim any accidental leading space before attaching punctuation (e.g. `" ."` -> `"."`).
                while text.last == " " { text.removeLast() }
                text += piece.trimmingCharacters(in: .whitespaces)
            } else {
                text += piece
            }
            previousEnd = token.end
        }
        flush()
        return out
    }

    private static func isWordStart(_ token: String) -> Bool {
        token.hasPrefix("▁") || token.hasPrefix(" ")
    }

    private static func decode(_ token: String) -> String {
        token.hasPrefix("▁") ? " " + token.dropFirst() : token
    }

    private static func isAttachingPunctuation(_ piece: String) -> Bool {
        let trimmed = piece.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return false }
        let closersAndPunct: Set<Character> = [
            ".", ",", "?", "!", ";", ":", "…", "%",
            ")", "]", "}", "»", "”", "’",
            "。", "？", "！", "，", "；", "："
        ]
        if closersAndPunct.contains(first) { return true }
        // Bare closing straight quote (not an opening quote prefixed to a word like `"no`).
        if trimmed == "\"" || trimmed == "'" { return true }
        return false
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
