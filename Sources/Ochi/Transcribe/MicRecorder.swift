import Accelerate
import AVFoundation
import CoreAudio
import FluidAudio
import Synchronization

/// Resamples incoming microphone buffers to 16 kHz mono Float32 on the capture drain thread and tracks
/// per-20 ms adaptive speech energy so endpoint detection can settle Parakeet before the user taps Stop.
final class SampleAccumulator: @unchecked Sendable {
    static let sampleRate: Double = 16_000
    /// 20 ms analysis window at 16 kHz.
    static let vadFrameSamples = 320

    struct AudioSnapshot: Sendable {
        let samples: [Float]
        /// End sample index of the last frame above the adaptive speech threshold (0 if no speech detected).
        let lastSpeechSampleEnd: Int
        /// End sample index of the last frame above the strict quiet floor (conservative guard against clipping soft endings).
        let lastStrictActivitySampleEnd: Int

        var trailingSilenceSamples: Int {
            guard lastSpeechSampleEnd > 0 else { return 0 }
            return max(0, samples.count - lastSpeechSampleEnd)
        }
    }

    struct AudioProgress: Sendable {
        let sampleCount: Int
        let lastSpeechSampleEnd: Int
        let lastStrictActivitySampleEnd: Int

        var trailingSilenceSamples: Int {
            guard lastSpeechSampleEnd > 0 else { return 0 }
            return max(0, sampleCount - lastSpeechSampleEnd)
        }
    }

    private struct State {
        var samples: [Float] = []
        var noiseFloor: Float = 0.0015
        var hasNoiseSample = false
        var peakRMS: Float = 0
        var lastSpeechSampleEnd = 0
        var lastStrictActivitySampleEnd = 0
    }

    private let converterLock = Mutex<AudioConverter>(AudioConverter(resamplerQuality: .balanced))
    private let state = Mutex<State>(State())

    @discardableResult
    func append(_ buffer: AVAudioPCMBuffer) -> AudioProgress {
        appendWithSamples(buffer).progress
    }

    func appendWithSamples(_ buffer: AVAudioPCMBuffer) -> (progress: AudioProgress, samples: [Float]) {
        guard buffer.frameLength > 0 else { return (progress(), []) }
        let resampled: [Float]? = converterLock.withLock { converter in
            if let ok = try? converter.resampleBuffer(buffer) {
                return ok
            }
            // Recreate the converter once on error (e.g. Bluetooth HFP format/channel switch mid-recording).
            converter = AudioConverter(resamplerQuality: .balanced)
            do {
                return try converter.resampleBuffer(buffer)
            } catch {
                NSLog("SampleAccumulator: resample failed after reset (%@)", error.localizedDescription)
                return nil
            }
        }
        guard let resampled, !resampled.isEmpty else {
            return (progress(), [])
        }
        return (append(samples: resampled), resampled)
    }

    @discardableResult
    func append(samples chunk: [Float]) -> AudioProgress {
        guard !chunk.isEmpty else { return progress() }
        // Measure 20 ms frame RMS outside the mutex via Accelerate SIMD.
        var frameRMS: [(endOffset: Int, rms: Float)] = []
        frameRMS.reserveCapacity((chunk.count + Self.vadFrameSamples - 1) / Self.vadFrameSamples)
        chunk.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var offset = 0
            while offset < chunk.count {
                let len = min(Self.vadFrameSamples, chunk.count - offset)
                if len >= 64 {
                    var rms: Float = 0
                    vDSP_rmsqv(base + offset, 1, &rms, vDSP_Length(len))
                    frameRMS.append((offset + len, rms))
                }
                offset += len
            }
        }

