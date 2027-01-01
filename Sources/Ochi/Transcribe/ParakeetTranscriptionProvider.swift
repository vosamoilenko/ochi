import FluidAudio
import Foundation

struct ParakeetTranscriptionProvider: TranscriptionProvider {
    /// Serial chunk execution avoids multi-worker ANE thrashing on macOS while keeping short clips (~55 ms)
    /// and reused long-form tails (~160 ms) fast.
    static let asrConfig = ASRConfig(parallelChunkConcurrency: 1)

    var prefersAudioSamples: Bool { true }

    func transcribe(fileURL: URL) async throws -> [TranscriptSegment] {
        if SpeechWorkerClient.shared.isWorkerAvailable {
            let text = try await SpeechWorkerClient.shared.transcribeFile(
                path: fileURL.path,
                model: .multilingualV3,
                useVAD: false
            )
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [TranscriptSegment(start: 0, text: trimmed)]
        }
        await SpeechModels.shared.acquire()
        defer { Task { await SpeechModels.shared.release() } }
        let (manager, decoderLayers) = try await SpeechModels.shared.asrManager()
        var decoder = TdtDecoderState.make(decoderLayers: decoderLayers)
        let result: ASRResult
        do {
            result = try await manager.transcribe(fileURL, decoderState: &decoder)
        } catch {
            throw TranscriptionError(error.localizedDescription)
        }
        return Self.segments(from: result)
    }

    func transcribe(samples: [Float], reuse: BatchWindowReuseContext?) async throws -> [TranscriptSegment] {
        if SpeechWorkerClient.shared.isWorkerAvailable {
            let text = try await SpeechWorkerClient.shared.transcribeSamples(
                samples,
                model: .multilingualV3,
                useVAD: false
            )
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [TranscriptSegment(start: 0, text: trimmed)]
        }
        await SpeechModels.shared.acquire()
        defer { Task { await SpeechModels.shared.release() } }
        let (manager, decoderLayers) = try await SpeechModels.shared.asrManager()
        var decoder = TdtDecoderState.make(decoderLayers: decoderLayers)
        let result: ASRResult
        do {
            result = try await manager.transcribe(samples, decoderState: &decoder, reuse: reuse)
        } catch {
            throw TranscriptionError(error.localizedDescription)
        }
        return Self.segments(from: result)
    }

    static func segments(from result: ASRResult) -> [TranscriptSegment] {
        guard let timings = result.tokenTimings, !timings.isEmpty else {
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? [] : [TranscriptSegment(start: 0, text: text)]
        }
        return TranscriptSegmenter.segments(
            from: timings.map {
                TimedToken(token: $0.token, start: $0.startTime, end: $0.endTime)
            }
        )
    }
}
