import AVFoundation
import CoreML
import Darwin
import FluidAudio
import Foundation
import OchiWire

/// Out-of-process speech inference helper for Ochi.
///
/// Isolates CoreML/ANE/E5RT model weights and malloc heap fragmentation from Ochi's main UI process.
/// Exits cleanly (`_exit(0)`) after `idleSeconds` without active work (default 15 minutes), on critical
/// macOS memory pressure once idle, or immediately on parent stdin EOF so 100% of CoreML pages return to macOS.
@main
struct OchiSpeechWorkerMain {
    static func main() async {
        // Never die on SIGPIPE if parent closes stdout; exit cleanly on write failure / stdin EOF instead.
        signal(SIGPIPE, SIG_IGN)
        // Ochi ignores SIGTERM, which a child inherits; without this its `terminate()` would do nothing here.
        signal(SIGTERM, SIG_DFL)

        let idleSeconds = parseIdleSeconds(CommandLine.arguments)
        let writer = FrameWriter(fd: STDOUT_FILENO)
        let runtime = WorkerRuntime(writer: writer, idleLimit: .seconds(idleSeconds))
        await runtime.startWatchdogs()

        // Read frames sequentially on a blocking thread so stdin EOF wakes us immediately.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Thread.detachNewThread {
                let decoder = JSONDecoder()
                var pendingBatch: (id: String, model: SpeechWorkerModel, useVAD: Bool, audio: SpeechSampleBatch)?

                func waitFor(_ work: @escaping @Sendable () async -> Void) {
                    let sem = DispatchSemaphore(value: 0)
                    Task {
                        await work()
                        sem.signal()
                    }
                    sem.wait()
                }

                func runBatchIfComplete() {
                    guard let batch = pendingBatch, batch.audio.isComplete else { return }
                    pendingBatch = nil
                    waitFor {
                        await runtime.handleTranscribeSamples(
                            id: batch.id,
                            samples: batch.audio.samples,
                            model: batch.model,
                            useVAD: batch.useVAD
                        )
                    }
                }

                while let frame = SpeechWireFrame.readNext(from: STDIN_FILENO) {
                    switch frame {
                    case .json(let data):
                        guard let request = try? decoder.decode(SpeechWorkerRequest.self, from: data) else {
                            continue
                        }
                        if case .shutdown = request {
                            done.resume()
                            return
                        }
                        if case .transcribeSamples(let id, let model, let useVAD, let sampleCount) = request {
                            pendingBatch = (id, model, useVAD, SpeechSampleBatch(expectedCount: sampleCount))
                            runBatchIfComplete()
                            continue
                        }
                        waitFor { await runtime.handle(request) }
                    case .pcm(let samples):
                        if pendingBatch != nil {
                            pendingBatch?.audio.append(samples)
                            runBatchIfComplete()
                        } else {
                            waitFor { await runtime.handlePCM(samples) }
                        }
                    }
                }
                done.resume()
            }
        }

        _exit(0)
    }

    private static func parseIdleSeconds(_ args: [String]) -> Double {
        if let idx = args.firstIndex(of: "--idle-seconds"),
           idx + 1 < args.count,
           let value = Double(args[idx + 1]),
           value > 0
        {
            return value
        }
        return 900 // 15 minutes
    }
}

private final class FrameWriter: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()

    init(fd: Int32) {
        self.fd = fd
    }

    func send(_ event: SpeechWorkerEvent) {
        guard let data = try? SpeechWireFrame.encodeJSON(event) else { return }
        lock.lock()
        let ok = SpeechWireFrame.writeAll(data, to: fd)
        lock.unlock()
        if !ok {
            _exit(0)
        }
    }
}

