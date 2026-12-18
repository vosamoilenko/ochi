import Foundation
import Observation
import Translation

/// macOS 26 makes `TranslationSession` directly constructible, so no hidden host view is needed.
/// Downloading a pair still needs a real window and a user gesture.
@MainActor
@Observable
final class TranslationService: DerivedReading {
    static let shared = TranslationService()

    /// `.needsDownload` is reachable only by matching `TranslationError.notInstalled`; the framework offers no other way to tell.
    enum State: Equatable, Sendable {
        case running
        case done(String)
        case failed
        case needsDownload

        var text: String? {
            if case .done(let text) = self { return text }
            return nil
        }
    }

    // MARK: Caches

    /// A `nil` value means detected as unknown, distinct from not asked; collapsing the two re-detects an unknown clip forever.
    private(set) var detected = DerivedStore<SingleFacet, Locale.Language?>()

    private(set) var translations = DerivedStore<UUID, State>()

    /// Keyed with the stamp so an edit landing mid-detection starts a second detection.
    private var detecting: Set<DerivedKey<SingleFacet>> = []

    // MARK: The configured pairs

    var pairs: [LanguagePair] {
        LanguagePair.normalized(pairsOverride ?? Preferences.shared.languagePairs)
    }

    var pairsOverride: [LanguagePair]?

    // MARK: Detection

    func language(for clipID: UUID, stamp: SourceStamp) -> Locale.Language? {
        detected.value(clip: clipID, stamp: stamp) ?? nil
    }

    func language(for clip: Clip) -> Locale.Language? {
        language(for: clip.id, stamp: clip.textStamp)
    }

    func hasDetected(_ clipID: UUID, stamp: SourceStamp) -> Bool {
        detected.value(clip: clipID, stamp: stamp) != nil
    }

    func hasDetected(_ clip: Clip) -> Bool {
        hasDetected(clip.id, stamp: clip.textStamp)
    }

    func detect(_ clipID: UUID, text: String) {
        let stamp = SourceStamp(text)
        let key = DerivedKey(clip: clipID, facet: SingleFacet(), stamp: stamp)
        guard detected.value(clip: clipID, stamp: stamp) == nil, !detecting.contains(key)
        else { return }
        detecting.insert(key)
        Task.detached(priority: .utility) {
            let language = LanguageDetector.language(of: text)
            await MainActor.run { [weak self] in
                self?.detected.set(language, clip: clipID, stamp: stamp)
                self?.detecting.remove(key)
            }
        }
    }

    func isApplicable(_ pair: LanguagePair, for clip: Clip) -> Bool {
        isApplicable(pair, forClip: clip.id, stamp: clip.textStamp)
    }

    func isApplicable(_ pair: LanguagePair, forClip clipID: UUID, stamp: SourceStamp) -> Bool {
        guard let language = language(for: clipID, stamp: stamp) else { return true }
        return Self.matches(language, pair.source)
    }

    /// `NLLanguageRecognizer` answers `de` while a pair may say `de-CH`, so compare base subtags.
    nonisolated static func matches(_ language: Locale.Language, _ identifier: String) -> Bool {
        let other = Locale.Language(identifier: identifier)
        guard let lhs = language.languageCode, let rhs = other.languageCode else { return false }
        return lhs == rhs
    }

    // MARK: Translation

    func state(clip clipID: UUID, pair: LanguagePair, stamp: SourceStamp) -> State? {
        translations.value(clip: clipID, facet: pair.id, stamp: stamp)
    }

    @discardableResult
    func translate(clip clipID: UUID, text: String, pair: LanguagePair) -> State {
        let stamp = SourceStamp(text)
        if let existing = translations.value(clip: clipID, facet: pair.id, stamp: stamp) {
            return existing
        }
        translations.set(.running, clip: clipID, facet: pair.id, stamp: stamp)
        Task { [weak self] in
            let state: State
            do {
                state = .done(try await Self.translate(text, through: pair))
            } catch {
                state = Self.state(for: error, pair: pair)
            }
            self?.translations.set(state, clip: clipID, facet: pair.id, stamp: stamp)
        }
        return .running
    }

    func record(_ state: State, clip clipID: UUID, pair: LanguagePair, stamp: SourceStamp) {
        translations.set(state, clip: clipID, facet: pair.id, stamp: stamp)
    }

    func record(language: Locale.Language?, clip clipID: UUID, stamp: SourceStamp) {
        detected.set(language, clip: clipID, stamp: stamp)
    }

    /// `@MainActor` because `TranslationSession` is non-`Sendable`: it must be built and used in one isolation domain.
    static func translate(_ text: String, through pair: LanguagePair) async throws -> String {
        let session = TranslationSession(
            installedSource: Locale.Language(identifier: pair.source),
            target: Locale.Language(identifier: pair.target)
        )
        return try await session.translate(text).targetText
    }

    nonisolated static func status(of pair: LanguagePair) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(
            from: Locale.Language(identifier: pair.source),
            to: Locale.Language(identifier: pair.target)
        )
    }

    /// `TranslationError` has no public `cause`; matching it with `~=` is the only way to read the distinction.
    nonisolated static func state(for error: any Error, pair _: LanguagePair) -> State {
        switch error {
        case TranslationError.notInstalled: .needsDownload
        default: .failed
        }
    }

    // MARK: Pruning

    func prune(keeping ids: Set<UUID>) {
        detected.prune(keeping: ids)
        translations.prune(keeping: ids)
    }

    func removeAll() {
        detected.removeAll()
        translations.removeAll()
        detecting = []
    }
}
