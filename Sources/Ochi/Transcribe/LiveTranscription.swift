import FluidAudio
import Foundation
import Synchronization

/// Coordinates endpoint-settled and in-flight Parakeet passes between `LiveTranscription` and `TranscribeSession`.
///
/// When the user finishes speaking and pauses briefly (~240 ms) while tapping `⌃⌃` to stop, the endpoint pass
/// has usually already completed (Path 1: 0 ms at stop) or is nearly finished (Path 2: adopt in-flight pass
/// without cancelling). If speech continued right up to stop, Path 3 cancels any stale pass and runs a final
/// pass backed by `BatchWindowReuseContext`.
final class LiveResultCoordinator: @unchecked Sendable {
    /// Minimum trailing silence (240 ms at 16 kHz) that must already be inside a decoded snapshot after
    /// the last strict activity frame before `stopRecording()` can accept that transcript directly.
    static let minimumTrailingSilenceSamples = 3_840

    struct Settled: Sendable, Equatable {
        let sampleCount: Int
        let lastSpeechSampleEnd: Int
        let lastActivitySampleEnd: Int
        let segments: [TranscriptSegment]
        let text: String
    }

    private struct InFlight {
        let id: UUID
        let sampleCount: Int
        let lastSpeechSampleEnd: Int
        let lastActivitySampleEnd: Int
        let task: Task<Settled?, Never>
    }

    private struct State {
        var settled: Settled?
        var inFlight: InFlight?
        var isCancelled = false
    }

    private let state = Mutex<State>(State())

    /// Returns true only when speech was detected, `decodedSampleCount` already contains at least
    /// `minimumTrailingSilenceSamples` of silence past `decodedActivityEnd`, AND zero frames above
    /// the strict quiet floor occurred afterward in `finalSnapshot`.
    static func isReusable(
        decodedSampleCount: Int,
        decodedSpeechEnd: Int,
        decodedActivityEnd: Int,
        finalSnapshot: SampleAccumulator.AudioSnapshot
    ) -> Bool {
        guard decodedSpeechEnd > 0, decodedActivityEnd >= decodedSpeechEnd else { return false }
        guard decodedSampleCount - decodedActivityEnd >= minimumTrailingSilenceSamples else { return false }
        return finalSnapshot.lastStrictActivitySampleEnd <= decodedActivityEnd
    }

    /// Launches a decode pass as a tracked inner task so `resolveAtStop` can either adopt it (if no new speech
    /// arrived) or cancel and drain it cleanly.
    func runPass(
        snapshot: SampleAccumulator.AudioSnapshot,
        decode: @escaping @Sendable () async -> Settled?
    ) async -> Settled? {
        let id = UUID()
        let activityEnd = max(snapshot.lastSpeechSampleEnd, snapshot.lastStrictActivitySampleEnd)
        let task = Task<Settled?, Never>(priority: .userInitiated) { [weak self] in
            let result = await decode()
            self?.finishPass(id: id, result: result)
            return result
        }
        let accepted = state.withLock { store -> Bool in
            if store.isCancelled { return false }
            store.inFlight = InFlight(
                id: id,
                sampleCount: snapshot.samples.count,
                lastSpeechSampleEnd: snapshot.lastSpeechSampleEnd,
                lastActivitySampleEnd: activityEnd,
                task: task
            )
            return true
        }
        guard accepted else {
            task.cancel()
            return nil
        }
        return await task.value
    }

    private func finishPass(id: UUID, result: Settled?) {
        state.withLock { store in
            if let result, !result.text.isEmpty,
               result.sampleCount >= (store.settled?.sampleCount ?? 0)
            {
                store.settled = result
            }
            if store.inFlight?.id == id {
                store.inFlight = nil
            }
        }
    }

