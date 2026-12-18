import FluidAudio
import Foundation

struct ParakeetTranscriptionProvider: TranscriptionProvider {
    func transcribe(fileURL: URL) async throws -> [TranscriptSegment] {
        await SpeechModels.shared.acquire()
        defer { Task { await SpeechModels.shared.release() } }
        let models = try await SpeechModels.shared.asrModels()
        let manager = AsrManager()
        try await manager.loadModels(models)
        var decoder = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result: ASRResult
        do {
            result = try await manager.transcribe(fileURL, decoderState: &decoder)
        } catch {
            throw TranscriptionError(error.localizedDescription)
        }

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
