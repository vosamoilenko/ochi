import Foundation
import NaturalLanguage

enum LanguageDetector {
    /// `NLLanguageRecognizer` always returns a guess, and on short strings it is confidently wrong ("OK" reads as Polish).
    /// 0.60 keeps two-word strings out; see docs/learnings/2026-08-06_nllanguagerecognizer-cost-and-confidence.md.
    static let confidenceFloor = 0.60

    /// A detection costs ~1.7 ms; never call it from a render path.
    static let sampleLimit = 2000

    nonisolated static func language(of text: String) -> Locale.Language? {
        let sample = String(text.prefix(sampleLimit)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else { return nil }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let best = recognizer.dominantLanguage else { return nil }
        // `languageHypotheses` is the only source of a confidence; `dominantLanguage` is just the argmax.
        let confidence = recognizer.languageHypotheses(withMaximum: 1)[best] ?? 0
        guard confidence >= confidenceFloor else { return nil }
        return Locale.Language(identifier: best.rawValue)
    }
}