        return state.withLock { store in
            let baseOffset = store.samples.count
            store.samples.append(contentsOf: chunk)

            for entry in frameRMS {
                let rms = entry.rms
                if rms > store.peakRMS { store.peakRMS = rms }
                if rms > 0 {
                    if !store.hasNoiseSample {
                        store.noiseFloor = min(max(rms, 0.0005), 0.008)
                        store.hasNoiseSample = true
                    } else if rms < store.noiseFloor {
                        store.noiseFloor = max(0.0005, store.noiseFloor * 0.75 + rms * 0.25)
                    } else if rms < store.noiseFloor * 1.8 {
                        store.noiseFloor = min(0.008, store.noiseFloor * 0.985 + rms * 0.015)
                    }
                }
                let speechThreshold = min(
                    0.012 as Float,
                    max(0.0025, max(store.noiseFloor * 2.5, min(0.008, store.peakRMS * 0.12)))
                )
                let strictThreshold = max(
                    0.0015 as Float,
                    min(speechThreshold * 0.75, max(store.noiseFloor * 1.8, 0.0015))
                )
                let endSample = baseOffset + entry.endOffset
                if rms >= speechThreshold {
                    store.lastSpeechSampleEnd = endSample
                    store.lastStrictActivitySampleEnd = endSample
                } else if rms >= strictThreshold {
                    store.lastStrictActivitySampleEnd = endSample
                }
            }

            return AudioProgress(
                sampleCount: store.samples.count,
                lastSpeechSampleEnd: store.lastSpeechSampleEnd,
                lastStrictActivitySampleEnd: store.lastStrictActivitySampleEnd
            )
        }
    }

    var count: Int {
        state.withLock { $0.samples.count }
    }

    func progress() -> AudioProgress {
        state.withLock {
            AudioProgress(
                sampleCount: $0.samples.count,
                lastSpeechSampleEnd: $0.lastSpeechSampleEnd,
                lastStrictActivitySampleEnd: $0.lastStrictActivitySampleEnd
            )
        }
    }

    func snapshot() -> AudioSnapshot {
        state.withLock {
            AudioSnapshot(
                samples: $0.samples,
                lastSpeechSampleEnd: $0.lastSpeechSampleEnd,
                lastStrictActivitySampleEnd: $0.lastStrictActivitySampleEnd
            )
        }
    }

    func takeAll() -> AudioSnapshot {
        state.withLock { store in
            let snap = AudioSnapshot(
                samples: store.samples,
                lastSpeechSampleEnd: store.lastSpeechSampleEnd,
                lastStrictActivitySampleEnd: store.lastStrictActivitySampleEnd
            )
            store = State()
            return snap
        }
    }
}

@MainActor
final class MicRecorder {
    enum Recording: Sendable {
        case samples(SampleAccumulator.AudioSnapshot)
        case file(URL)
    }

    private let deviceUID: String?
    private let writesAudioFile: Bool
    private var sidecar: AudioSidecar?
    private var accumulator: SampleAccumulator?
    private var rig: MicRig?
    private var continuation: AsyncStream<SampleAccumulator.AudioProgress>.Continuation?
    private(set) var sidecarURL: URL?

    private nonisolated let frames = FrameCounter()
    nonisolated var frameCount: Int64 { frames.value }

    private final class FrameCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: Int64 = 0

        func add(_ count: Int64) -> (previous: Int64, total: Int64) {
            lock.lock()
            defer { lock.unlock() }
            let before = frames
            frames += count
            return (before, frames)
        }

        var value: Int64 {
            lock.lock()
            defer { lock.unlock() }
            return frames
        }
    }

    init(deviceUID: String? = nil, writesAudioFile: Bool = true) {
        self.deviceUID = deviceUID
        self.writesAudioFile = writesAudioFile
    }

    nonisolated let meter = MicMeter()

    func start(
        onLive: @escaping @MainActor () -> Void,
        onFailure: @escaping @MainActor (String) -> Void,
        onSamples: (@Sendable ([Float]) -> Void)? = nil
    ) throws -> (
        updates: AsyncStream<SampleAccumulator.AudioProgress>,
        snapshot: @Sendable () -> SampleAccumulator.AudioSnapshot
    ) {
        let sidecar: AudioSidecar?
        if writesAudioFile {
            let created = try AudioSidecar(prefix: "notch-mic")
            sidecar = created
            self.sidecar = created
            sidecarURL = created.url
        } else {
            sidecar = nil
            self.sidecar = nil
            sidecarURL = nil
        }

        let accumulator = SampleAccumulator()
        self.accumulator = accumulator

        let (stream, continuation) = AsyncStream.makeStream(
            of: SampleAccumulator.AudioProgress.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        self.continuation = continuation

        let meter = meter
        let frames = frames
        let rig = MicRig(
            deviceUID: deviceUID,
            onBuffer: { buffer in
                // Built on the capture's drain thread and not touched there again once handed over.
                nonisolated(unsafe) let handedOver = buffer
                if frames.add(Int64(handedOver.frameLength)).previous == 0 {
                    Task { @MainActor in onLive() }
                }
                sidecar?.write(handedOver)
                AudioLevels.measure(handedOver, into: meter)
                let (progress, samples) = accumulator.appendWithSamples(handedOver)
                if !samples.isEmpty {
                    onSamples?(samples)
                }
                continuation.yield(progress)
            },
            onFailure: { message in
                Task { @MainActor in onFailure(message) }
            }
        )
        self.rig = rig
        rig.start()
        return (stream, { accumulator.snapshot() })
    }

    func stopRecording() -> Recording? {
        rig?.stop()
        rig = nil
        sidecar?.close()
        sidecar = nil
        continuation?.finish()
        continuation = nil
        meter.reset()
        let snapshot = accumulator?.takeAll() ?? SampleAccumulator.AudioSnapshot(
            samples: [], lastSpeechSampleEnd: 0, lastStrictActivitySampleEnd: 0
        )
        accumulator = nil
        if let url = sidecarURL {
            sidecarURL = nil
            guard Self.duration(of: url) >= Self.minimumDuration else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            return .file(url)
        }
        guard Double(snapshot.samples.count) / SampleAccumulator.sampleRate >= Self.minimumDuration else {
            return nil
        }
        return .samples(snapshot)
    }

    func discard() {
        rig?.stop()
        rig = nil
        sidecar?.close()
        sidecar = nil
        continuation?.finish()
        continuation = nil
        meter.reset()
        _ = accumulator?.takeAll()
        accumulator = nil
        if let url = sidecarURL {
            sidecarURL = nil
            try? FileManager.default.removeItem(at: url)
        }
    }

    static let minimumDuration: TimeInterval = 0.3

    private static func duration(of url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else {
            return 0
        }
        return Double(file.length) / file.fileFormat.sampleRate
    }
}

