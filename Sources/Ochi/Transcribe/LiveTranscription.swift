@preconcurrency import AVFoundation
import FluidAudio
import Foundation

enum LiveTranscription {
    // The default waits for 11 seconds plus 2 of lookahead before emitting any text.
    static let config = SlidingWindowAsrConfig(chunkSeconds: 0.8, rightContextSeconds: 0.48)

    /// Each snapshot can revise the last word. Keep only the tail that can fit in the recording UI.
    static func preview(confirmed: String, volatile: String) -> String {
        let limit = 160
        let parts = [confirmed, volatile].map {
            String($0.suffix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(parts.filter { !$0.isEmpty }.joined(separator: " ").suffix(limit))
    }

    static func run(
        buffers: AsyncStream<AVAudioPCMBuffer>,
        onText: @escaping @MainActor (String) -> Void
    ) async throws {
        await SpeechModels.shared.acquire()
        defer { Task { await SpeechModels.shared.release() } }
        // Prioritize Parakeet before warming the preview decoder so a cold start does not split ANE compile time
        // away from the model that actually produces the final paste.
        let models = try await SpeechModels.shared.asrModels()
        try Task.checkCancellation()
        if let local = await SpeechModels.shared.prepareCachedPreview() {
            await withTaskCancellationHandler {
                await local.value
            } onCancel: {
                local.cancel()
            }
        }
        try Task.checkCancellation()
        if let manager = await SpeechModels.shared.takePreview() {
            defer { Task(priority: .utility) { await SpeechModels.shared.returnPreview(manager) } }
            try await streamEnglish(manager, models: models, buffers: buffers, onText: onText)
            return
        }

        await SpeechModels.shared.preparePreview()
        let manager = SlidingWindowAsrManager(config: config)
        try await manager.loadModels(models)
        try await manager.startStreaming(source: .microphone)
        let updates = await manager.transcriptionUpdates
        let pump = Task {
            var previous = ""
            for await update in updates {
                guard !Task.isCancelled else { return }
                let text = preview(confirmed: update.confirmedTranscript, volatile: update.volatileTranscript)
                guard !text.isEmpty, text != previous else { continue }
                previous = text
                await onText(text)
            }
        }

        // MicRecorder buffers the newest audio while the model loads. A single consumer keeps it in order.
        for await buffer in buffers {
            guard !Task.isCancelled else { break }
            await manager.streamAudio(buffer)
        }
        pump.cancel()
        await manager.cancel()
    }

    private static func streamEnglish(
        _ manager: StreamingNemotronAsrManager,
        models: AsrModels,
        buffers: AsyncStream<AVAudioPCMBuffer>,
        onText: @escaping @MainActor (String) -> Void
    ) async throws {
        let (updates, continuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
        await manager.setPartialCallback { continuation.yield($0) }
        let pump = Task {
            var previous = ""
            for await snapshot in updates {
                guard !Task.isCancelled else { return }
                let text = preview(confirmed: "", volatile: snapshot)
                guard !text.isEmpty, text != previous else { continue }
                previous = text
                await onText(text)
            }
        }
        defer {
            continuation.finish()
            pump.cancel()
        }
        var opening = Opening()
        for await buffer in buffers {
            try Task.checkCancellation()
            _ = try await manager.process(audioBuffer: buffer)
            guard let samples = opening.append(buffer),
                  await manager.getPartialTranscript().isEmpty,
                  let draft = try? await firstWords(samples, models: models),
                  !Task.isCancelled else { continue }
            continuation.yield(draft)
        }
    }

    /// Try Parakeet once between Nemotron's first two chunks if the first one was silent.
    struct Opening {
        private let converter = AudioConverter()
        private var samples: [Float] = []
        private var done = false

        mutating func append(_ buffer: AVAudioPCMBuffer) -> [Float]? {
            guard !done else { return nil }
            guard let audio = try? converter.resampleBuffer(buffer) else {
                done = true
                return nil
            }
            let limit = 12_800 // 800 ms at 16 kHz
            if samples.isEmpty { samples.reserveCapacity(limit) }
            samples.append(contentsOf: audio.prefix(limit - samples.count))
            guard samples.count == limit else { return nil }
            done = true
            defer { samples = [] }
            return samples
        }
    }

    private static func firstWords(_ samples: [Float], models: AsrModels) async throws -> String {
        try Task.checkCancellation()
        let manager = AsrManager()
        try await manager.loadModels(models)
        var decoder = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        return try await manager.transcribe(samples, decoderState: &decoder).text
    }
}
