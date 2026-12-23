import FluidAudio
import Foundation

enum LiveTranscription {
    /// Minimum audio before emitting a first live preview (0.5 s at 16 kHz).
    static let minimumPreviewSamples = 8_000
    /// New audio required between incremental live preview passes (0.5 s at 16 kHz).
    static let previewStrideSamples = 8_000
    /// Cooldown between live preview passes so the ANE stays cool and responsive.
    static let previewMinimumInterval: Duration = .milliseconds(500)
    /// When captions are off, pre-decode completed 15 s Parakeet windows into `BatchWindowReuseContext`
    /// so stopping a long recording only decodes the trailing window (~160 ms).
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

    /// Runs Parakeet TDT v3 incrementally over the growing 16 kHz recording, populating `reuse` so completed
    /// 15 s windows are already cached when the user stops speaking.
    static func run(
        samples: @escaping @Sendable () -> [Float],
        updates: AsyncStream<Int>,
        reuse: BatchWindowReuseContext,
        publishCaptions: Bool,
        onText: @escaping @MainActor (String) -> Void
    ) async throws {
        await SpeechModels.shared.acquire()
        defer { Task { await SpeechModels.shared.release() } }
        let models = try await SpeechModels.shared.asrModels()
        try Task.checkCancellation()

        let manager = AsrManager(config: ParakeetTranscriptionProvider.asrConfig, models: models)
        let decoderLayers = await manager.decoderLayerCount

        var lastDecodedCount = 0
        var lastDecodedAt = ContinuousClock.now - previewMinimumInterval
        var nextCheckpoint = checkpointStartSamples
        var previousPreview = ""

        for await totalCount in updates {
            try Task.checkCancellation()
            if publishCaptions {
                guard totalCount >= minimumPreviewSamples,
                      totalCount - lastDecodedCount >= previewStrideSamples,
                      ContinuousClock.now - lastDecodedAt >= previewMinimumInterval
                else { continue }
            } else {
                guard totalCount >= nextCheckpoint else { continue }
            }

            let snapshot = samples()
            guard snapshot.count >= minimumPreviewSamples else { continue }
            var decoder = TdtDecoderState.make(decoderLayers: decoderLayers)
            let result = try await manager.transcribe(snapshot, decoderState: &decoder, reuse: reuse)
            try Task.checkCancellation()

            lastDecodedCount = snapshot.count
            lastDecodedAt = .now
            if publishCaptions {
                let text = preview(confirmed: "", volatile: result.text)
                if !text.isEmpty, text != previousPreview {
                    previousPreview = text
                    await onText(text)
                }
            } else {
                while nextCheckpoint <= snapshot.count {
                    nextCheckpoint += checkpointStrideSamples
                }
            }
        }
    }
}
