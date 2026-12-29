import FluidAudio
import Foundation

struct TranscriptSegment: Equatable, Sendable {
    var start: TimeInterval
    var text: String
}

protocol StreamingTranscriptionSession: Sendable {
    /// Non-blocking enqueue called from the audio capture drain thread as 16 kHz mono chunks arrive.
    func enqueue(_ samples: [Float])
    /// Finishes the stream, drains all queued chunks, and returns final transcript segments.
    func finish(fallbackSamples: [Float]) async throws -> [TranscriptSegment]
    /// Aborts the stream immediately without waiting for decode completion.
    func cancel()
}

protocol TranscriptionProvider: Sendable {
    /// When true, `TranscribeSession` accumulates 16 kHz mono PCM samples in memory and calls
    /// `transcribe(samples:reuse:)` directly, avoiding `.m4a` encoding, disk reopen, and resampling at stop.
    var prefersAudioSamples: Bool { get }
    func transcribe(fileURL: URL) async throws -> [TranscriptSegment]
    func transcribe(samples: [Float], reuse: BatchWindowReuseContext?) async throws -> [TranscriptSegment]
    /// Optional real-time streaming session for incremental ASR engines (e.g. Parakeet Unified).
    func makeStreamingSession(
        publishCaptions: Bool,
        cleanFillers: Bool,
        onPartial: @escaping @MainActor (String) -> Void
    ) -> (any StreamingTranscriptionSession)?
}

extension TranscriptionProvider {
    var prefersAudioSamples: Bool { false }

    func transcribe(samples: [Float], reuse: BatchWindowReuseContext?) async throws -> [TranscriptSegment] {
        throw TranscriptionError("This speech provider requires an audio file.")
    }

    func makeStreamingSession(
        publishCaptions: Bool,
        cleanFillers: Bool,
        onPartial: @escaping @MainActor (String) -> Void
    ) -> (any StreamingTranscriptionSession)? {
        nil
    }
}

struct TranscriptionError: Error, Equatable, CustomStringConvertible {
    let description: String

    init(_ description: String) { self.description = description }
}

enum TranscriptFormatter {
    static func plain(_ segments: [TranscriptSegment], cleanFillers: Bool = false) -> String {
        let joined = segments.map(\.text)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return TranscriptCleaner.clean(joined, removeFillers: cleanFillers)
    }
}
