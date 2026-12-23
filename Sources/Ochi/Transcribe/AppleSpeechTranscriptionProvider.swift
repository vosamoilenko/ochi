import AVFAudio
import CoreMedia
import Foundation
import Speech

/// Native macOS 26+ on-device transcription backed by Apple's `SpeechAnalyzer` / `SpeechTranscriber`.
///
/// Uses OS-managed on-device speech assets instead of loading ~640 MB of FluidAudio / CoreML
/// weights into Ochi's own process address space. Enabled via `OCHI_SPEECH_ENGINE=apple` when
/// the current locale's speech asset is installed, falling back to `ParakeetTranscriptionProvider`.
@available(macOS 26.0, *)
struct AppleSpeechTranscriptionProvider: TranscriptionProvider {
    let locale: Locale
    private let fallback: ParakeetTranscriptionProvider

    init(locale: Locale = .current, fallback: ParakeetTranscriptionProvider = ParakeetTranscriptionProvider()) {
        self.locale = locale
        self.fallback = fallback
    }

    static func canUseNatively(for locale: Locale = .current) async -> Bool {
        guard SpeechTranscriber.isAvailable else { return false }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return false }
        let installed = await SpeechTranscriber.installedLocales
        return installed.contains { $0.identifier(.bcp47) == supported.identifier(.bcp47) }
    }

    func transcribe(fileURL: URL) async throws -> [TranscriptSegment] {
        guard await Self.canUseNatively(for: locale),
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        else {
            return try await fallback.transcribe(fileURL: fileURL)
        }

        let transcriber = SpeechTranscriber(locale: supported, preset: .transcription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: fileURL)
        } catch {
            throw TranscriptionError(error.localizedDescription)
        }

        let collector = Task<[TranscriptSegment], any Error> {
            var segments: [TranscriptSegment] = []
            for try await result in transcriber.results {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = result.range.start.seconds.isFinite ? max(0, result.range.start.seconds) : 0
                segments.append(TranscriptSegment(start: start, text: text))
            }
            return segments
        }

        do {
            _ = try await analyzer.analyzeSequence(from: audioFile)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await collector.value
        } catch {
            collector.cancel()
            throw TranscriptionError(error.localizedDescription)
        }
    }
}
