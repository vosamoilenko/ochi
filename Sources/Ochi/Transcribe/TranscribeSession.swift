import AppKit
import FluidAudio
import Foundation
import Observation

@MainActor
@Observable
final class TranscribeSession {
    enum State: Equatable {
        case idle
        case recording(live: String)
        case transcribing
        case downloading(what: String, fraction: Double)
        case failed(String)
    }

    private(set) var state: State = .idle {
        didSet {
            if !isRecording {
                cancelPromptTask?.cancel()
                cancelPromptTask = nil
                isAskingCancel = false
            }
        }
    }
    private(set) var isAskingCancel = false
    private(set) var recordingStartedAt: Date?
    private(set) var isWaitingForMic = false
    static let micWaitLimit: Duration = .milliseconds(400)
    /// Auto-dismisses the Esc cancel confirmation so an accidental Esc in another app never stays armed
    /// and hijacks a later Return keystroke.
    static let defaultCancelPromptLimit: Duration = .milliseconds(3500)
    var inputDeviceUID: String = ""

    var onTranscript: ((String, NSRunningApplication?) -> Void)?

    var onCopy: ((String) -> Void)?

    private(set) var lastTranscript: String?

    func copyLastTranscript() {
        lastTranscript.map { onCopy?($0) }
    }

    private let makeProvider: @MainActor () -> any TranscriptionProvider
    private let cancelPromptLimit: Duration

    private var recorder: MicRecorder?
    private var activeProvider: (any TranscriptionProvider)?
    private var activeStreaming: (any StreamingTranscriptionSession)?
    private var activeReuse: BatchWindowReuseContext?
    private var activeCoordinator: LiveResultCoordinator?
    /// Read at `startRecording`: by the time the transcript lands the user may have clicked elsewhere.
    private var dictationTarget: NSRunningApplication?
    private var liveTask: Task<Void, Never>?
    private var micWait: Task<Void, Never>?
    private var cancelPromptTask: Task<Void, Never>?
    private var work: Task<Void, Never>?
    /// A task, not the id, so a stop that lands before registration finishes can still withdraw the observer.
    private var progressWatch: Task<UUID, Never>?

    init(
        cancelPromptLimit: Duration = TranscribeSession.defaultCancelPromptLimit,
        makeProvider: @escaping @MainActor () -> any TranscriptionProvider
    ) {
        self.cancelPromptLimit = cancelPromptLimit
        self.makeProvider = makeProvider
    }

    var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    var meter: MicMeter? { recorder?.meter }

    // MARK: The mic

    func toggleRecording() {
        if isRecording { stopRecording() } else { startRecording() }
    }