/// `@unchecked Sendable`: every stored property is read and written on `Self.audioQueue` only.
private final class MicRig: @unchecked Sendable {
    private static let attempts = 6
    private static let retryDelay: DispatchTimeInterval = .milliseconds(250)
    /// AirPods / Bluetooth HFP negotiation routinely takes 1.5–2.2 s; tearing down at 1.0 s interrupts the handshake.
    private static let startupSilenceLimit: DispatchTimeInterval = .milliseconds(2500)
    /// Mid-recording stall watchdog: if callbacks stop arriving for 2.5 s after audio was flowing, re-arm the unit.
    private static let stallCheckInterval: DispatchTimeInterval = .seconds(1)
    private static let stallThresholdNs: UInt64 = 2_500_000_000
    private static let maxConsecutiveStallRecoveries = 4

    /// Shared serial CoreAudio queue: lets `stop()` return right after `stopAndDrain()` while
    /// HAL listener removal + uninitialize + dispose finish asynchronously strictly before any next `arm()`.
    private static let audioQueue = DispatchQueue(label: "NotchClipboard.MicRig", qos: .userInitiated)
    private let deviceUID: String?
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private let onFailure: @Sendable (String) -> Void

    private var isRunning = false
    private var capture: MicCapture?
    private var generation = 0
    private var consecutiveStallRecoveries = 0
    private var watches: [(object: AudioObjectID, address: AudioObjectPropertyAddress)] = []
    private let token: Int

    /// The listener gets a token, not a pointer to the rig: CoreAudio may still call a listener while it is being removed.
    private static let rigs = Mutex<(next: Int, live: [Int: Weak])>((1, [:]))
    private struct Weak { weak var rig: MicRig? }
    private static let deviceChanged: AudioObjectPropertyListenerProc = { _, _, _, context in
        let token = Int(bitPattern: context)
        MicRig.rigs.withLock { $0.live[token]?.rig }?.deviceChanged()
        return noErr
    }

    init(
        deviceUID: String?,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        self.deviceUID = deviceUID
        self.onBuffer = onBuffer
        self.onFailure = onFailure
        token = Self.rigs.withLock { rigs in
            defer { rigs.next += 1 }
            return rigs.next
        }
        Self.rigs.withLock { $0.live[token] = Weak(rig: self) }
    }

    deinit {
        Self.rigs.withLock { $0.live[token] = nil }
    }

    func start() {
        Self.audioQueue.async {
            self.isRunning = true
            self.arm(attempt: 0)
        }
    }

    func stop() {
        var toDispose: (capture: MicCapture?, watches: [(object: AudioObjectID, address: AudioObjectPropertyAddress)]) = (nil, [])
        Self.audioQueue.sync {
            isRunning = false
            generation += 1
            toDispose = (capture, watches)
            capture = nil
            watches = []
            toDispose.capture?.stopAndDrain()
        }
        if toDispose.capture != nil || !toDispose.watches.isEmpty {
            let token = self.token
            let capture = toDispose.capture
            let watches = toDispose.watches
            Self.audioQueue.async {
                Self.removeWatches(watches, token: token)
                capture?.dispose()
            }
        }
    }

    /// A headset changing profile announces several changes in a row; they become one new unit.
    private func deviceChanged() {
        Self.audioQueue.async {
            guard self.isRunning else { return }
            self.generation += 1
            let changed = self.generation
            Self.audioQueue.asyncAfter(deadline: .now() + Self.retryDelay) {
                guard self.generation == changed else { return }
                self.arm(attempt: 0)
            }
        }
    }