private actor WorkerRuntime {
    private static let unifiedConfig = UnifiedConfig(
        leftFrames: 70,
        chunkFrames: 7,
        rightFrames: 7,
        family: .parakeetEnglish
    )
    private static let unifiedPrecision: UnifiedEncoderPrecision = .int8
    private static let pcmFormat16kMono = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    /// Cap retained raw fallback audio at 5 minutes (~19 MB) so an extreme session stays bounded.
    private static let maxFallbackSamples = 16_000 * 300

    private let writer: FrameWriter
    private let idleLimit: Duration

    private var unifiedAsr: StreamingUnifiedAsrManager?
    private var vadManager: VadManager?
    private var vadLoadFailed = false

    private var v3Models: AsrModels?
    private var v3Manager: AsrManager?
    private var v3DecoderLayers = 2

    private var activeSessionID: String?
    private var activeModel: SpeechWorkerModel = .englishUnified
    private var activeUseVAD = true
    private var gate = VadSpeechGate()
    private var vadStreamState = VadStreamState.initial()
    private var fallbackSamples: [Float] = []
    private var lastPartial = ""

    private var busyCount = 0
    private var lastActivity = ContinuousClock.now
    private var exitWhenIdle = false
    private var idleTask: Task<Void, Never>?
    nonisolated(unsafe) private var pressureSource: DispatchSourceMemoryPressure?

    init(writer: FrameWriter, idleLimit: Duration) {
        self.writer = writer
        self.idleLimit = idleLimit
    }

    func startWatchdogs() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: .critical,
            queue: .global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { await self?.handleCriticalMemoryPressure() }
        }
        source.resume()
        pressureSource = source

        let checkInterval = min(idleLimit, .seconds(15))
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: checkInterval)
                guard let self else { return }
                await self.checkIdleExit()
            }
        }
    }

    private func handleCriticalMemoryPressure() {
        if busyCount == 0 && activeSessionID == nil {
            _exit(0)
        }
        exitWhenIdle = true
    }

    private func checkIdleExit() {
        guard busyCount == 0, activeSessionID == nil else { return }
        if exitWhenIdle || ContinuousClock.now - lastActivity >= idleLimit {
            _exit(0)
        }
    }

    private func touch() {
        lastActivity = .now
    }

    private func finishWork() {
        busyCount = max(0, busyCount - 1)
        lastActivity = .now
        if exitWhenIdle && busyCount == 0 && activeSessionID == nil {
            _exit(0)
        }
    }

    // MARK: - Requests

    func handle(_ request: SpeechWorkerRequest) async {
        touch()
        switch request {
        case .ping(let id):
            writer.send(.pong(id: id))

        case .prewarm(let model):
            busyCount += 1
            defer { finishWork() }
            await prewarm(model)

        case .begin(let sessionID, let model, let useVAD):
            busyCount += 1
            defer { finishWork() }
            do {
                activeSessionID = sessionID
                activeModel = model
                activeUseVAD = useVAD
                gate.reset()
                fallbackSamples.removeAll(keepingCapacity: true)
                lastPartial = ""

                switch model {
                case .englishUnified:
                    let manager = try await ensureUnifiedLoaded(reportProgress: true)
                    try await manager.reset()
                    if useVAD {
                        let vad = await ensureVadLoadedBestEffort(reportProgress: true)
                        activeUseVAD = (vad != nil)
                        vadStreamState = VadStreamState.initial()
                    } else {
                        vadStreamState = VadStreamState.initial()
                    }
                case .multilingualV3:
                    _ = try await ensureV3Loaded(reportProgress: true)
                }
                writer.send(.ready(sessionID: sessionID))
            } catch {
                activeSessionID = nil
                writer.send(.error(id: sessionID, message: error.localizedDescription))
            }

        case .finish(let sessionID):
            busyCount += 1
            defer {
                activeSessionID = nil
                gate.reset()
                fallbackSamples.removeAll(keepingCapacity: false)
                lastPartial = ""
                finishWork()
            }
            guard activeSessionID == sessionID else {
                writer.send(.error(id: sessionID, message: "No active speech session."))
                return
            }
            do {
                let text: String
                switch activeModel {
                case .englishUnified:
                    text = try await finishUnifiedSession()
                case .multilingualV3:
                    text = try await transcribeV3(samples: fallbackSamples)
                }
                writer.send(.result(id: sessionID, text: text))
            } catch {
                writer.send(.error(id: sessionID, message: error.localizedDescription))
            }

        case .cancel(let sessionID):
            guard activeSessionID == sessionID else { return }
            activeSessionID = nil
            gate.reset()
            fallbackSamples.removeAll(keepingCapacity: false)
            lastPartial = ""
            if let unifiedAsr {
                try? await unifiedAsr.reset()
            }
            if exitWhenIdle && busyCount == 0 {
                _exit(0)
            }

        case .transcribeFile(let id, let path, let model, let useVAD):
            busyCount += 1
            defer { finishWork() }
            do {
                let url = URL(fileURLWithPath: path)
                let text: String
                switch model {
                case .englishUnified:
                    let converter = AudioConverter(resamplerQuality: .balanced)
                    let samples = try converter.resampleAudioFile(url)
                    text = try await transcribeUnified(samples: samples, useVAD: useVAD)
                case .multilingualV3:
                    text = try await transcribeV3(fileURL: url)
                }
                writer.send(.result(id: id, text: text))
            } catch {
                writer.send(.error(id: id, message: error.localizedDescription))
            }

        case .transcribeSamples, .shutdown:
            break
        }
    }

    func handlePCM(_ samples: [Float]) async {
        touch()
        guard let sessionID = activeSessionID, !samples.isEmpty else { return }

        if fallbackSamples.count < Self.maxFallbackSamples {
            let room = Self.maxFallbackSamples - fallbackSamples.count
            fallbackSamples.append(contentsOf: samples.prefix(room))
        }

        guard activeModel == .englishUnified, let manager = unifiedAsr else { return }

        let speechSamples = await filterSpeech(samples)
        guard !speechSamples.isEmpty else { return }

        do {
            if let buffer = Self.makePCMBuffer(from: speechSamples) {
                try await manager.appendAudio(buffer)
                try await manager.processBufferedAudio()
            }
            let current = await manager.getPartialTranscript()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !current.isEmpty, current != lastPartial {
                lastPartial = current
                writer.send(.partial(sessionID: sessionID, text: current))
            }
        } catch {
            log("feed failed: \(error.localizedDescription)")
        }
    }

    func handleTranscribeSamples(
        id: String,
        samples: [Float],
        model: SpeechWorkerModel,
        useVAD: Bool
    ) async {
        touch()
        busyCount += 1
        defer { finishWork() }
        do {
            let text: String
            switch model {
            case .englishUnified:
                text = try await transcribeUnified(samples: samples, useVAD: useVAD)
            case .multilingualV3:
                text = try await transcribeV3(samples: samples)
            }
            writer.send(.result(id: id, text: text))
        } catch {
            writer.send(.error(id: id, message: error.localizedDescription))
        }
    }

    // MARK: - Unified English

    private func finishUnifiedSession() async throws -> String {
        guard let manager = unifiedAsr else {
            throw NSError(domain: "OchiSpeechWorker", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Speech model is not loaded."
            ])
        }

        if activeUseVAD {
            let tail = await flushSpeech()
            if !tail.isEmpty, let buffer = Self.makePCMBuffer(from: tail) {
                try await manager.appendAudio(buffer)
            }
        }

        var transcript: String
        if !activeUseVAD || gate.emittedSampleCount > 0 {
            transcript = try await manager.finish()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            transcript = ""
        }

        if transcript.isEmpty, activeUseVAD, !fallbackSamples.isEmpty {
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

    private func transcribeUnified(samples: [Float], useVAD: Bool) async throws -> String {
        let manager = try await ensureUnifiedLoaded(reportProgress: true)
        try await manager.reset()
        gate.reset()
        if useVAD {
            let vad = await ensureVadLoadedBestEffort(reportProgress: true)
            activeUseVAD = (vad != nil)
            vadStreamState = VadStreamState.initial()
        } else {
            activeUseVAD = false
        }

        let speech = activeUseVAD ? (await filterSpeech(samples) + flushSpeech()) : samples
        var transcript = ""
        if !speech.isEmpty, let buffer = Self.makePCMBuffer(from: speech) {
            try await manager.appendAudio(buffer)
            try await manager.processBufferedAudio()
            transcript = try await manager.finish().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if transcript.isEmpty, activeUseVAD, !samples.isEmpty {
            try await manager.reset()
            if let buffer = Self.makePCMBuffer(from: samples) {
                try await manager.appendAudio(buffer)
                try await manager.processBufferedAudio()
            }
            transcript = try await manager.finish().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return transcript
    }

    private func filterSpeech(_ samples: [Float]) async -> [Float] {
        guard activeUseVAD, let vad = vadManager else { return samples }
        var localGate = gate
        var streamState = vadStreamState
        do {
            let gated = try await localGate.pushAsync(samples) { chunk in
                let result = try await vad.processStreamingChunk(chunk, state: streamState)
                streamState = result.state
                return result.probability
            }
            gate = localGate
            vadStreamState = streamState
            return gated
        } catch {
            log("Silero VAD failed mid-stream (\(error.localizedDescription)); bypassing VAD")
            activeUseVAD = false
            return gate.releaseHeldAudio() + samples
        }
    }

    private func flushSpeech() async -> [Float] {
        guard activeUseVAD, let vad = vadManager else { return gate.releaseHeldAudio() }
        var localGate = gate
        let streamState = vadStreamState
        do {
            let tail = try await localGate.flushAsync { chunk in
                try await vad.processStreamingChunk(chunk, state: streamState).probability
            }
            gate = localGate
            return tail
        } catch {
            log("Silero VAD failed at the end of the stream (\(error.localizedDescription))")
            return gate.releaseHeldAudio()
        }
    }

    private func ensureUnifiedLoaded(reportProgress: Bool) async throws -> StreamingUnifiedAsrManager {
        if let unifiedAsr { return unifiedAsr }
        let needsDownload = !Self.isUnifiedCached()
        let writer = self.writer
        defer {
            if reportProgress && needsDownload {
                writer.send(.progress(what: "English speech model", fraction: nil))
            }
        }
        let mlConfig = MLModelConfiguration()
        mlConfig.computeUnits = .cpuAndNeuralEngine
        let manager = StreamingUnifiedAsrManager(
            configuration: mlConfig,
            config: Self.unifiedConfig,
            encoderPrecision: Self.unifiedPrecision
        )
        try await manager.loadModels(to: nil, configuration: nil) { progress in
            if reportProgress && needsDownload {
                writer.send(.progress(what: "English speech model", fraction: progress.fractionCompleted))
            }
        }
        self.unifiedAsr = manager
        return manager
    }

    private func ensureVadLoadedBestEffort(reportProgress: Bool) async -> VadManager? {
        if let vadManager { return vadManager }
        if vadLoadFailed { return nil }
        let needsDownload = !Self.isVadCached()
        let writer = self.writer
        defer {
            if reportProgress && needsDownload {
                writer.send(.progress(what: "voice detector", fraction: nil))
            }
        }
        do {
            let config = VadConfig(
                defaultThreshold: VadSpeechGate.defaultSpeechThreshold,
                computeUnits: .cpuAndNeuralEngine
            )
            let vad = try await VadManager(config: config) { progress in
                if reportProgress && needsDownload {
                    writer.send(.progress(what: "voice detector", fraction: progress.fractionCompleted))
                }
            }
            self.vadManager = vad
            return vad
        } catch {
            log("Silero VAD unavailable (\(error.localizedDescription)); continuing without VAD")
            vadLoadFailed = true
            return nil
        }
    }

    // MARK: - Multilingual v3

    private func ensureV3Loaded(reportProgress: Bool) async throws -> (AsrManager, Int) {
        if let v3Manager { return (v3Manager, v3DecoderLayers) }
        let cacheDir = AsrModels.defaultCacheDirectory(for: .v3)
        let isCached = AsrModels.modelsExist(at: cacheDir)
        let writer = self.writer
        defer {
            if reportProgress && !isCached {
                writer.send(.progress(what: "speech model", fraction: nil))
            }
        }
        let models: AsrModels
        if isCached, let local = try? AsrModels.loadLocal(from: cacheDir, version: .v3) {
            models = local
        } else {
            models = try await AsrModels.downloadAndLoad(version: .v3) { progress in
                if reportProgress && !isCached {
                    writer.send(.progress(what: "speech model", fraction: progress.fractionCompleted))
                }
            }
        }
        let manager = AsrManager(config: ASRConfig(parallelChunkConcurrency: 1), models: models)
        let layers = await manager.decoderLayerCount
        self.v3Models = models
        self.v3Manager = manager
        self.v3DecoderLayers = layers
        return (manager, layers)
    }

    private func transcribeV3(samples: [Float]) async throws -> String {
        let (manager, layers) = try await ensureV3Loaded(reportProgress: true)
        var decoder = TdtDecoderState.make(decoderLayers: layers)
        let result = try await manager.transcribe(samples, decoderState: &decoder)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func transcribeV3(fileURL: URL) async throws -> String {
        let (manager, layers) = try await ensureV3Loaded(reportProgress: true)
        var decoder = TdtDecoderState.make(decoderLayers: layers)
        let result = try await manager.transcribe(fileURL, decoderState: &decoder)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Prewarm & Cache Helpers

    private func prewarm(_ model: SpeechWorkerModel) async {
        switch model {
        case .englishUnified:
            guard Self.isUnifiedCached() else { return }
            _ = try? await ensureUnifiedLoaded(reportProgress: false)
            if Self.isVadCached() {
                _ = await ensureVadLoadedBestEffort(reportProgress: false)
            }
        case .multilingualV3:
            let cacheDir = AsrModels.defaultCacheDirectory(for: .v3)
            guard AsrModels.modelsExist(at: cacheDir) else { return }
            let wasLoaded = v3Manager != nil
            guard let (manager, layers) = try? await ensureV3Loaded(reportProgress: false) else { return }
            if !wasLoaded {
                var decoder = TdtDecoderState.make(decoderLayers: layers)
                let silence = [Float](repeating: 0, count: 16_000)
                _ = try? await manager.transcribe(silence, decoderState: &decoder)
            }
        }
    }

    private static func modelsBaseDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("FluidAudio", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    private static func isUnifiedCached() -> Bool {
        let dir = modelsBaseDirectory().appendingPathComponent(unifiedConfig.family.repo.folderName)
        let required = [
            unifiedConfig.family.streamingEncoderFile(
                precision: unifiedPrecision, contextSuffix: unifiedConfig.contextSuffix
            ),
            unifiedConfig.family.decoderFile,
            unifiedConfig.family.jointDecisionFile,
            unifiedConfig.family.vocab,
        ]
        return required.allSatisfy {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
    }

    private static func isVadCached() -> Bool {
        let dir = modelsBaseDirectory().appendingPathComponent(Repo.vad.folderName)
        return ModelNames.VAD.requiredModels.allSatisfy {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
    }

    private static func makePCMBuffer(from samples: [Float]) -> AVAudioPCMBuffer? {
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

    private func log(_ message: String) {
        fputs("OchiSpeechWorker: \(message)\n", stderr)
    }
}