    /// Synchronous Path 1 fast check for `stopRecording()`: returns an already-settled transcript in ~0 ms
    /// when no speech arrived after the endpoint decode.
    func tryInstantResolve(finalSnapshot: SampleAccumulator.AudioSnapshot) -> Settled? {
        state.withLock { store in
            guard let settled = store.settled,
                  !settled.text.isEmpty,
                  Self.isReusable(
                      decodedSampleCount: settled.sampleCount,
                      decodedSpeechEnd: settled.lastSpeechSampleEnd,
                      decodedActivityEnd: settled.lastActivitySampleEnd,
                      finalSnapshot: finalSnapshot
                  )
            else { return nil }
            return settled
        }
    }

    /// Async Path 1 / Path 2 / Path 3 arbitration at stop:
    /// - Returns settled transcript immediately if reusable (Path 1).
    /// - Adopts an in-flight decode without cancelling if it already covers all speech + trailing silence (Path 2).
    /// - Otherwise cancels and drains any stale in-flight decode so ANE is free for Path 3, returning `nil`.
    func resolveAtStop(finalSnapshot: SampleAccumulator.AudioSnapshot) async -> Settled? {
        enum Decision {
            case instant(Settled)
            case adopt(Task<Settled?, Never>)
            case cancelAndFallback(Task<Settled?, Never>?)
        }

        let decision = state.withLock { store -> Decision in
            store.isCancelled = true
            if let settled = store.settled,
               !settled.text.isEmpty,
               Self.isReusable(
                   decodedSampleCount: settled.sampleCount,
                   decodedSpeechEnd: settled.lastSpeechSampleEnd,
                   decodedActivityEnd: settled.lastActivitySampleEnd,
                   finalSnapshot: finalSnapshot
               )
            {
                let stale = store.inFlight?.task
                store.inFlight = nil
                stale?.cancel()
                return .instant(settled)
            }
            if let inFlight = store.inFlight,
               Self.isReusable(
                   decodedSampleCount: inFlight.sampleCount,
                   decodedSpeechEnd: inFlight.lastSpeechSampleEnd,
                   decodedActivityEnd: inFlight.lastActivitySampleEnd,
                   finalSnapshot: finalSnapshot
               )
            {
                return .adopt(inFlight.task)
            }
            let stale = store.inFlight?.task
            store.inFlight = nil
            stale?.cancel()
            return .cancelAndFallback(stale)
        }

        switch decision {
        case .instant(let settled):
            return settled
        case .adopt(let task):
            if let adopted = await task.value, !adopted.text.isEmpty {
                return adopted
            }
            return nil
        case .cancelAndFallback(let stale):
            _ = await stale?.value
            return nil
        }
    }

    func cancelAll() {
        let task = state.withLock { store -> Task<Settled?, Never>? in
            store.isCancelled = true
            let current = store.inFlight?.task
            store.inFlight = nil
            return current
        }
        task?.cancel()
    }
}

enum LiveTranscription {
    /// Minimum audio before emitting a first live preview (0.5 s at 16 kHz).
    static let minimumPreviewSamples = 8_000
    /// New audio required between incremental live preview passes (0.4 s at 16 kHz).
    static let previewStrideSamples = 6_400
    /// Cooldown between cadence-driven live preview passes so the ANE stays cool.
    static let previewMinimumInterval: Duration = .milliseconds(400)
    /// When captions are off, pre-decode completed 15 s Parakeet windows into `BatchWindowReuseContext`
    /// so stopping a long recording only decodes the trailing window.
    static let checkpointStartSamples = 16_000 * 16
    static let checkpointStrideSamples = 16_000 * 14

