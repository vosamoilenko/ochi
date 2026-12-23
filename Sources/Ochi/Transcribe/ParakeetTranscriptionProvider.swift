import FluidAudio
import Foundation

struct ParakeetTranscriptionProvider: TranscriptionProvider {
    /// Serial chunk execution avoids multi-worker ANE thrashing on macOS while keeping short clips (~55 ms)
    /// and reused long-form tails (~160 ms) fast.
    static let asrConfig = ASRConfig(parallelChunkConcurrency: 1)

    var prefersAudioSamples: Bool { true }

    func transcribe(fileURL: URL) async throws -> [TranscriptSegment] {
        await SpeechModels.shared.acquire()
        defer { Task { await SpeechModels.shared.release() } }
        let models = try await SpeechModels.shared.asrModels()
        let manager = AsrManager(config: Self.asrConfig, models: models)
        var decoder = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result: ASRResult
        do {
            result = try await manager.transcribe(fileURL, decoderState: &decoder)
        } catch {
            throw TranscriptionError(error.localizedDescription)
        }
        return Self.segments(from: result)
    }

    func transcribe(samples: [Float], reuse: BatchWindowReuseContext?) async throws -> [TranscriptSegment] {
        await SpeechModels.shared.acquire()
        defer { Task { await SpeechModels.shared.release() } }
        let models = try await SpeechModels.shared.asrModels()
        let manager = AsrManager(config: Self.asrConfig, models: models)
        var decoder = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result: ASRResult
        do {
            result = try await manager.transcribe(samples, decoderState: &decoder, reuse: reuse)
        } catch {
            throw TranscriptionError(error.localizedDescription)
        }
        return Self.segments(from: result)
    }

    private static func segments(from result: ASRResult) -> [TranscriptSegment] {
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
