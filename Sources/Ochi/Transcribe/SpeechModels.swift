import CoreML
import FluidAudio
import Foundation

actor SpeechModels {
    static let shared = SpeechModels()

    struct Progress: Equatable, Sendable {
        var what: String
        var fraction: Double
    }

    /// Keep Parakeet warm across an entire working session (60 min).
    /// Critical macOS memory pressure still evicts immediately via `handleMemoryPressure`;
    /// transient `.warning` pressure is ignored to avoid repeated ~450 MB CoreML/ANE AOT recompiles.
    static let idleLimit: Duration = .seconds(3600)
    private let idleLimit: Duration

    private(set) var progress: Progress?
    private var observers: [UUID: @Sendable (Progress?) -> Void] = [:]

    /// The SDKs call progress back from their own threads; a callback from an ended load is dropped,
    /// or a late fraction would put back a bar nothing clears.
    private var nextLoadToken = 0
    private var activeLoads: Set<Int> = []

    /// Idle eviction waits for zero leases: a dictation longer than `idleLimit` must still find its weights at the end.
    private var leases = 0

    private var asr: AsrModels?
    private var cachedManager: AsrManager?
    private var cachedDecoderLayers = 2
    private var asrLoad: Task<AsrModels, any Error>?
    private var lastUse = ContinuousClock.now
    private var idleEviction: Task<Void, Never>?
    private let memoryPressure: any DispatchSourceMemoryPressure

    /// Test seam: exercises eviction, leases, and retry without loading CoreML weights.
    private var testResident = false
    private var testLoad: Task<Void, any Error>?

    init(idleLimit: Duration = SpeechModels.idleLimit) {
        self.idleLimit = idleLimit
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: .critical,
            queue: .global(qos: .utility)
        )
        memoryPressure = source
        source.setEventHandler { [weak self, weak source] in
            let critical = source?.data.contains(.critical) ?? true
            Task { await self?.handleMemoryPressure(critical: critical) }
        }
        source.activate()
    }

    deinit {
        memoryPressure.cancel()
    }

    func asrModels() async throws -> AsrModels {
        touch()
        if let asr { return asr }
        if let asrLoad { return try await asrLoad.value }
        // The weights are read into memory on first dictation and after idle eviction. Only a missing
        // folder is a download, and only a download is reported: a load from disk shows as transcribing.
        let cacheDir = AsrModels.defaultCacheDirectory(for: .v3)
        let isCached = AsrModels.modelsExist(at: cacheDir)
        let download = isCached ? nil : beginLoad("speech model")
        let task = Task<AsrModels, any Error> {
            if isCached {
                // Fast local load skips ModelHub/HuggingFace layout re-scans and encoder ladder probing.
                let local = Task.detached(priority: .userInitiated) {
                    try AsrModels.loadLocal(from: cacheDir, version: .v3)
                }
                if let models = try? await local.value {
                    return models
                }
                try Task.checkCancellation()
            }
            return try await AsrModels.downloadAndLoad(version: .v3) { download?.progress($0.fractionCompleted) }
        }
        asrLoad = task
        defer {
            asrLoad = nil
            if let download { endLoad(download.token) }
        }
        let models = try await task.value
        // Check the inner load task, not the caller's task: a cancelled live preview must not discard loaded
        // weights, while a critical-pressure `unload()` cancels `task` so its result is not re-cached.
        if !task.isCancelled {
            asr = models
            let manager = AsrManager(config: ParakeetTranscriptionProvider.asrConfig, models: models)
            cachedManager = manager
            cachedDecoderLayers = await manager.decoderLayerCount
            // Re-arm eviction in case `unload()` cleared `idleEviction` while `asrLoad` was in flight.
            touch()
        }
        return models
    }

    /// Returns the persistent, already-configured `AsrManager` so callers never pay per-utterance
    /// vocabulary scanning, `AudioConverter` setup, or `MLArrayCache` re-warming.
    func asrManager() async throws -> (manager: AsrManager, decoderLayers: Int) {
        touch()
        if let cachedManager {
            return (cachedManager, cachedDecoderLayers)
        }
        let models = try await asrModels()
        if let cachedManager {
            return (cachedManager, cachedDecoderLayers)
        }
        let manager = AsrManager(config: ParakeetTranscriptionProvider.asrConfig, models: models)
        let layers = await manager.decoderLayerCount
        if asr != nil {
            cachedManager = manager
            cachedDecoderLayers = layers
        }
        return (manager, layers)
    }

    static func isV3Cached() -> Bool {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3))
    }

    /// Warm Parakeet weights and run a one-time silent ANE pass when weights are already cached on disk
    /// (never triggers a network download) so the first real utterance hits a hot ANE plan (~50 ms).
    func prewarm() async {
        guard Self.isV3Cached() else { return }
        let wasLoaded = cachedManager != nil
        guard let (manager, layers) = try? await asrManager() else { return }
        if !wasLoaded, leases == 0 {
            var decoder = TdtDecoderState.make(decoderLayers: layers)
            let silence = [Float](repeating: 0, count: 16_000)
            _ = try? await manager.transcribe(silence, decoderState: &decoder)
        }
    }

    // MARK: Eviction

    func acquire() {
        leases += 1
        touch()
    }

    func release() {
        leases = max(leases - 1, 0)
        touch()
    }

    func unload() {
        asrLoad?.cancel()
        asr = nil
        cachedManager = nil
        testLoad?.cancel()
        testResident = false
        idleEviction?.cancel()
        idleEviction = nil
    }

    func handleMemoryPressure(critical: Bool) {
        if critical {
            unload()
        }
    }

    var isLoaded: Bool { asr != nil || testResident }

    /// Lightweight resident loader used by unit tests to verify idle eviction, leases, and retry.
    func loadForTesting(_ work: @escaping @Sendable () async throws -> Void) async throws {
        touch()
        if testResident { return }
        if let testLoad {
            try await testLoad.value
            return
        }
        let task = Task<Void, any Error> { try await work() }
        testLoad = task
        defer { testLoad = nil }
        try await task.value
        if !task.isCancelled {
            testResident = true
            touch()
        }
    }

    private func touch() {
        lastUse = .now
        guard idleEviction == nil else { return }
        idleEviction = Task { [weak self] in
            while !Task.isCancelled {
                // Keep `self` scoped to the actor hop so the sleep does not retain test instances.
                guard let wait = await self?.nextEvictionDelay() else { return }
                try? await Task.sleep(for: wait)
            }
        }
    }

    private func nextEvictionDelay() -> Duration? {
        guard isLoaded || asrLoad != nil || testLoad != nil else {
            idleEviction = nil
            return nil
        }
        if leases > 0 { return idleLimit }
        let elapsed = ContinuousClock.now - lastUse
        if elapsed >= idleLimit {
            unload()
            return nil
        }
        return idleLimit - elapsed
    }

    // MARK: Progress

    func observe(_ handler: @escaping @Sendable (Progress?) -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        handler(progress)
        return id
    }

    func stopObserving(_ id: UUID) {
        observers[id] = nil
    }

    func beginExternalDownload(_ what: String) -> (token: Int, progress: @Sendable (Double) -> Void) {
        beginLoad(what)
    }

    func endExternalDownload(_ token: Int) {
        endLoad(token)
    }

    private func beginLoad(_ what: String) -> (token: Int, progress: @Sendable (Double) -> Void) {
        nextLoadToken += 1
        let token = nextLoadToken
        activeLoads.insert(token)
        return (token, { [weak self] fraction in
            Task { await self?.report(what, fraction, load: token) }
        })
    }

    private func endLoad(_ token: Int) {
        activeLoads.remove(token)
        if activeLoads.isEmpty { report(nil) }
    }

    private func report(_ what: String, _ fraction: Double, load token: Int) {
        guard activeLoads.contains(token) else { return }
        report(Progress(what: what, fraction: Self.quantizedFraction(fraction)))
    }

    static func quantizedFraction(_ fraction: Double) -> Double {
        (min(max(fraction, 0), 1) * 100).rounded() / 100
    }

    private func report(_ next: Progress?) {
        guard next != progress else { return }
        progress = next
        for handler in observers.values { handler(next) }
    }
}
