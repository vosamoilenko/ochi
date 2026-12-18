import Foundation
import Testing
import Translation

@testable import Ochi

/// Nothing here translates: `TranslationSession` needs a downloaded language pair, which a CI
/// machine does not have.
@Suite struct LanguageDetectorTests {
    @Test func shortStringsAreUnknownRatherThanGuessed() {
        #expect(LanguageDetector.language(of: "OK") == nil)
        #expect(LanguageDetector.language(of: "2024") == nil)
        #expect(LanguageDetector.language(of: "   ") == nil)
        #expect(LanguageDetector.language(of: "") == nil)
    }

    @Test func aSentenceIsIdentified() {
        let german = LanguageDetector.language(
            of: "Der Wagen steht seit gestern Abend vor dem Haus meiner Schwester in Hamburg."
        )
        #expect(german?.languageCode?.identifier == "de")

        let english = LanguageDetector.language(
            of: "The quick brown fox jumps over the lazy dog while the sun sets behind the hills."
        )
        #expect(english?.languageCode?.identifier == "en")
    }
}

@Suite @MainActor struct TranslationServiceTests {
    private let clip = UUID()

    private func pair(_ source: String = "de", _ target: String = "en") -> LanguagePair {
        LanguagePair(source: source, target: target)
    }

    private func stamp(_ text: String) -> SourceStamp { SourceStamp(text) }

    @Test func unknownIsDistinctFromNotYetDetected() async {
        let service = TranslationService()
        #expect(service.hasDetected(clip, stamp: stamp("OK")) == false)

        service.detect(clip, text: "OK")
        try? await Task.sleep(for: .milliseconds(300))

        #expect(service.hasDetected(clip, stamp: stamp("OK")))
        #expect(service.language(for: clip, stamp: stamp("OK")) == nil)
    }

    @Test func detectionLandsBackOnTheMainActor() async {
        let service = TranslationService()
        let german = "Der Wagen steht seit gestern Abend vor dem Haus meiner Schwester."
        service.detect(clip, text: german)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(service.language(for: clip, stamp: stamp(german))?.languageCode?.identifier == "de")
    }

    @Test func aCacheHitDoesNotReDetect() async {
        let service = TranslationService()
        let english = "The quick brown fox jumps over the lazy dog every single day."
        service.detect(clip, text: english)
        try? await Task.sleep(for: .milliseconds(300))

        service.record(language: Locale.Language(identifier: "uk"), clip: clip, stamp: stamp(english))
        service.detect(clip, text: english)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(service.language(for: clip, stamp: stamp(english))?.languageCode?.identifier == "uk")
    }

    @Test func editingTheTextReDetects() async {
        let service = TranslationService()
        let english = "The quick brown fox jumps over the lazy dog every single day."
        let german = "Der Wagen steht seit gestern Abend vor dem Haus meiner Schwester."
        service.detect(clip, text: english)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(service.language(for: clip, stamp: stamp(english))?.languageCode?.identifier == "en")

        #expect(service.hasDetected(clip, stamp: stamp(german)) == false)
        service.detect(clip, text: german)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(service.language(for: clip, stamp: stamp(german))?.languageCode?.identifier == "de")

        #expect(service.detected.count == 1)
    }

    @Test func anUnknownLanguageOffersEveryPair() {
        let service = TranslationService()
        #expect(service.isApplicable(pair("de", "en"), forClip: clip, stamp: stamp("Hallo")))
        #expect(service.isApplicable(pair("uk", "en"), forClip: clip, stamp: stamp("Hallo")))
    }

    @Test func aDetectedLanguageFiltersToItsOwnPairs() async {
        let service = TranslationService()
        let german = "Der Wagen steht seit gestern Abend vor dem Haus meiner Schwester."
        service.detect(clip, text: german)
        try? await Task.sleep(for: .milliseconds(300))

        #expect(service.isApplicable(pair("de", "en"), forClip: clip, stamp: stamp(german)))
        #expect(service.isApplicable(pair("uk", "en"), forClip: clip, stamp: stamp(german)) == false)
    }

    @Test func regionSubtagsDoNotBreakTheMatch() {
        let german = Locale.Language(identifier: "de")
        #expect(TranslationService.matches(german, "de-CH"))
        #expect(TranslationService.matches(german, "de"))
        #expect(TranslationService.matches(german, "en") == false)
    }

    @Test func notInstalledMapsToNeedsDownload() {
        let pair = pair()
        #expect(TranslationService.state(for: TranslationError.notInstalled, pair: pair) == .needsDownload)
        #expect(TranslationService.state(for: TranslationError.internalError, pair: pair) == .failed)
        #expect(
            TranslationService.state(for: TranslationError.unsupportedLanguagePairing, pair: pair)
                == .failed
        )
    }

    @Test func aStartedTranslationIsRunningAndIsNotStartedTwice() {
        let service = TranslationService()
        let pair = pair()
        let hallo = stamp("Hallo")
        #expect(service.state(clip: clip, pair: pair, stamp: hallo) == nil)
        #expect(service.translate(clip: clip, text: "Hallo", pair: pair) == .running)
        #expect(service.state(clip: clip, pair: pair, stamp: hallo) == .running)
        #expect(service.translate(clip: clip, text: "Hallo", pair: pair) == .running)
        #expect(service.translations.count == 1)
    }

    @Test func anEditedClipMissesAndDoesNotGrowTheCache() {
        let service = TranslationService()
        let pair = pair()
        service.record(.done("hello"), clip: clip, pair: pair, stamp: stamp("Hallo"))

        #expect(service.state(clip: clip, pair: pair, stamp: stamp("Guten Tag")) == nil)
        #expect(service.state(clip: clip, pair: pair, stamp: stamp("Hallo")) == .done("hello"))

        service.record(.done("good day"), clip: clip, pair: pair, stamp: stamp("Guten Tag"))
        #expect(service.translations.count == 1)
    }

    @Test func undoingAnEditRevalidatesTheOldReading() {
        let service = TranslationService()
        let pair = pair()
        service.record(.done("hello"), clip: clip, pair: pair, stamp: stamp("Hallo"))

        #expect(service.state(clip: clip, pair: pair, stamp: stamp("Guten Tag")) == nil)
        #expect(service.state(clip: clip, pair: pair, stamp: stamp("Hallo")) == .done("hello"))
        #expect(service.translations.count == 1)
    }

    @Test func pruningDropsEverythingForAGoneClip() {
        let service = TranslationService()
        let kept = UUID()
        let pair = pair()
        let hallo = stamp("Hallo")
        service.record(language: Locale.Language(identifier: "de"), clip: clip, stamp: hallo)
        service.record(language: Locale.Language(identifier: "de"), clip: kept, stamp: hallo)
        service.record(.done("x"), clip: clip, pair: pair, stamp: hallo)
        service.record(.done("y"), clip: kept, pair: pair, stamp: hallo)

        service.prune(keeping: [kept])
        #expect(service.hasDetected(clip, stamp: hallo) == false)
        #expect(service.hasDetected(kept, stamp: hallo))
        #expect(service.translations.count == 1)

        service.removeAll()
        #expect(service.translations.isEmpty)
        #expect(service.detected.isEmpty)
    }
}