    private func startRecording() {
        guard state == .idle || isFailure(state) else { return }
        if !Preferences.shared.hasUsedDictation {
            Preferences.shared.hasUsedDictation = true
        }
        let provider = makeProvider()
        let showsCaptions = Preferences.shared.viz.showsLiveTranscript
        let cleanFillers = Preferences.shared.cleanFillerWords
        let recorder = MicRecorder(
            deviceUID: inputDeviceUID.isEmpty ? nil : inputDeviceUID,
            writesAudioFile: !provider.prefersAudioSamples
        )
        let streaming = provider.makeStreamingSession(
            publishCaptions: showsCaptions,
            cleanFillers: cleanFillers
        ) { [weak self, weak recorder] text in
            guard let self, let recorder, self.recorder === recorder else { return }
            self.state = .recording(live: text)
        }
        let onSamples: (@Sendable ([Float]) -> Void)? = streaming.map { session in
            { @Sendable samples in session.enqueue(samples) }
        }
        do {
            let stream = try recorder.start(
                onLive: { [weak self, weak recorder] in
                    guard let self, let recorder, self.recorder === recorder else { return }
                    self.micIsLive()
                },
                onFailure: { [weak self, weak recorder] message in
                    guard let self, let recorder, self.recorder === recorder else { return }
                    self.discardRecording()
                    self.state = .failed(message)
                },
                onSamples: onSamples
            )
            self.recorder = recorder
            self.activeProvider = provider
            self.activeStreaming = streaming
            dictationTarget = NSWorkspace.shared.frontmostApplication
            state = .recording(live: "")
            if streaming == nil {
                let reuse = BatchWindowReuseContext(maximumEntries: 32)
                self.activeReuse = reuse
                let coordinator = LiveResultCoordinator()
                self.activeCoordinator = coordinator
                // Always warm Parakeet, settle endpoints during pauses, and pre-decode completed 15 s windows
                // while recording for batch sample providers; also run live captions when enabled for file providers.
                if provider.prefersAudioSamples || showsCaptions {
                    liveTask = Task.detached(priority: .userInitiated) { [weak self, weak recorder] in
                        guard !Task.isCancelled else { return }
                        // A failed preview must still allow the complete recording to be transcribed on stop.
                        try? await LiveTranscription.run(
                            snapshot: stream.snapshot,
                            updates: stream.updates,
                            reuse: reuse,
                            coordinator: coordinator,
                            publishCaptions: showsCaptions
                        ) { [weak self, weak recorder] text in
                            guard let self, let recorder, self.recorder === recorder else { return }
                            self.state = .recording(live: text)
                        }
                    }
                }
            }
            micWait = Task { [weak self] in
                try? await Task.sleep(for: Self.micWaitLimit)
                guard let self, !Task.isCancelled, self.recorder === recorder else { return }
                self.isWaitingForMic = true
            }
        } catch {
            streaming?.cancel()
            state = .failed(message(for: error))
        }
    }

    private func micIsLive() {
        endMicWait()
        recordingStartedAt = Date()
    }

    private func endMicWait() {
        micWait?.cancel()
        micWait = nil
        isWaitingForMic = false
    }

    private func stopRecording() {
        guard isRecording, let recorder else { return }
        // Cancel the outer preview loop before stopping the recorder so no new live pass starts on the drained
        // tail. An already-running endpoint pass stays alive inside `coordinator` for Path 2 adoption.
        let pendingLive = liveTask
        pendingLive?.cancel()
        liveTask = nil
        let recording = recorder.stopRecording()
        let frames = recorder.frameCount
        self.recorder = nil
        let provider = activeProvider ?? makeProvider()
        activeProvider = nil
        let streaming = activeStreaming
        activeStreaming = nil
        let reuse = activeReuse
        activeReuse = nil
        let coordinator = activeCoordinator
        activeCoordinator = nil
        recordingStartedAt = nil
        endMicWait()

        guard let recording else {
            streaming?.cancel()
            coordinator?.cancelAll()
            state = .failed(
                frames == 0
                    ? "The microphone could not be started."
                    : "That was too short to transcribe."
            )
            return
        }

        let target = dictationTarget
        dictationTarget = nil

        // Path 1 (0 ms): endpoint decode already settled with trailing silence and zero speech arrived after it.
        if streaming == nil,
           provider.prefersAudioSamples,
           case .samples(let snapshot) = recording,
           let instant = coordinator?.tryInstantResolve(finalSnapshot: snapshot)
        {
            coordinator?.cancelAll()
            let cleaned = TranscriptCleaner.clean(
                instant.text,
                removeFillers: Preferences.shared.cleanFillerWords
            )
            lastTranscript = cleaned
            onTranscript?(cleaned, target)
            state = .idle
            return
        }

        state = .transcribing
        work = Task { [weak self] in
            await self?.finishRecording(
                recording,
                provider: provider,
                streaming: streaming,
                reuse: reuse,
                coordinator: coordinator,
                pendingLive: pendingLive,
                into: target
            )
        }
    }

