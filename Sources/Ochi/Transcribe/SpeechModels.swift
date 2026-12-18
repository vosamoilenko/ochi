import CoreML
import FluidAudio
import Foundation

actor SpeechModels {
    static let shared = SpeechModels()

    struct Progress: Equatable, Sendable {
        var what: String
        var fraction: Double
    }

    static let idleLimit: Duration = .seconds(300)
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
    private var asrLoad: Task<AsrModels, any Error>?

    private var preview: StreamingNemotronAsrManager?
    private var previewInUse = false
    private var previewLoad: Task<Void, Never>?

    private var lastUse = ContinuousClock.now
    private var idleEviction: Task<Void, Never>?
    private let memoryPressure: any DispatchSourceMemoryPressure

    init(idleLimit: Duration = SpeechModels.idleLimit) {
        self.idleLimit = idleLimit
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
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
        // The weights are read into memory on every launch and after each idle eviction. Only a missing
        // folder is a download, and only a download is reported: a load from disk shows as transcribing.
        let isCached = AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3))
        let download = isCached ? nil : beginLoad("speech model")
        let task = Task<AsrModels, any Error> {
            try await AsrModels.downloadAndLoad(version: .v3) { download?.progress($0.fractionCompleted) }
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
            // Re-arm eviction in case `unload()` cleared `idleEviction` while `asrLoad` was in flight.
            touch()
        }
        return models
    }

    // MARK: English preview

    func prewarm() async {
        // Warm Parakeet first so a dictation right after launch does not share cold ANE compilation with the preview decoder.
        if AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3)) {
            _ = try? await asrModels()
        }
        await prepareCachedPreview()?.value
    }

    /// Only wait for a local load we started ourselves. An existing task may be a download.
    func prepareCachedPreview() -> Task<Void, Never>? {
        guard preview == nil, previewLoad == nil else { return nil }
        let directory = MLModelConfigurationUtils.defaultModelsDirectory(for: .nemotronStreaming560)
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        return preparePreview { try await $0.loadModels(from: directory) }
    }

    /// The decoder holds audio and tokens across chunks. Only one recording can use it until reset.
    func takePreview() -> StreamingNemotronAsrManager? {
        guard let preview, !previewInUse else { return nil }
        previewInUse = true
        return preview
    }

    func returnPreview(_ manager: StreamingNemotronAsrManager) async {
        await manager.setPartialCallback { _ in }
        await manager.reset()
        if manager === preview { previewInUse = false }
    }

    /// A download never holds up a recording. Parakeet covers this session while Nemotron loads.
    @discardableResult
    func preparePreview(
        load: @escaping @Sendable (StreamingNemotronAsrManager) async throws -> Void = { try await $0.loadModels() }
    ) -> Task<Void, Never>? {
        #if arch(arm64)
        guard preview == nil else { return nil }
        if let previewLoad { return previewLoad }
        touch()
        let task = Task(priority: .utility) {
            defer { previewLoad = nil }
            let manager = StreamingNemotronAsrManager(requestedChunkSize: .ms560)
            do {
                try await load(manager)
                guard !Task.isCancelled else { return }
                preview = manager
                touch()
            } catch {
                // Retry on a subsequent dictation. The final pass only depends on Parakeet.
            }
        }
        previewLoad = task
        return task
        #else
        return nil
        #endif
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
        previewLoad?.cancel()
        preview = nil
        previewInUse = false
        idleEviction?.cancel()
        idleEviction = nil
    }

    func handleMemoryPressure(critical: Bool) {
        previewLoad?.cancel()
        preview = nil
        previewInUse = false
        if critical || leases == 0 {
            unload()
        }
    }

    private var isLoaded: Bool { asr != nil || preview != nil }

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
        guard isLoaded || asrLoad != nil || previewLoad != nil else {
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