    /// Each snapshot can revise the last word. Keep only the tail that can fit in the recording UI.
    static func preview(confirmed: String, volatile: String) -> String {
        let limit = 160
        let parts = [confirmed, volatile].map {
            String($0.suffix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(parts.filter { !$0.isEmpty }.joined(separator: " ").suffix(limit))
    }

    /// Runs Parakeet TDT v3 incrementally over the growing 16 kHz recording, populating `reuse` and
    /// settling endpoint transcripts in `coordinator` whenever the user pauses after speaking.
    static func run(
        snapshot: @escaping @Sendable () -> SampleAccumulator.AudioSnapshot,
        updates: AsyncStream<SampleAccumulator.AudioProgress>,
        reuse: BatchWindowReuseContext,
        coordinator: LiveResultCoordinator,
        publishCaptions: Bool,
        onText: @escaping @MainActor (String) -> Void
    ) async throws {
        await SpeechModels.shared.acquire()
        defer { Task { await SpeechModels.shared.release() } }
        let (manager, decoderLayers) = try await SpeechModels.shared.asrManager()
        try Task.checkCancellation()

        var lastDecodedCount = 0
        var lastDecodedActivityEnd = 0
        var settledActivityEnd = 0
        var settledSampleCount = 0
        var lastDecodedAt = ContinuousClock.now - previewMinimumInterval
        var nextCheckpoint = checkpointStartSamples
        var previousPreview = ""

        for await progress in updates {
            try Task.checkCancellation()

            let activityEnd = max(progress.lastSpeechSampleEnd, progress.lastStrictActivitySampleEnd)

            let endpointReady =
                progress.lastSpeechSampleEnd > 0
                && progress.sampleCount >= minimumPreviewSamples
                && progress.sampleCount - activityEnd >= LiveResultCoordinator.minimumTrailingSilenceSamples
                && (settledActivityEnd < activityEnd
                    || settledSampleCount < activityEnd + LiveResultCoordinator.minimumTrailingSilenceSamples)

            let cadenceReady =
                publishCaptions
                && progress.sampleCount >= minimumPreviewSamples
                && progress.sampleCount - lastDecodedCount >= previewStrideSamples
                && ContinuousClock.now - lastDecodedAt >= previewMinimumInterval
                && activityEnd > lastDecodedActivityEnd

            let checkpointReady = !publishCaptions && progress.sampleCount >= nextCheckpoint

            guard endpointReady || cadenceReady || checkpointReady else { continue }

            let snap = snapshot()
            guard snap.samples.count >= minimumPreviewSamples else { continue }
            let snapActivityEnd = max(snap.lastSpeechSampleEnd, snap.lastStrictActivitySampleEnd)

            let result = await coordinator.runPass(snapshot: snap) {
                guard !Task.isCancelled else { return nil }
                var decoder = TdtDecoderState.make(decoderLayers: decoderLayers)
                guard let asr = try? await manager.transcribe(snap.samples, decoderState: &decoder, reuse: reuse),
                      !Task.isCancelled
                else { return nil }
                let segments = ParakeetTranscriptionProvider.segments(from: asr)
                let text = TranscriptFormatter.plain(segments)
                return LiveResultCoordinator.Settled(
                    sampleCount: snap.samples.count,
                    lastSpeechSampleEnd: snap.lastSpeechSampleEnd,
                    lastActivitySampleEnd: snapActivityEnd,
                    segments: segments,
                    text: text
                )
            }

            try Task.checkCancellation()

            lastDecodedCount = snap.samples.count
            lastDecodedActivityEnd = snapActivityEnd
            lastDecodedAt = .now
            if snap.lastSpeechSampleEnd > 0,
               snap.samples.count - snapActivityEnd >= LiveResultCoordinator.minimumTrailingSilenceSamples
            {
                settledActivityEnd = snapActivityEnd
                settledSampleCount = snap.samples.count
            }
            if !publishCaptions {
                while nextCheckpoint <= snap.samples.count {
                    nextCheckpoint += checkpointStrideSamples
                }
            }
            if publishCaptions, let result {
                let text = preview(confirmed: "", volatile: result.text)
                if !text.isEmpty, text != previousPreview {
                    previousPreview = text
                    await onText(text)
                }
            }
        }
    }
}
