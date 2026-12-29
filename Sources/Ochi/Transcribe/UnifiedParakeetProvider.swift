import FluidAudio
import Foundation
import Synchronization

/// Default English-only streaming ASR provider backed by Parakeet Unified 0.6B (`int8`, `[70, 7, 7]`)
/// and Silero VAD (`VadManager`).
struct UnifiedParakeetProvider: TranscriptionProvider {
    let useVAD: Bool

    init(useVAD: Bool = true) {
        self.useVAD = useVAD
    }

    var prefersAudioSamples: Bool { true }

    func makeStreamingSession(
        publishCaptions: Bool,
        cleanFillers: Bool,
        onPartial: @escaping @MainActor (String) -> Void
    ) -> (any StreamingTranscriptionSession)? {
        UnifiedStreamingSessionHandle(
            useVAD: useVAD,
            publishCaptions: publishCaptions,
            cleanFillers: cleanFillers,
            onPartial: onPartial
        )
    }

    func transcribe(fileURL: URL) async throws -> [TranscriptSegment] {
        let text = try await UnifiedSpeechEngine.shared.transcribe(fileURL: fileURL, useVAD: useVAD)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [TranscriptSegment(start: 0, text: trimmed)]
    }

    func transcribe(samples: [Float], reuse: BatchWindowReuseContext?) async throws -> [TranscriptSegment] {
        let text = try await UnifiedSpeechEngine.shared.transcribe(samples: samples, useVAD: useVAD)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [TranscriptSegment(start: 0, text: trimmed)]
    }
}

/// Bridges synchronous audio-thread sample delivery (`enqueue`) to the async `UnifiedSpeechEngine` actor
/// via a bounded FIFO `AsyncStream`, guaranteeing zero dropped speech chunks and instant tail flush on stop.
final class UnifiedStreamingSessionHandle: StreamingTranscriptionSession, @unchecked Sendable {
    private let continuation: AsyncStream<[Float]>.Continuation
    private let pumpTask: Task<Void, any Error>
    private let cancelled = Atomic<Bool>(false)

    init(
        useVAD: Bool,
        publishCaptions: Bool,
        cleanFillers: Bool,
        onPartial: @escaping @MainActor (String) -> Void
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: [Float].self)
        self.continuation = continuation
        self.pumpTask = Task.detached(priority: .userInitiated) {
            try await UnifiedSpeechEngine.shared.beginSession(useVAD: useVAD)
            var lastShown = ""
            for await chunk in stream {
                if Task.isCancelled { break }
                if let partial = try await UnifiedSpeechEngine.shared.feed(chunk), publishCaptions {
                    let cleaned = TranscriptCleaner.clean(partial, removeFillers: cleanFillers)
                    let shown = LiveTranscription.preview(confirmed: "", volatile: cleaned)
                    if !shown.isEmpty, shown != lastShown {
                        lastShown = shown
                        await onPartial(shown)
                    }
                }
            }
        }
    }

    func enqueue(_ samples: [Float]) {
        guard !samples.isEmpty, !cancelled.load(ordering: .relaxed) else { return }
        continuation.yield(samples)
    }

    func finish(fallbackSamples: [Float]) async throws -> [TranscriptSegment] {
        continuation.finish()
        try await pumpTask.value
        let text = try await UnifiedSpeechEngine.shared.finish(fallbackSamples: fallbackSamples)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [TranscriptSegment(start: 0, text: trimmed)]
    }

    func cancel() {
        guard !cancelled.exchange(true, ordering: .acquiringAndReleasing) else { return }
        continuation.finish()
        pumpTask.cancel()
        Task.detached(priority: .utility) {
            await UnifiedSpeechEngine.shared.cancelSession()
        }
    }
}
