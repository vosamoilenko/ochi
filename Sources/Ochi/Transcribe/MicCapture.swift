import AudioToolbox
import AVFoundation
import CoreAudio
import Synchronization

/// An input audio unit, not `AVAudioEngine`: with a Bluetooth headset as the input device `AVAudioEngine.inputNode`
/// waits about 3 s in `SetBluetoothAudioFormatSync` on the calling thread.
final class MicCapture: @unchecked Sendable {
    struct Failure: Error {
        let step: String
        let status: OSStatus
    }

    /// 40 ms chunks keep capture-to-resampler latency low so endpoint detection fires promptly
    /// and the ring drains quickly on stop.
    static let chunksPerSecond = 25.0
    private static let maximumSlice: AVAudioFrameCount = 8192

    private let unit: AudioUnit
    private let format: AVAudioFormat
    private let chunk: Int
    private let scratch: AVAudioPCMBuffer
    private let scratchList: UnsafeMutableAudioBufferListPointer
    private let ring: FrameRing
    private let wake = DispatchSemaphore(value: 0)
    private let drained = DispatchSemaphore(value: 0)
    private let isStopping = Atomic<Bool>(false)
    private let delivered = Atomic<Int>(0)
    private let lastDeliveryNs = Atomic<UInt64>(0)
    private let consecutiveRenderErrors = Atomic<Int>(0)
    private let lastRenderError = Atomic<Int32>(0)
    private let renderErrorNotified = Atomic<Bool>(false)
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private let onRenderError: (@Sendable (OSStatus) -> Void)?
    private var isDraining = false
    private var hasStoppedIO = false
    private var hasDisposed = false

    private static let renderErrorThreshold = 4

    var deliveredFrames: Int { delivered.load(ordering: .relaxed) }
    var lastDeliveryUptimeNanoseconds: UInt64 { lastDeliveryNs.load(ordering: .relaxed) }

    /// The client format takes the device's rate and channel count as read here: the unit does not convert sample rates on input.
    init(
        device: AudioObjectID,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onRenderError: (@Sendable (OSStatus) -> Void)? = nil
    ) throws {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw Failure(step: "find", status: kAudioUnitErr_InvalidElement)
        }
        var made: AudioUnit?
        let status = AudioComponentInstanceNew(component, &made)
        guard status == noErr, let unit = made else { throw Failure(step: "new", status: status) }