    func finishRecording(
        _ recording: MicRecorder.Recording,
        provider: any TranscriptionProvider,
        streaming: (any StreamingTranscriptionSession)? = nil,
        reuse: BatchWindowReuseContext?,
        coordinator: LiveResultCoordinator? = nil,
        pendingLive: Task<Void, Never>?,
        into target: NSRunningApplication?
    ) async {
        defer {
            if case .file(let url) = recording {
                try? FileManager.default.removeItem(at: url)
            }
            stopWatchingDownloads()
        }
        watchDownloads()
        do {
            let segments: [TranscriptSegment]
            switch recording {
            case .samples(let snapshot):
                if let streaming {
                    segments = try await streaming.finish(fallbackSamples: snapshot.samples)
                } else if provider.prefersAudioSamples,
                          let settled = await coordinator?.resolveAtStop(finalSnapshot: snapshot)
                {
                    // Path 1 / Path 2: reuse settled or adopt an in-flight endpoint pass without cancelling it.
                    segments = settled.segments
                } else {
                    if provider.prefersAudioSamples {
                        await pendingLive?.value
                    }
                    segments = try await provider.transcribe(samples: snapshot.samples, reuse: reuse)
                }
            case .file(let url):
                streaming?.cancel()
                coordinator?.cancelAll()
                segments = try await provider.transcribe(fileURL: url)
            }
            let text = TranscriptFormatter.plain(
                segments,
                cleanFillers: Preferences.shared.cleanFillerWords
            )
            guard !text.isEmpty else {
                throw TranscriptionError("No speech was found.")
            }
            lastTranscript = text
            onTranscript?(text, target)
            state = .idle
        } catch {
            state = .failed(message(for: error))
        }
    }

    // MARK: Cancelling a recording

    func askCancel() {
        guard isRecording else { return }
        isAskingCancel = true
        cancelPromptTask?.cancel()
        let limit = cancelPromptLimit
        cancelPromptTask = Task { [weak self] in
            do {
                try await Task.sleep(for: limit)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.isAskingCancel else { return }
            self.keepRecording()
        }
    }

    func keepRecording() {
        cancelPromptTask?.cancel()
        cancelPromptTask = nil
        isAskingCancel = false
    }

    func cancelRecording() {
        cancelPromptTask?.cancel()
        cancelPromptTask = nil
        isAskingCancel = false
        guard isRecording else { return }
        paneClosed()
    }

    func paneClosed() {
        discardRecording()
        switch state {
        case .transcribing, .downloading: break
        default:
            state = .idle
        }
    }

    private func discardRecording() {
        liveTask?.cancel()
        liveTask = nil
        activeStreaming?.cancel()
        activeStreaming = nil
        activeCoordinator?.cancelAll()
        activeCoordinator = nil
        if isRecording {
            recorder?.discard()
            recorder = nil
            activeProvider = nil
            activeReuse = nil
            recordingStartedAt = nil
            dictationTarget = nil
            endMicWait()
        }
    }

    func setStateForTesting(_ next: State) {
        state = next
    }

    // MARK: First-run downloads

    private func watchDownloads() {
        guard progressWatch == nil else { return }
        let handler: @Sendable (SpeechModels.Progress?) -> Void = { [weak self] progress in
            Task { @MainActor in self?.apply(download: progress) }
        }
        progressWatch = Task { await SpeechModels.shared.observe(handler) }
    }

    private func apply(download progress: SpeechModels.Progress?) {
        switch (state, progress) {
        case (.transcribing, .some(let progress)), (.downloading, .some(let progress)):
            state = .downloading(what: progress.what, fraction: progress.fraction)
        case (.downloading, .none):
            state = .transcribing
        default:
            break
        }
    }

    private func stopWatchingDownloads() {
        guard let watch = progressWatch else { return }
        progressWatch = nil
        Task { await SpeechModels.shared.stopObserving(await watch.value) }
    }

    // MARK: Helpers

    private func isFailure(_ state: State) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private func message(for error: any Error) -> String {
        (error as? TranscriptionError)?.description ?? error.localizedDescription
    }
}
