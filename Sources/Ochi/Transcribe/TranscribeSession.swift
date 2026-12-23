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
            if !isRecording { isAskingCancel = false }
        }
    }
    private(set) var isAskingCancel = false
    private(set) var recordingStartedAt: Date?
    private(set) var isWaitingForMic = false
    static let micWaitLimit: Duration = .milliseconds(400)
    var inputDeviceUID: String = ""

    var onTranscript: ((String, NSRunningApplication?) -> Void)?

    var onCopy: ((String) -> Void)?

    private(set) var lastTranscript: String?

    func copyLastTranscript() {
        lastTranscript.map { onCopy?($0) }
    }

    private let makeProvider: @MainActor () -> any TranscriptionProvider

    private var recorder: MicRecorder?
    private var activeProvider: (any TranscriptionProvider)?
    private var activeReuse: BatchWindowReuseContext?
    /// Read at `startRecording`: by the time the transcript lands the user may have clicked elsewhere.
    private var dictationTarget: NSRunningApplication?
    private var liveTask: Task<Void, Never>?
    private var micWait: Task<Void, Never>?
    private var work: Task<Void, Never>?
    /// A task, not the id, so a stop that lands before registration finishes can still withdraw the observer.
    private var progressWatch: Task<UUID, Never>?

    init(makeProvider: @escaping @MainActor () -> any TranscriptionProvider) {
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
        let provider = makeProvider()
        let recorder = MicRecorder(
            deviceUID: inputDeviceUID.isEmpty ? nil : inputDeviceUID,
            writesAudioFile: !provider.prefersAudioSamples
        )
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
                }
            )
            self.recorder = recorder
            self.activeProvider = provider
            let reuse = BatchWindowReuseContext(maximumEntries: 32)
            self.activeReuse = reuse
            dictationTarget = NSWorkspace.shared.frontmostApplication
            state = .recording(live: "")
            let showsCaptions = Preferences.shared.viz.showsLiveTranscript
            // Always warm Parakeet and pre-decode completed 15 s windows while recording for sample-based
            // providers; also run live captions when enabled for file-based providers.
            if provider.prefersAudioSamples || showsCaptions {
                liveTask = Task.detached(priority: .userInitiated) { [weak self, weak recorder] in
                    guard !Task.isCancelled else { return }
                    // A failed preview must still allow the complete recording to be transcribed on stop.
                    try? await LiveTranscription.run(
                        samples: stream.samples,
                        updates: stream.updates,
                        reuse: reuse,
                        publishCaptions: showsCaptions
                    ) { [weak self, weak recorder] text in
                        guard let self, let recorder, self.recorder === recorder else { return }
                        self.state = .recording(live: text)
                    }
                }
            }
            micWait = Task { [weak self] in
                try? await Task.sleep(for: Self.micWaitLimit)
                guard let self, !Task.isCancelled, self.recorder === recorder else { return }
                self.isWaitingForMic = true
            }
        } catch {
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
        // Cancel before stopping the recorder so the drained tail buffer never launches a live ML pass
        // that contends on ANE with the final transcription.
        let pendingLive = liveTask
        pendingLive?.cancel()
        liveTask = nil
        let recording = recorder.stopRecording()
        let frames = recorder.frameCount
        self.recorder = nil
        let provider = activeProvider ?? makeProvider()
        activeProvider = nil
        let reuse = activeReuse
        activeReuse = nil
        recordingStartedAt = nil
        endMicWait()

        guard let recording else {
            state = .failed(
                frames == 0
                    ? "The microphone could not be started."
                    : "That was too short to transcribe."
            )
            return
        }

        state = .transcribing
        let target = dictationTarget
        dictationTarget = nil
        work = Task { [weak self] in
            await self?.finishRecording(
                recording,
                provider: provider,
                reuse: reuse,
                pendingLive: pendingLive,
                into: target
            )
        }
    }

    func finishRecording(
        _ recording: MicRecorder.Recording,
        provider: any TranscriptionProvider,
        reuse: BatchWindowReuseContext?,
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
            // Let any in-flight cancelled Parakeet preview step finish (~0-40 ms) so the final pass
            // never contends on the ANE and sees any window just committed to `reuse`.
            if provider.prefersAudioSamples {
                await pendingLive?.value
            }
            let segments: [TranscriptSegment]
            switch recording {
            case .samples(let samples):
                segments = try await provider.transcribe(samples: samples, reuse: reuse)
            case .file(let url):
                segments = try await provider.transcribe(fileURL: url)
            }
            let text = TranscriptFormatter.plain(segments)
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
    }

    func keepRecording() {
        isAskingCancel = false
    }

    func cancelRecording() {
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