        do {
            var on: UInt32 = 1
            var off: UInt32 = 0
            var device = device
            let word = UInt32(MemoryLayout<UInt32>.size)
            try Self.check("enable input", AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, word
            ))
            try Self.check("disable output", AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, word
            ))
            try Self.check("device", AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, word
            ))

            var deviceFormat = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try Self.check("device format", AudioUnitGetProperty(
                unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &deviceFormat, &size
            ))
            guard deviceFormat.mSampleRate > 0, deviceFormat.mChannelsPerFrame > 0,
                  let format = Self.clientFormat(
                      rate: deviceFormat.mSampleRate, channels: deviceFormat.mChannelsPerFrame
                  ),
                  let scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.maximumSlice)
            else {
                throw TranscriptionError("No microphone input is available.")
            }
            var clientFormat = format.streamDescription.pointee
            try Self.check("client format", AudioUnitSetProperty(
                unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &clientFormat, size
            ))

            self.unit = unit
            self.format = format
            self.chunk = max(Int(format.sampleRate / Self.chunksPerSecond), 1)
            self.scratch = scratch
            self.scratchList = UnsafeMutableAudioBufferListPointer(scratch.mutableAudioBufferList)
            self.ring = FrameRing(
                channels: Int(format.channelCount), capacity: Int(format.sampleRate) * 2
            )
            self.onBuffer = onBuffer
            self.onRenderError = onRenderError
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    /// `AVAudioFormat(standardFormatWithSampleRate:channels:)` is nil above two channels, so wider devices get a discrete layout.
    private static func clientFormat(rate: Double, channels: UInt32) -> AVAudioFormat? {
        if channels <= 2 {
            return AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)
        }
        guard let layout = AVAudioChannelLayout(
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels
        ) else { return nil }
        return AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout
        )
    }

    private static func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw Failure(step: step, status: status) }
    }

    /// `stop()` (or `stopAndDrain()` followed by `dispose()`) must follow, also after a throw:
    /// the unit holds an unretained pointer to `self`.
    func start() throws {
        var callback = AURenderCallbackStruct(
            inputProc: Self.render,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        try Self.check("callback", AudioUnitSetProperty(
            unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
            &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        ))
        try Self.check("initialize", AudioUnitInitialize(unit))
        isDraining = true
        Thread.detachNewThread { [self] in drain() }
        try Self.check("start", AudioOutputUnitStart(unit))
    }

    /// Halts capture and drains every remaining sample from the ring so no final syllable is lost.
    func stopAndDrain() {
        guard !hasStoppedIO else { return }
        hasStoppedIO = true
        AudioOutputUnitStop(unit)
        if isDraining {
            isStopping.store(true, ordering: .releasing)
            wake.signal()
            drained.wait()
            isDraining = false
        }
    }

    /// Tears down the HAL audio unit; safe to run asynchronously after `stopAndDrain()`.
    func dispose() {
        stopAndDrain()
        guard !hasDisposed else { return }
        hasDisposed = true
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    func stop() {
        dispose()
    }

    // MARK: IO thread

    private static let render: AURenderCallback = { context, flags, timestamp, bus, frames, _ in
        Unmanaged<MicCapture>.fromOpaque(context).takeUnretainedValue()
            .render(flags, timestamp, bus, frames)
    }

    /// Realtime: no allocation, no lock. The samples go into a ring and a second thread builds the buffers.
    private func render(
        _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        _ timestamp: UnsafePointer<AudioTimeStamp>,
        _ bus: UInt32,
        _ frames: UInt32
    ) -> OSStatus {
        guard frames <= Self.maximumSlice else { return kAudioUnitErr_TooManyFramesToProcess }
        let bytes = frames * UInt32(MemoryLayout<Float>.size)
        for index in 0..<scratchList.count { scratchList[index].mDataByteSize = bytes }
        let status = AudioUnitRender(unit, flags, timestamp, bus, frames, scratchList.unsafeMutablePointer)
        guard status == noErr else {
            lastRenderError.store(status, ordering: .relaxed)
            let count = consecutiveRenderErrors.add(1, ordering: .relaxed).newValue
            if count >= Self.renderErrorThreshold {
                wake.signal()
            }
            return status
        }
        consecutiveRenderErrors.store(0, ordering: .relaxed)
        ring.write(scratchList, frames: Int(frames))
        wake.signal()
        return noErr
    }

    // MARK: Drain thread

    private func drain() {
        while true {
            let stopping = isStopping.load(ordering: .acquiring)
            while ring.available >= (stopping ? 1 : chunk) {
                let count = min(ring.available, chunk)
                guard let buffer = AVAudioPCMBuffer(
                    pcmFormat: format, frameCapacity: AVAudioFrameCount(count)
                ) else { break }
                ring.read(into: buffer, frames: count)
                delivered.add(count, ordering: .relaxed)
                lastDeliveryNs.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
                onBuffer(buffer)
            }
            if !stopping,
               consecutiveRenderErrors.load(ordering: .relaxed) >= Self.renderErrorThreshold,
               !renderErrorNotified.exchange(true, ordering: .acquiringAndReleasing)
            {
                let status = OSStatus(lastRenderError.load(ordering: .relaxed))
                onRenderError?(status)
            }
            if stopping { break }
            _ = wake.wait(timeout: .now() + .milliseconds(200))
        }
        drained.signal()
    }
}

/// `@unchecked Sendable`: one writer (the IO thread) and one reader (the drain thread), meeting only at the two atomics.
private final class FrameRing: @unchecked Sendable {
    private let channels: [UnsafeMutablePointer<Float>]
    private let capacity: Int
    private let written = Atomic<Int>(0)
    private let consumed = Atomic<Int>(0)

    init(channels: Int, capacity: Int) {
        self.capacity = capacity
        self.channels = (0..<channels).map { _ in
            let samples = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
            samples.initialize(repeating: 0, count: capacity)
            return samples
        }
    }

    deinit {
        for samples in channels { samples.deallocate() }
    }

    var available: Int {
        written.load(ordering: .acquiring) - consumed.load(ordering: .relaxed)
    }

    func write(_ list: UnsafeMutableAudioBufferListPointer, frames: Int) {
        let start = written.load(ordering: .relaxed)
        guard capacity - (start - consumed.load(ordering: .acquiring)) >= frames else { return }
        let offset = start % capacity
        let head = min(frames, capacity - offset)
        for index in 0..<min(channels.count, list.count) {
            guard let source = list[index].mData?.assumingMemoryBound(to: Float.self) else { continue }
            (channels[index] + offset).update(from: source, count: head)
            channels[index].update(from: source + head, count: frames - head)
        }
        written.store(start + frames, ordering: .releasing)
    }

    func read(into buffer: AVAudioPCMBuffer, frames: Int) {
        let start = consumed.load(ordering: .relaxed)
        let offset = start % capacity
        let head = min(frames, capacity - offset)
        if let destination = buffer.floatChannelData {
            for index in 0..<min(channels.count, Int(buffer.format.channelCount)) {
                destination[index].update(from: channels[index] + offset, count: head)
                (destination[index] + head).update(from: channels[index], count: frames - head)
            }
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        consumed.store(start + frames, ordering: .releasing)
    }
}