    private func arm(attempt: Int) {
        guard isRunning else { return }
        disarm()
        generation += 1
        let armed = generation
        let chosen = AudioObjects.inputDevice(uid: deviceUID)
        guard let device = chosen ?? AudioObjects.defaultInputDevice() else {
            fail("No microphone input is available.")
            return
        }
        watch(device, followsDefault: chosen == nil)

        let capture: MicCapture
        do {
            capture = try MicCapture(
                device: device,
                onBuffer: onBuffer,
                onRenderError: { [weak self] status in
                    guard let rig = self else { return }
                    Self.audioQueue.async {
                        guard rig.isRunning, rig.generation == armed else { return }
                        NSLog("MicRig: AudioUnitRender failed (%d); re-arming capture", Int(status))
                        rig.retry(attempt, generation: armed)
                    }
                }
            )
        } catch let error as TranscriptionError {
            fail(error.description)
            return
        } catch {
            retry(attempt, generation: armed)
            return
        }
        self.capture = capture
        do {
            try capture.start()
        } catch {
            retry(attempt, generation: armed)
            return
        }
        // A Bluetooth headset switching A2DP to HFP as capture starts can leave the unit running with no callbacks
        // and no error, so a start that stays silent past the HFP handshake window is replaced by a fresh unit.
        Self.audioQueue.asyncAfter(deadline: .now() + Self.startupSilenceLimit) { [weak self] in
            guard let self, self.isRunning, self.generation == armed else { return }
            if self.capture?.deliveredFrames == 0 {
                NSLog("MicRig: no audio frames after startup grace (attempt %d); re-arming", attempt)
                self.retry(attempt, generation: armed, immediately: true)
            } else {
                self.consecutiveStallRecoveries = 0
                self.scheduleStallWatch(generation: armed)
            }
        }
    }

    private func scheduleStallWatch(generation armed: Int) {
        Self.audioQueue.asyncAfter(deadline: .now() + Self.stallCheckInterval) { [weak self] in
            guard let self, self.isRunning, self.generation == armed, let capture = self.capture else { return }
            let lastNs = capture.lastDeliveryUptimeNanoseconds
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if lastNs > 0, nowNs >= lastNs, nowNs - lastNs >= Self.stallThresholdNs {
                if self.consecutiveStallRecoveries < Self.maxConsecutiveStallRecoveries {
                    self.consecutiveStallRecoveries += 1
                    NSLog(
                        "MicRig: audio stream stalled for >=2.5s after %d frames; re-arming (%d/%d)",
                        capture.deliveredFrames,
                        self.consecutiveStallRecoveries,
                        Self.maxConsecutiveStallRecoveries
                    )
                    self.arm(attempt: 0)
                    return
                }
            } else if lastNs > 0 {
                self.consecutiveStallRecoveries = 0
            }
            self.scheduleStallWatch(generation: armed)
        }
    }

    /// Mid-switch the device reports a format it cannot yet deliver, so one failed start says nothing about the next.
    private func retry(_ attempt: Int, generation armed: Int, immediately: Bool = false) {
        guard attempt + 1 < Self.attempts else {
            fail("The microphone could not be started.")
            return
        }
        Self.audioQueue.asyncAfter(deadline: .now() + (immediately ? .milliseconds(0) : Self.retryDelay)) { [weak self] in
            guard let self, self.generation == armed else { return }
            self.arm(attempt: attempt + 1)
        }
    }

    private func fail(_ message: String) {
        isRunning = false
        disarm()
        onFailure(message)
    }

    private func disarm() {
        Self.removeWatches(watches, token: token)
        watches = []
        capture?.dispose()
        capture = nil
    }

    private static func removeWatches(
        _ watches: [(object: AudioObjectID, address: AudioObjectPropertyAddress)],
        token: Int
    ) {
        for watch in watches {
            var address = watch.address
            AudioObjectRemovePropertyListener(
                watch.object, &address, Self.deviceChanged, UnsafeMutableRawPointer(bitPattern: token)
            )
        }
    }

    private func watch(_ device: AudioObjectID, followsDefault: Bool) {
        var watched: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
            (device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
            (device, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
            (device, kAudioDevicePropertyStreamFormat, kAudioObjectPropertyScopeInput)
        ]
        if followsDefault {
            watched.append((
                AudioObjectID(kAudioObjectSystemObject),
                kAudioHardwarePropertyDefaultInputDevice,
                kAudioObjectPropertyScopeGlobal
            ))
        }
        for (object, selector, scope) in watched {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectAddPropertyListener(
                object, &address, Self.deviceChanged, UnsafeMutableRawPointer(bitPattern: token)
            ) == noErr else { continue }
            watches.append((object, address))
        }
    }
}
