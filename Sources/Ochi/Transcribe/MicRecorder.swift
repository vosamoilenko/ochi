import AVFoundation
import CoreAudio
import Synchronization

@MainActor
final class MicRecorder {
    private let deviceUID: String?
    private var sidecar: AudioSidecar?
    private var rig: MicRig?
    private var continuation: AsyncStream<AVAudioPCMBuffer>.Continuation?
    private(set) var sidecarURL: URL?

    private nonisolated let frames = FrameCounter()
    nonisolated var frameCount: Int64 { frames.value }

    static let previewBacklog = 16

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

    init(deviceUID: String? = nil) {
        self.deviceUID = deviceUID
    }

    nonisolated let meter = MicMeter()

    func start(
        onLive: @escaping @MainActor () -> Void,
        onFailure: @escaping @MainActor (String) -> Void
    ) throws -> sending AsyncStream<AVAudioPCMBuffer> {
        let sidecar = try AudioSidecar(prefix: "notch-mic")
        self.sidecar = sidecar
        sidecarURL = sidecar.url

        let (stream, continuation) = AsyncStream.makeStream(
            of: AVAudioPCMBuffer.self,
            bufferingPolicy: .bufferingNewest(Self.previewBacklog)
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
                sidecar.write(handedOver)
                AudioLevels.measure(handedOver, into: meter)
                continuation.yield(handedOver)
            },
            onFailure: { message in
                Task { @MainActor in onFailure(message) }
            }
        )
        self.rig = rig
        rig.start()
        return stream
    }

    func stop() -> URL? {
        rig?.stop()
        rig = nil
        sidecar?.close()
        sidecar = nil
        continuation?.finish()
        continuation = nil
        meter.reset()
        guard let url = sidecarURL else { return nil }
        sidecarURL = nil
        guard Self.duration(of: url) >= Self.minimumDuration else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    static let minimumDuration: TimeInterval = 0.3

    private static func duration(of url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else {
            return 0
        }
        return Double(file.length) / file.fileFormat.sampleRate
    }
}

/// `@unchecked Sendable`: every stored property is read and written on `queue` only.
private final class MicRig: @unchecked Sendable {
    private static let attempts = 6
    private static let retryDelay: DispatchTimeInterval = .milliseconds(150)
    private static let silenceLimit: DispatchTimeInterval = .seconds(1)

    private let queue = DispatchQueue(label: "NotchClipboard.MicRig", qos: .userInitiated)
    private let deviceUID: String?
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private let onFailure: @Sendable (String) -> Void

    private var isRunning = false
    private var capture: MicCapture?
    private var generation = 0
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
        queue.async {
            self.isRunning = true
            self.arm(attempt: 0)
        }
    }

    func stop() {
        queue.sync {
            isRunning = false
            disarm()
        }
    }

    /// A headset changing profile announces several changes in a row; they become one new unit.
    private func deviceChanged() {
        queue.async {
            guard self.isRunning else { return }
            self.generation += 1
            let changed = self.generation
            self.queue.asyncAfter(deadline: .now() + Self.retryDelay) {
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
            capture = try MicCapture(device: device, onBuffer: onBuffer)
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
        // and no error, so a start that stays silent is replaced by a new unit around the format the device took.
        queue.asyncAfter(deadline: .now() + Self.silenceLimit) { [weak self] in
            guard let self, self.generation == armed, self.capture?.deliveredFrames == 0 else { return }
            self.retry(attempt, generation: armed, immediately: true)
        }
    }

    /// Mid-switch the device reports a format it cannot yet deliver, so one failed start says nothing about the next.
    private func retry(_ attempt: Int, generation armed: Int, immediately: Bool = false) {
        guard attempt + 1 < Self.attempts else {
            fail("The microphone could not be started.")
            return
        }
        queue.asyncAfter(deadline: .now() + (immediately ? .milliseconds(0) : Self.retryDelay)) { [weak self] in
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
        for watch in watches {
            var address = watch.address
            AudioObjectRemovePropertyListener(
                watch.object, &address, Self.deviceChanged, UnsafeMutableRawPointer(bitPattern: token)
            )
        }
        watches = []
        capture?.stop()
        capture = nil
    }

    private func watch(_ device: AudioObjectID, followsDefault: Bool) {
        var watched = [
            (device, kAudioDevicePropertyNominalSampleRate),
            (device, kAudioDevicePropertyDeviceIsAlive)
        ]
        if followsDefault {
            watched.append((AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice))
        }
        for (object, selector) in watched {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectAddPropertyListener(
                object, &address, Self.deviceChanged, UnsafeMutableRawPointer(bitPattern: token)
            ) == noErr else { continue }
            watches.append((object, address))
        }
    }
}
