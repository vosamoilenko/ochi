import FluidAudio
import Foundation
import OchiWire
import Synchronization

/// Default English-only streaming ASR provider backed by Parakeet Unified 0.6B (`int8`, `[70, 7, 7]`)
/// and Silero VAD (`VadManager`), isolated inside `OchiSpeechWorker` when the helper binary is available.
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
        if SpeechWorkerClient.shared.isWorkerAvailable {
            return WorkerStreamingSessionHandle(
                model: .englishUnified,
                useVAD: useVAD,
                publishCaptions: publishCaptions,
                cleanFillers: cleanFillers,
                onPartial: onPartial
            )
        }
        return UnifiedStreamingSessionHandle(
            useVAD: useVAD,
            publishCaptions: publishCaptions,
            cleanFillers: cleanFillers,
            onPartial: onPartial
        )
    }

    func transcribe(fileURL: URL) async throws -> [TranscriptSegment] {
        let text: String
        if SpeechWorkerClient.shared.isWorkerAvailable {
            text = try await SpeechWorkerClient.shared.transcribeFile(
                path: fileURL.path,
                model: .englishUnified,
                useVAD: useVAD
            )
        } else {
            text = try await UnifiedSpeechEngine.shared.transcribe(fileURL: fileURL, useVAD: useVAD)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [TranscriptSegment(start: 0, text: trimmed)]
    }

    func transcribe(samples: [Float], reuse: BatchWindowReuseContext?) async throws -> [TranscriptSegment] {
        let text: String
        if SpeechWorkerClient.shared.isWorkerAvailable {
            text = try await SpeechWorkerClient.shared.transcribeSamples(
                samples,
                model: .englishUnified,
                useVAD: useVAD
            )
        } else {
            text = try await UnifiedSpeechEngine.shared.transcribe(samples: samples, useVAD: useVAD)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [TranscriptSegment(start: 0, text: trimmed)]
    }
}

/// Out-of-process streaming session routed through `SpeechWorkerClient`.
final class WorkerStreamingSessionHandle: StreamingTranscriptionSession, @unchecked Sendable {
    private let sessionID = UUID().uuidString
    private let continuation: AsyncStream<[Float]>.Continuation
    private let pumpTask: Task<Void, any Error>
    private let cancelled = Atomic<Bool>(false)

    init(
        model: SpeechWorkerModel,
        useVAD: Bool,
        publishCaptions: Bool,
        cleanFillers: Bool,
        onPartial: @escaping @MainActor (String) -> Void
    ) {
        let sessionID = self.sessionID
        let (stream, continuation) = AsyncStream.makeStream(of: [Float].self)
        self.continuation = continuation
        self.pumpTask = Task.detached(priority: .userInitiated) {
            let lastShown = Mutex<String>("")
            try await SpeechWorkerClient.shared.beginStreaming(
                sessionID: sessionID,
                model: model,
                useVAD: useVAD
            ) { rawPartial in
                guard publishCaptions else { return }
                let cleaned = TranscriptCleaner.clean(rawPartial, removeFillers: cleanFillers)
                let shown = LiveTranscription.preview(confirmed: "", volatile: cleaned)
                guard !shown.isEmpty else { return }
                let changed = lastShown.withLock { prev -> Bool in
                    guard prev != shown else { return false }
                    prev = shown
                    return true
                }
                if changed {
                    Task { @MainActor in onPartial(shown) }
                }
            }
            for await chunk in stream {
                if Task.isCancelled { break }
                await SpeechWorkerClient.shared.feedPCM(chunk)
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
        let text = try await SpeechWorkerClient.shared.finishStreaming(sessionID: sessionID)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [TranscriptSegment(start: 0, text: trimmed)]
    }

    func cancel() {
        guard !cancelled.exchange(true, ordering: .acquiringAndReleasing) else { return }
        continuation.finish()
        pumpTask.cancel()
        let sessionID = self.sessionID
        Task.detached(priority: .utility) {
            await SpeechWorkerClient.shared.cancelStreaming(sessionID: sessionID)
        }
    }
}

/// In-process fallback streaming session when `OchiSpeechWorker` is unavailable (e.g. unit tests).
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
