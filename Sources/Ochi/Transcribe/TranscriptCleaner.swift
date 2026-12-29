import Foundation

/// Conservative, deterministic post-processor for dictated transcripts.
///
/// Fixes ASR punctuation spacing artifacts (e.g. `" ."` or `"? ."`), optionally strips standalone
/// vocal fillers (`um`, `uh`, `uhm`, `erm`, `hmm`), and collapses obvious single-word stutters
/// (`I I`, `the the`) without rewriting meaning or touching valid doubled words (`had had`, `that that`).
enum TranscriptCleaner {
    private static let fillers: Set<String> = [
        "um", "umm", "ummm", "uh", "uhh", "uhhh", "uhm", "erm", "hmm", "hm"
    ]

    /// Valid English doubled words that must never be collapsed as stutters.
    private static let allowedDoubles: Set<String> = [
        "had", "that", "very", "really", "bye", "no", "ha", "blah", "so", "yes", "wait",
        // Spoken numbers: "five five five" is a phone number, not a stutter.
        "zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"
    ]

    /// "I I" and "a a" are stutters; any other doubled letter is someone spelling ("A N N A").
    private static func isSpelledLetter(_ word: String) -> Bool {
        word.count == 1 && word != "i" && word != "a"
    }

    static func clean(_ raw: String, removeFillers: Bool = true) -> String {
        var text = raw
            .replacingOccurrences(of: "\u{2581}", with: " ")
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        text = fixPunctuationSpacing(text)
        if removeFillers {
            text = stripFillers(text)
            text = collapseStutters(text)
            text = fixPunctuationSpacing(text)
        }
        return text
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes stray spaces before attaching punctuation and collapses duplicate terminators
    /// (preserving `...` ellipses).
    static func fixPunctuationSpacing(_ input: String) -> String {
        var text = input
        // A dot that starts a word belongs to that word (`.NET`, `.gitignore`), so no rule below may take it.
        // Remove space before attaching punctuation (`. , ? ! ; : … ) ] }`).
        text = text.replacingOccurrences(
            of: #"\s+(?!\.[\p{L}\p{N}])([.,?!;:…\)\]\}])"#,
            with: "$1",
            options: .regularExpression
        )
        // Collapse conflicting/duplicate punctuation like `? .` or `, .` or `! .` -> first strong mark.
        text = text.replacingOccurrences(
            of: #"([?!])\s*[.,]+(?![\p{L}\p{N}])"#,
            with: "$1",
            options: .regularExpression
        )
        // Collapse comma immediately before sentence terminator (e.g. "I think,." -> "I think.").
        text = text.replacingOccurrences(
            of: #",\s*([.?!])(?![\p{L}\p{N}])"#,
            with: "$1",
            options: .regularExpression
        )
        // Collapse double commas.
        text = text.replacingOccurrences(
            of: #"(?:,\s*){2,}"#,
            with: ", ",
            options: .regularExpression
        )
        // Collapse `. .` (spaced double period) -> `.`, while leaving unspaced `...` ellipsis intact.
        text = text.replacingOccurrences(
            of: #"\.\s+\.(?![\p{L}\p{N}])"#,
            with: ".",
            options: .regularExpression
        )
        // Strip leading orphaned commas/semicolons left behind after removing an opening filler.
        text = text.replacingOccurrences(
            of: #"^[,;:\s]+"#,
            with: "",
            options: .regularExpression
        )
        return text
    }

    private static func stripFillers(_ input: String) -> String {
        let tokens = input.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !tokens.isEmpty else { return input }

        var out: [String] = []
        var capitalizeNext = false
        var pendingLeading = ""

        for token in tokens {
            let (leading, core, trailing) = splitPunctuation(token)
            let lower = core.lowercased()
            if !core.isEmpty, fillers.contains(lower) {
                let startsSentence = (out.last.map(endsWithSentenceTerminator) ?? false)
                    || core.first?.isUppercase == true

                if !leading.isEmpty {
                    pendingLeading += leading
                }

                // Preserve any sentence-ending punctuation that was attached to the filler (e.g. "done, uh.").
                if let strong = trailing.first(where: { $0 == "." || $0 == "?" || $0 == "!" }) {
                    if var prev = out.popLast() {
                        while prev.last == "," || prev.last == ";" { prev.removeLast() }
                        if !endsWithSentenceTerminator(prev) {
                            prev.append(strong)
                        }
                        out.append(prev)
                    }
                    capitalizeNext = true
                } else if startsSentence {
                    capitalizeNext = true
                }
                continue
            }

            var kept = pendingLeading + token
            pendingLeading = ""
            if capitalizeNext {
                kept = capitalizeFirstLetter(kept)
                capitalizeNext = false
            }
            out.append(kept)
        }

        return out.joined(separator: " ")
    }

    private static func collapseStutters(_ input: String) -> String {
        let tokens = input.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard tokens.count >= 2 else { return input }

        var out: [String] = []
        out.reserveCapacity(tokens.count)

        for token in tokens {
            guard let prev = out.last else {
                out.append(token)
                continue
            }
            let (prevLead, prevCore, prevTrail) = splitPunctuation(prev)
            let (currLead, currCore, currTrail) = splitPunctuation(token)

            let prevLower = prevCore.lowercased()
            let currLower = currCore.lowercased()

            // Collapse only when both are identical alphabetic words, not in the valid-doubles list,
            // no sentence boundary separates them, and no opening punctuation starts the second word.
            let prevAllowsMerge = prevTrail.isEmpty || prevTrail == "," || prevTrail == "-"
            if !prevCore.isEmpty,
               prevLower == currLower,
               prevCore.allSatisfy(\.isLetter),
               !allowedDoubles.contains(prevLower),
               !isSpelledLetter(prevLower),
               prevAllowsMerge,
               currLead.isEmpty
            {
                // Preserve the first token's capitalization & leading punctuation, and the second's trailing punctuation.
                let merged = prevLead + prevCore + currTrail
                out[out.count - 1] = merged
                continue
            }
            out.append(token)
        }

        return out.joined(separator: " ")
    }

    private static func splitPunctuation(_ token: String) -> (leading: String, core: String, trailing: String) {
        var start = token.startIndex
        var end = token.endIndex
        while start < end, !token[start].isLetter && !token[start].isNumber {
            start = token.index(after: start)
        }
        while end > start {
            let prev = token.index(before: end)
            if token[prev].isLetter || token[prev].isNumber { break }
            end = prev
        }
        return (
            String(token[..<start]),
            String(token[start..<end]),
            String(token[end...])
        )
    }

    private static func endsWithSentenceTerminator(_ token: String) -> Bool {
        let closers: Set<Character> = ["\"", "'", ")", "]", "”", "’"]
        var s = Substring(token)
        while let last = s.last, closers.contains(last) { s = s.dropLast() }
        guard let last = s.last else { return false }
        return last == "." || last == "?" || last == "!"
    }

    private static func capitalizeFirstLetter(_ token: String) -> String {
        guard let idx = token.firstIndex(where: \.isLetter) else { return token }
        let upper = String(token[idx]).uppercased()
        return String(token[..<idx]) + upper + String(token[token.index(after: idx)...])
    }
}
