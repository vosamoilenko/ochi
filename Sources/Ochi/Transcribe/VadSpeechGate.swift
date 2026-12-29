import FluidAudio
import Foundation

/// Streaming speech-activity gate with pre-speech ring buffering and trailing silence hold.
///
/// Mirrors the Silero VAD gating pipeline:
/// - Evaluates incoming 16 kHz mono audio in `VadManager.chunkSize` (4096-sample / 256 ms) chunks.
/// - Retains ~448 ms of pre-speech audio so onset consonants are never clipped when VAD triggers.
/// - Holds the gate open for ~1.5 s after speech drops below the negative threshold so natural
///   mid-sentence pauses stay continuous while long silence/hiss is excluded from ASR encoding.
struct VadSpeechGate: Sendable {
    static let chunkSize = VadManager.chunkSize
    static let defaultPrePadSamples = 7_168       // ~448 ms at 16 kHz
    static let defaultSilenceHoldChunks = 6       // ~1.536 s at 256 ms/chunk
    static let defaultSpeechThreshold: Float = 0.5
    static let defaultNegativeThreshold: Float = 0.35

    let prePadSamples: Int
    let silenceHoldChunks: Int
    let speechThreshold: Float
    let negativeThreshold: Float

    private var pending: [Float] = []
    private var prePad: [Float] = []
    private var isSpeaking = false
    private var silentChunks = 0

    private(set) var didDetectSpeech = false
    private(set) var emittedSampleCount = 0

    init(
        prePadSamples: Int = VadSpeechGate.defaultPrePadSamples,
        silenceHoldChunks: Int = VadSpeechGate.defaultSilenceHoldChunks,
        speechThreshold: Float = VadSpeechGate.defaultSpeechThreshold,
        negativeThreshold: Float = VadSpeechGate.defaultNegativeThreshold
    ) {
        self.prePadSamples = max(0, prePadSamples)
        self.silenceHoldChunks = max(1, silenceHoldChunks)
        self.speechThreshold = speechThreshold
        self.negativeThreshold = min(negativeThreshold, speechThreshold)
    }

    mutating func reset() {
        pending.removeAll(keepingCapacity: true)
        prePad.removeAll(keepingCapacity: true)
        isSpeaking = false
        silentChunks = 0
        didDetectSpeech = false
        emittedSampleCount = 0
    }

    /// Feeds incoming 16 kHz mono samples through a synchronous probability evaluator (used by tests)
    /// and returns any speech-gated samples ready to send to ASR.
    mutating func push(_ samples: [Float], evaluateChunk: ([Float]) -> Float) -> [Float] {
        guard !samples.isEmpty else { return [] }
        pending.append(contentsOf: samples)
        var emitted: [Float] = []

        while pending.count >= Self.chunkSize {
            let chunk = Array(pending.prefix(Self.chunkSize))
            pending.removeFirst(Self.chunkSize)
            let prob = evaluateChunk(chunk)
            apply(chunk: chunk, probability: prob, into: &emitted)
        }
        return emitted
    }

    /// Async counterpart used with `VadManager.processChunk(_:inputState:)`.
    mutating func pushAsync(
        _ samples: [Float],
        evaluateChunk: ([Float]) async throws -> Float
    ) async throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        pending.append(contentsOf: samples)
        var emitted: [Float] = []

        while pending.count >= Self.chunkSize {
            let chunk = Array(pending.prefix(Self.chunkSize))
            pending.removeFirst(Self.chunkSize)
            let prob = try await evaluateChunk(chunk)
            apply(chunk: chunk, probability: prob, into: &emitted)
        }
        return emitted
    }

    /// Flushes any remaining partial chunk at end-of-recording if the speech gate is open.
    mutating func flush() -> [Float] {
        defer {
            pending.removeAll(keepingCapacity: false)
            prePad.removeAll(keepingCapacity: false)
            isSpeaking = false
            silentChunks = 0
        }
        guard isSpeaking, !pending.isEmpty else { return [] }
        emittedSampleCount += pending.count
        return pending
    }

    private mutating func apply(chunk: [Float], probability: Float, into emitted: inout [Float]) {
        if probability >= speechThreshold {
            didDetectSpeech = true
            silentChunks = 0
            if !isSpeaking {
                isSpeaking = true
                if !prePad.isEmpty {
                    emitted.append(contentsOf: prePad)
                    emittedSampleCount += prePad.count
                    prePad.removeAll(keepingCapacity: true)
                }
            }
            emitted.append(contentsOf: chunk)
            emittedSampleCount += chunk.count
        } else if isSpeaking {
            emitted.append(contentsOf: chunk)
            emittedSampleCount += chunk.count
            if probability < negativeThreshold {
                silentChunks += 1
                if silentChunks >= silenceHoldChunks {
                    isSpeaking = false
                    silentChunks = 0
                    prePad.removeAll(keepingCapacity: true)
                }
            }
        } else {
            // Keep only the trailing `prePadSamples` of non-speech audio.
            guard prePadSamples > 0 else { return }
            prePad.append(contentsOf: chunk)
            if prePad.count > prePadSamples {
                prePad.removeFirst(prePad.count - prePadSamples)
            }
        }
    }
}
