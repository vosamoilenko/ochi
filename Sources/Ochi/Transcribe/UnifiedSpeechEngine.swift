import AVFoundation
import CoreML
import FluidAudio
import Foundation
import OchiWire

/// Runs English-only streaming Parakeet Unified 0.6B (`int8`, `[70, 7, 7]` 1120 ms tier)
/// fronted by Silero VAD (`VadManager`) for real-time speech gating and low-latency stop flush.
actor UnifiedSpeechEngine {
    static let shared = UnifiedSpeechEngine()

    /// `[70, 7, 7]` (1120 ms tier) achieves the best LibriSpeech streaming WER (2.25% vs 2.47% for 2080 ms)
    /// at half the look-ahead latency, with native Swift mel extraction and `int8` ANE weights (~565 MB).
    static let defaultConfig = UnifiedConfig(
        leftFrames: 70,
        chunkFrames: 7,
        rightFrames: 7,
        family: .parakeetEnglish
    )
    static let defaultPrecision: UnifiedEncoderPrecision = .int8

    private static let pcmFormat16kMono = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    private var asrManager: StreamingUnifiedAsrManager?
    private var vadManager: VadManager?
    private var vadLoadFailed = false

    private var gate = VadSpeechGate()
    private var vadStreamState = VadStreamState.initial()
    private var useVADForSession = true
    private var activeSession = false
    private var lastPartial = ""

    // MARK: - Cache inspection (never triggers downloads)

    static func modelsBaseDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("FluidAudio", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    static func isModelCached(
        config: UnifiedConfig = defaultConfig,
        precision: UnifiedEncoderPrecision = defaultPrecision
    ) -> Bool {
        let dir = modelsBaseDirectory().appendingPathComponent(config.family.repo.folderName)
        let required = [
            config.family.streamingEncoderFile(precision: precision, contextSuffix: config.contextSuffix),
            config.family.decoderFile,
            config.family.jointDecisionFile,
            config.family.vocab,
        ]
        return required.allSatisfy {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
    }

    static func isVadCached() -> Bool {
        let dir = modelsBaseDirectory().appendingPathComponent(Repo.vad.folderName)
        return ModelNames.VAD.requiredModels.allSatisfy {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
    }

    // MARK: - Lifecycle

    func prewarm() async {
        guard Self.isModelCached() else { return }
        _ = try? await ensureAsrLoaded(reportProgress: false)
        if Self.isVadCached() {
            _ = await ensureVadLoadedBestEffort(reportProgress: false)
        }
    }

    func unload() async {
        activeSession = false
        gate.reset()
        vadStreamState = VadStreamState.initial()
        lastPartial = ""
        if let asrManager {
            await asrManager.cleanup()
        }
        asrManager = nil
        vadManager = nil
        vadLoadFailed = false
    }

    // MARK: - Streaming Session

    func beginSession(useVAD: Bool = true) async throws {
        let manager = try await ensureAsrLoaded(reportProgress: true)
        try await manager.reset()
        gate.reset()
        lastPartial = ""
        activeSession = true
        if useVAD {
            let vad = await ensureVadLoadedBestEffort(reportProgress: true)
            useVADForSession = (vad != nil)
            vadStreamState = VadStreamState.initial()
        } else {
            useVADForSession = false
            vadStreamState = VadStreamState.initial()
        }
    }

    /// Feeds 16 kHz mono Float32 samples into the active streaming session and returns the updated
    /// partial transcript whenever it changes.
    func feed(_ samples: [Float]) async throws -> String? {
        guard activeSession, !samples.isEmpty else { return nil }
        guard let manager = asrManager else { return nil }

        let speechSamples = await filterSpeech(samples)
        guard !speechSamples.isEmpty else { return nil }

        if let buffer = Self.makePCMBuffer(from: speechSamples) {
            try await manager.appendAudio(buffer)
            try await manager.processBufferedAudio()
        }

        let current = await manager.getPartialTranscript()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty, current != lastPartial else { return nil }
        lastPartial = current
        return current
    }

    /// Flushes remaining buffered audio and finishes decoding. If Silero VAD suppressed the entire
    /// recording (e.g. quiet/whispered speech) and `fallbackSamples` is non-empty, retries once on
    /// the raw audio so quiet utterances are never silently dropped.
    func finish(fallbackSamples: [Float]) async throws -> String {
        guard let manager = asrManager else {
            throw TranscriptionError("Speech model is not loaded.")
        }
        defer {
            activeSession = false
            gate.reset()
            lastPartial = ""
        }

        if useVADForSession {
            let tail = await flushSpeech()
            if !tail.isEmpty, let buffer = Self.makePCMBuffer(from: tail) {
                try await manager.appendAudio(buffer)
            }
        }

        var transcript: String
        if !useVADForSession || gate.emittedSampleCount > 0 {
            transcript = try await manager.finish()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            transcript = ""
        }

        // Silence-gate fallback: if VAD emitted nothing (or decoded empty) despite real audio, decode raw.
        if transcript.isEmpty, useVADForSession, !fallbackSamples.isEmpty {
            try await manager.reset()
            if let buffer = Self.makePCMBuffer(from: fallbackSamples) {
                try await manager.appendAudio(buffer)
                try await manager.processBufferedAudio()
            }
            transcript = try await manager.finish()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return transcript
    }

    func cancelSession() async {
        activeSession = false
        gate.reset()
        lastPartial = ""
        if let manager = asrManager {
            try? await manager.reset()
        }
    }

    /// Single-shot transcription for already-recorded 16 kHz mono samples or files.
    func transcribe(samples: [Float], useVAD: Bool = true) async throws -> String {
        try await beginSession(useVAD: useVAD)
        _ = try await feed(samples)
        return try await finish(fallbackSamples: samples)
    }

    func transcribe(fileURL: URL, useVAD: Bool = true) async throws -> String {
        let converter = AudioConverter(resamplerQuality: .balanced)
        let samples = try converter.resampleAudioFile(fileURL)
        return try await transcribe(samples: samples, useVAD: useVAD)
    }

    // MARK: - Helpers

    private func filterSpeech(_ samples: [Float]) async -> [Float] {
        guard useVADForSession, let vad = vadManager else {
            return samples
        }
        var localGate = gate
        var streamState = vadStreamState
        do {
            let gated = try await localGate.pushAsync(samples) { chunk in
                let result = try await vad.processStreamingChunk(chunk, state: streamState)
                streamState = result.state
                return result.probability
            }
            if activeSession {
                gate = localGate
                vadStreamState = streamState
            }
            return gated
        } catch {
            NSLog("UnifiedSpeechEngine: Silero VAD failed mid-stream (%@); bypassing VAD", error.localizedDescription)
            useVADForSession = false
            return gate.releaseHeldAudio() + samples
        }
    }

    private func flushSpeech() async -> [Float] {
        guard let vad = vadManager else { return gate.releaseHeldAudio() }
        var localGate = gate
        let streamState = vadStreamState
        do {
            let tail = try await localGate.flushAsync { chunk in
                try await vad.processStreamingChunk(chunk, state: streamState).probability
            }
            gate = localGate
            return tail
        } catch {
            NSLog("UnifiedSpeechEngine: Silero VAD failed at the end (%@)", error.localizedDescription)
            return gate.releaseHeldAudio()
        }
    }

    private func ensureAsrLoaded(reportProgress: Bool) async throws -> StreamingUnifiedAsrManager {
        if let asrManager { return asrManager }

        let needsDownload = !Self.isModelCached()
        let download = (reportProgress && needsDownload)
            ? await SpeechModels.shared.beginExternalDownload("English speech model")
            : nil
        defer {
            if let download {
                Task { await SpeechModels.shared.endExternalDownload(download.token) }
            }
        }

        let mlConfig = MLModelConfiguration()
        mlConfig.computeUnits = .cpuAndNeuralEngine
        let manager = StreamingUnifiedAsrManager(
            configuration: mlConfig,
            config: Self.defaultConfig,
            encoderPrecision: Self.defaultPrecision
        )
        try await manager.loadModels(to: nil, configuration: nil) { progress in
            download?.progress(progress.fractionCompleted)
        }
        self.asrManager = manager
        return manager
    }

    private func ensureVadLoadedBestEffort(reportProgress: Bool) async -> VadManager? {
        if let vadManager { return vadManager }
        if vadLoadFailed { return nil }

        let needsDownload = !Self.isVadCached()
        let download = (reportProgress && needsDownload)
            ? await SpeechModels.shared.beginExternalDownload("voice detector")
            : nil
        defer {
            if let download {
                Task { await SpeechModels.shared.endExternalDownload(download.token) }
            }
        }

        do {
            let vadConfig = VadConfig(defaultThreshold: VadSpeechGate.defaultSpeechThreshold, computeUnits: .cpuAndNeuralEngine)
            let manager = try await VadManager(config: vadConfig) { progress in
                download?.progress(progress.fractionCompleted)
            }
            self.vadManager = manager
            return manager
        } catch {
            NSLog("UnifiedSpeechEngine: Silero VAD unavailable (%@); continuing without VAD", error.localizedDescription)
            vadLoadFailed = true
            return nil
        }
    }

    static func makePCMBuffer(from samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty else { return nil }
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: pcmFormat16kMono,
            frameCapacity: AVAudioFrameCount(samples.count)
        ), let dst = buffer.floatChannelData?[0] else {
            return nil
        }
        samples.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            dst.update(from: base, count: samples.count)
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }
}
