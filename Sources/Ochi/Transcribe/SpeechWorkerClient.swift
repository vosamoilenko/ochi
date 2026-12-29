import Darwin
import Foundation
import OchiWire
import Synchronization

/// The helper went away (crash, idle exit, kill) before it answered. The request itself may be fine on a new helper.
struct SpeechWorkerConnectionError: LocalizedError, Equatable {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
}

/// Manages the out-of-process `OchiSpeechWorker` helper binary over binary-framed stdio pipes.
///
/// Running CoreML/ANE/E5RT speech inference in a short-lived helper process keeps Ochi's main UI
/// process free of ~40 MB/dictation CoreML heap fragmentation; when the helper exits after 15 min
/// idle or on critical memory pressure, macOS reclaims 100% of its pages immediately.
actor SpeechWorkerClient {
    static let shared = SpeechWorkerClient()

    private let customExecutableURL: URL?
    private let extraArguments: [String]

    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var generation = 0

    /// Synchronous process handle mirror so `applicationWillTerminate` can signal EOF/SIGTERM without awaiting.
    private nonisolated let liveProcess = Mutex<Process?>(nil)

    private var pendingReady: [String: CheckedContinuation<Void, any Error>] = [:]
    private var pendingResults: [String: CheckedContinuation<String, any Error>] = [:]
    private var pendingPongs: [String: CheckedContinuation<Void, any Error>] = [:]
    private var partialHandlers: [String: @Sendable (String) -> Void] = [:]
    /// The helper each streaming session began on; a replacement knows nothing about the session.
    private var streamGenerations: [String: Int] = [:]
    private var activeDownloads: [String: (token: Int, progress: @Sendable (Double) -> Void)] = [:]

    init(executableURL: URL? = nil, arguments: [String] = []) {
        self.customExecutableURL = executableURL
        self.extraArguments = arguments
    }

    var isRunning: Bool {
        process?.isRunning == true
    }

    nonisolated var isWorkerAvailable: Bool {
        resolveExecutableURL() != nil
    }

    nonisolated func resolveExecutableURL() -> URL? {
        if let customExecutableURL {
            return FileManager.default.isExecutableFile(atPath: customExecutableURL.path)
                ? customExecutableURL
                : nil
        }
        if ProcessInfo.processInfo.environment["OCHI_SPEECH_IN_PROCESS"] == "1" {
            return nil
        }

        var candidates: [URL] = []
        // 1. Production app bundle: Ochi.app/Contents/Helpers/ochi-speech-worker
        candidates.append(
            Bundle.main.bundleURL
                .appendingPathComponent("Contents/Helpers/ochi-speech-worker")
        )
        // 2. Sibling of main executable (swift run / dev builds)
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(execDir.appendingPathComponent("ochi-speech-worker"))
            candidates.append(execDir.appendingPathComponent("OchiSpeechWorker"))
        }
        // 3. Sibling of argv[0]
        if let argv0 = ProcessInfo.processInfo.arguments.first {
            let dir = URL(fileURLWithPath: argv0).deletingLastPathComponent()
            candidates.append(dir.appendingPathComponent("OchiSpeechWorker"))
            candidates.append(dir.appendingPathComponent("ochi-speech-worker"))
        }

        let fm = FileManager.default
        for url in candidates {
            if fm.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    // MARK: - Public RPCs

    func ping() async throws {
        try ensureRunning()
        let id = UUID().uuidString
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
            pendingPongs[id] = cont
            if !sendRequest(.ping(id: id)) {
                pendingPongs.removeValue(forKey: id)?.resume(throwing: Self.pipeClosed)
            }
        }
    }

    func prewarm(model: SpeechWorkerModel) async {
        guard isWorkerAvailable else { return }
        switch model {
        case .englishUnified:
            guard UnifiedSpeechEngine.isModelCached() else { return }
        case .multilingualV3:
            guard SpeechModels.isV3Cached() else { return }
        }
        guard (try? ensureRunning()) != nil else { return }
        _ = sendRequest(.prewarm(model: model))
    }

    func beginStreaming(
        sessionID: String,
        model: SpeechWorkerModel,
        useVAD: Bool,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws {
        // `cancel()` marks the calling task before it sends its own request, so a `begin` that lost that race
        // stops here. Sent anyway, it would open a session nobody ends and keep the helper alive for good.
        try Task.checkCancellation()
        try ensureRunning()
        partialHandlers[sessionID] = onPartial
        streamGenerations[sessionID] = generation
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
            pendingReady[sessionID] = cont
            if !sendRequest(.begin(sessionID: sessionID, model: model, useVAD: useVAD)) {
                partialHandlers.removeValue(forKey: sessionID)
                pendingReady.removeValue(forKey: sessionID)?.resume(throwing: Self.pipeClosed)
            }
        }
    }

    func feedPCM(_ samples: [Float]) {
        guard !samples.isEmpty, let fd = stdinPipe?.fileHandleForWriting.fileDescriptor, process?.isRunning == true else {
            return
        }
        let frame = SpeechWireFrame.encodePCM(samples)
        if !SpeechWireFrame.writeAll(frame, to: fd) {
            handleDisconnect(generation: generation)
        }
    }

    func finishStreaming(sessionID: String) async throws -> String {
        let began = streamGenerations.removeValue(forKey: sessionID)
        defer { partialHandlers.removeValue(forKey: sessionID) }
        guard process?.isRunning == true, began == generation else {
            throw SpeechWorkerConnectionError("Speech helper exited before finishing.")
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, any Error>) in
            pendingResults[sessionID] = cont
            if !sendRequest(.finish(sessionID: sessionID)) {
                pendingResults.removeValue(forKey: sessionID)?.resume(throwing: Self.pipeClosed)
            }
        }
    }

    func cancelStreaming(sessionID: String) {
        partialHandlers.removeValue(forKey: sessionID)
        streamGenerations.removeValue(forKey: sessionID)
        _ = sendRequest(.cancel(sessionID: sessionID))
    }

    /// Retried once when the helper goes away: it may have been exiting for idleness just as this was sent.
    func transcribeFile(path: String, model: SpeechWorkerModel, useVAD: Bool) async throws -> String {
        do {
            return try await sendFile(path: path, model: model, useVAD: useVAD)
        } catch is SpeechWorkerConnectionError {
            return try await sendFile(path: path, model: model, useVAD: useVAD)
        }
    }

    /// Retried once, like `transcribeFile`.
    func transcribeSamples(_ samples: [Float], model: SpeechWorkerModel, useVAD: Bool) async throws -> String {
        do {
            return try await sendSamples(samples, model: model, useVAD: useVAD)
        } catch is SpeechWorkerConnectionError {
            return try await sendSamples(samples, model: model, useVAD: useVAD)
        }
    }

    private func sendFile(path: String, model: SpeechWorkerModel, useVAD: Bool) async throws -> String {
        try ensureRunning()
        let id = UUID().uuidString
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, any Error>) in
            pendingResults[id] = cont
            if !sendRequest(.transcribeFile(id: id, path: path, model: model, useVAD: useVAD)) {
                pendingResults.removeValue(forKey: id)?.resume(throwing: Self.pipeClosed)
            }
        }
    }

    private func sendSamples(_ samples: [Float], model: SpeechWorkerModel, useVAD: Bool) async throws -> String {
        try ensureRunning()
        let id = UUID().uuidString
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, any Error>) in
            pendingResults[id] = cont
            var sent = sendRequest(
                .transcribeSamples(id: id, model: model, useVAD: useVAD, sampleCount: samples.count)
            )
            var start = 0
            while sent, start < samples.count, let fd = stdinPipe?.fileHandleForWriting.fileDescriptor {
                let end = min(start + SpeechWireFrame.samplesPerFrame, samples.count)
                sent = SpeechWireFrame.writeAll(SpeechWireFrame.encodePCM(Array(samples[start..<end])), to: fd)
                start = end
            }
            if !sent {
                handleDisconnect(generation: generation)
                pendingResults.removeValue(forKey: id)?.resume(throwing: Self.pipeClosed)
            }
        }
    }

    func shutdown() {
        _ = sendRequest(.shutdown)
        try? stdinPipe?.fileHandleForWriting.close()
        let current = process
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        liveProcess.withLock { $0 = nil }
        if let current, current.isRunning {
            current.terminate()
        }
        failAllPending(with: TranscriptionError("Speech helper shut down."))
        clearDownloads()
    }

    nonisolated func terminateSynchronously() {
        let proc = liveProcess.withLock { store -> Process? in
            let current = store
            store = nil
            return current
        }
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    /// Not on the actor: a helper that stopped reading blocks the actor inside `write`, and only its death ends that.
    nonisolated func killWorker() {
        guard let proc = liveProcess.withLock({ $0 }), proc.isRunning else { return }
        Darwin.kill(proc.processIdentifier, SIGKILL)
    }

    // MARK: - Process Management

    private static let pipeClosed = SpeechWorkerConnectionError("Speech helper pipe closed.")

    private func ensureRunning() throws {
        if let process {
            if process.isRunning { return }
            // The exit can show here before the reader thread sees end of file. Requests still waiting on the old
            // helper have to fail now: once `generation` moves on, its disconnect is ignored and they would hang.
            handleDisconnect(generation: generation)
        }
        guard let url = resolveExecutableURL() else {
            throw TranscriptionError("Speech helper executable is not available.")
        }

        let stdin = Pipe()
        let stdout = Pipe()
        let proc = Process()
        proc.executableURL = url
        proc.arguments = extraArguments
        proc.standardInput = stdin
        proc.standardOutput = stdout
        // Inherit stderr so diagnostic logs from OchiSpeechWorker appear cleanly in system logs.
        proc.standardError = FileHandle.standardError

        try proc.run()

        generation += 1
        let gen = generation
        self.process = proc
        self.stdinPipe = stdin
        self.stdoutPipe = stdout
        liveProcess.withLock { $0 = proc }

        let readHandle = stdout.fileHandleForReading
        let readFD = readHandle.fileDescriptor
        Thread.detachNewThread { [weak self] in
            let decoder = JSONDecoder()
            while let frame = SpeechWireFrame.readNext(from: readFD) {
                guard case .json(let data) = frame,
                      let event = try? decoder.decode(SpeechWorkerEvent.self, from: data)
                else { continue }
                let sem = DispatchSemaphore(value: 0)
                Task { [weak self] in
                    await self?.handle(event: event, generation: gen)
                    sem.signal()
                }
                sem.wait()
            }
            try? readHandle.close()
            Task { [weak self] in
                await self?.handleDisconnect(generation: gen)
            }
        }
    }

    @discardableResult
    private func sendRequest(_ request: SpeechWorkerRequest) -> Bool {
        guard let fd = stdinPipe?.fileHandleForWriting.fileDescriptor,
              process?.isRunning == true,
              let data = try? SpeechWireFrame.encodeJSON(request)
        else { return false }
        let ok = SpeechWireFrame.writeAll(data, to: fd)
        if !ok {
            handleDisconnect(generation: generation)
        }
        return ok
    }

    private func handle(event: SpeechWorkerEvent, generation gen: Int) async {
        guard gen == generation else { return }
        switch event {
        case .pong(let id):
            pendingPongs.removeValue(forKey: id)?.resume()

        case .ready(let sessionID):
            pendingReady.removeValue(forKey: sessionID)?.resume()

        case .partial(let sessionID, let text):
            partialHandlers[sessionID]?(text)

        case .progress(let what, let fraction):
            if let fraction {
                let entry: (token: Int, progress: @Sendable (Double) -> Void)
                if let existing = activeDownloads[what] {
                    entry = existing
                } else {
                    let started = await SpeechModels.shared.beginExternalDownload(what)
                    activeDownloads[what] = started
                    entry = started
                }
                entry.progress(fraction)
            } else if let finished = activeDownloads.removeValue(forKey: what) {
                await SpeechModels.shared.endExternalDownload(finished.token)
            }

        case .result(let id, let text):
            pendingResults.removeValue(forKey: id)?.resume(returning: text)

        case .error(let id, let message):
            let err = TranscriptionError(message)
            partialHandlers.removeValue(forKey: id)
            streamGenerations.removeValue(forKey: id)
            if let ready = pendingReady.removeValue(forKey: id) {
                ready.resume(throwing: err)
            }
            if let res = pendingResults.removeValue(forKey: id) {
                res.resume(throwing: err)
            }
            if let pong = pendingPongs.removeValue(forKey: id) {
                pong.resume(throwing: err)
            }
        }
    }

    private func handleDisconnect(generation gen: Int) {
        guard gen == generation else { return }
        try? stdinPipe?.fileHandleForWriting.close()
        // A helper that closed its pipe but is still alive would otherwise be left behind with nobody to stop it.
        killWorker()
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        liveProcess.withLock { $0 = nil }
        failAllPending(with: SpeechWorkerConnectionError("Speech helper disconnected."))
        clearDownloads()
    }

    private func failAllPending(with error: any Error) {
        let ready = pendingReady
        pendingReady.removeAll()
        for cont in ready.values { cont.resume(throwing: error) }

        let results = pendingResults
        pendingResults.removeAll()
        for cont in results.values { cont.resume(throwing: error) }

        let pongs = pendingPongs
        pendingPongs.removeAll()
        for cont in pongs.values { cont.resume(throwing: error) }

        partialHandlers.removeAll()
        streamGenerations.removeAll()
    }

    private func clearDownloads() {
        let downloads = activeDownloads
        activeDownloads.removeAll()
        for entry in downloads.values {
            Task { await SpeechModels.shared.endExternalDownload(entry.token) }
        }
    }
}
