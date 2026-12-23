import AVFoundation
import CaptureCore
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import ScreenCaptureKit

/// Mixes system/app audio and microphone PCM streams into a single stereo 48 kHz Float32
/// stream in real time so MP4 files always have one universally playable AAC audio track.
final class RealtimeAudioMixer {
    static let sampleRate: Double = 48_000
    static let channelCount = 2
    /// Maximum lead one source may accumulate before we drain it with silence for the other source.
    /// Keeps audio flowing even if system audio is silent or the mic starts slightly later.
    static let maxSkewFrames = 2_400 // 50 ms at 48 kHz

    private var systemSamples: [Float] = [] // interleaved stereo
    private var micSamples: [Float] = []    // interleaved stereo
    private var nextPTS: CMTime?
    private let formatDescription: CMAudioFormatDescription

    init?() {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(Self.channelCount * MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(Self.channelCount * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(Self.channelCount),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        guard status == noErr, let desc else { return nil }
        self.formatDescription = desc
    }

    func append(_ sampleBuffer: CMSampleBuffer, isMicrophone: Bool, outputPTS: CMTime) -> [CMSampleBuffer] {
        guard let stereo = Self.extractStereo48k(from: sampleBuffer), !stereo.isEmpty else { return [] }
        if nextPTS == nil {
            nextPTS = outputPTS
        }
        if isMicrophone {
            micSamples.append(contentsOf: stereo)
        } else {
            systemSamples.append(contentsOf: stereo)
        }
        return drain(flushAll: false)
    }

    func flush() -> [CMSampleBuffer] {
        drain(flushAll: true)
    }

    func resetForPause() {
        systemSamples.removeAll(keepingCapacity: true)
        micSamples.removeAll(keepingCapacity: true)
        nextPTS = nil
    }

    private func drain(flushAll: Bool) -> [CMSampleBuffer] {
        let sysFrames = systemSamples.count / Self.channelCount
        let micFrames = micSamples.count / Self.channelCount

        let framesToEmit: Int
        if flushAll {
            framesToEmit = max(sysFrames, micFrames)
        } else {
            let overlap = min(sysFrames, micFrames)
            if overlap > 0 {
                framesToEmit = overlap
            } else if sysFrames >= Self.maxSkewFrames {
                framesToEmit = sysFrames - Self.maxSkewFrames / 2
            } else if micFrames >= Self.maxSkewFrames {
                framesToEmit = micFrames - Self.maxSkewFrames / 2
            } else {
                return []
            }
        }
        guard framesToEmit > 0, let pts = nextPTS else { return [] }

        let sampleCount = framesToEmit * Self.channelCount
        var mixed = [Float](repeating: 0, count: sampleCount)
        let sysTake = min(sampleCount, systemSamples.count)
        let micTake = min(sampleCount, micSamples.count)

        for i in 0..<sampleCount {
            let s: Float = i < sysTake ? systemSamples[i] : 0
            let m: Float = i < micTake ? micSamples[i] : 0
            mixed[i] = max(-1.0, min(1.0, s + m))
        }
        if sysTake > 0 { systemSamples.removeFirst(sysTake) }
        if micTake > 0 { micSamples.removeFirst(micTake) }

        let duration = CMTime(value: CMTimeValue(framesToEmit), timescale: CMTimeScale(Self.sampleRate))
        nextPTS = CMTimeAdd(pts, duration)
        guard let out = makeSampleBuffer(interleavedStereo: mixed, frameCount: framesToEmit, pts: pts) else {
            return []
        }
        return [out]
    }

    private func makeSampleBuffer(interleavedStereo: [Float], frameCount: Int, pts: CMTime) -> CMSampleBuffer? {
        let byteCount = interleavedStereo.count * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        let copyStatus = interleavedStereo.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(
                with: raw.baseAddress!,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(Self.sampleRate)),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleSize = Self.channelCount * MemoryLayout<Float>.size
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        return status == noErr ? sampleBuffer : nil
    }

    /// Converts any PCM CMSampleBuffer (Float32 or Int16, mono or stereo, planar or interleaved, any sample rate)
    /// into interleaved stereo Float32 at 48 kHz.
    static func extractStereo48k(from sampleBuffer: CMSampleBuffer) -> [Float]? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)
        else { return nil }
        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM else { return nil }
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else { return nil }

        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

        var bufferListSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard bufferListSize > 0 else { return nil }

        let rawABL = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawABL.deallocate() }
        let ablPtr = rawABL.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: bufferListSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }
        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        guard !buffers.isEmpty else { return nil }

        var stereo = [Float](repeating: 0, count: frameCount * 2)

        if isFloat && asbd.mBitsPerChannel == 32 {
            if isNonInterleaved {
                guard let leftRaw = buffers[0].mData else { return nil }
                let left = leftRaw.bindMemory(to: Float.self, capacity: frameCount)
                let right: UnsafePointer<Float> =
                    (buffers.count > 1 && buffers[1].mData != nil)
                    ? UnsafePointer(buffers[1].mData!.bindMemory(to: Float.self, capacity: frameCount))
                    : UnsafePointer(left)
                for i in 0..<frameCount {
                    stereo[i * 2] = left[i]
                    stereo[i * 2 + 1] = right[i]
                }
            } else {
                guard let dataRaw = buffers[0].mData else { return nil }
                let src = dataRaw.bindMemory(to: Float.self, capacity: frameCount * channels)
                for i in 0..<frameCount {
                    let base = i * channels
                    let l = src[base]
                    let r = channels > 1 ? src[base + 1] : l
                    stereo[i * 2] = l
                    stereo[i * 2 + 1] = r
                }
            }
        } else if isSignedInt && asbd.mBitsPerChannel == 16 {
            let scale: Float = 1.0 / 32768.0
            if isNonInterleaved {
                guard let leftRaw = buffers[0].mData else { return nil }
                let left = leftRaw.bindMemory(to: Int16.self, capacity: frameCount)
                let right: UnsafePointer<Int16> =
                    (buffers.count > 1 && buffers[1].mData != nil)
                    ? UnsafePointer(buffers[1].mData!.bindMemory(to: Int16.self, capacity: frameCount))
                    : UnsafePointer(left)
                for i in 0..<frameCount {
                    stereo[i * 2] = Float(left[i]) * scale
                    stereo[i * 2 + 1] = Float(right[i]) * scale
                }
            } else {
                guard let dataRaw = buffers[0].mData else { return nil }
                let src = dataRaw.bindMemory(to: Int16.self, capacity: frameCount * channels)
                for i in 0..<frameCount {
                    let base = i * channels
                    let l = Float(src[base]) * scale
                    let r = channels > 1 ? Float(src[base + 1]) * scale : l
                    stereo[i * 2] = l
                    stereo[i * 2 + 1] = r
                }
            }
        } else {
            return nil
        }

        let srcRate = asbd.mSampleRate
        if srcRate > 0 && abs(srcRate - sampleRate) > 1.0 {
            return resampleStereo(stereo, from: srcRate, to: sampleRate)
        }
        return stereo
    }

    private static func resampleStereo(_ input: [Float], from srcRate: Double, to dstRate: Double) -> [Float] {
        let srcFrames = input.count / 2
        guard srcFrames > 1 else { return input }
        let ratio = srcRate / dstRate
        let dstFrames = max(1, Int((Double(srcFrames) / ratio).rounded()))
        var output = [Float](repeating: 0, count: dstFrames * 2)
        for i in 0..<dstFrames {
            let pos = Double(i) * ratio
            let idx = min(srcFrames - 1, Int(pos))
            let next = min(srcFrames - 1, idx + 1)
            let frac = Float(pos - Double(idx))
            let l = input[idx * 2] * (1 - frac) + input[next * 2] * frac
            let r = input[idx * 2 + 1] * (1 - frac) + input[next * 2 + 1] * frac
            output[i * 2] = l
            output[i * 2 + 1] = r
        }
        return output
    }
}

/// Hardware-accelerated direct MP4 writer for `SCStream` sample buffers.
///
/// Key optimizations over `SCRecordingOutput`:
/// - Respects `Preset.videoKbps` via VideoToolbox H.264 (typically 5–10× smaller than 21 Mbps).
/// - Sets `shouldOptimizeForNetworkUse = false` so `finishWriting()` writes only the ~50 KB `moov`
///   atom at EOF in milliseconds instead of rewriting a multi-gigabyte MP4.
/// - Handles pause/resume in-place by shifting PTS — zero `Movie.join` re-export.
/// - Captures a ≤400 px PNG poster thumbnail directly from live video frames so the shelf has a
///   thumbnail immediately when Stop is pressed.
final class StreamWriter: NSObject, SCStreamOutput {
    struct Configuration {
        let url: URL
        let width: Int
        let height: Int
        let fps: Int
        let videoKbps: Int
        let capturesSystemAudio: Bool
        let capturesMicrophone: Bool

        var hasAudio: Bool { capturesSystemAudio || capturesMicrophone }
        var mixesDualAudio: Bool { capturesSystemAudio && capturesMicrophone }
    }

    struct FinishResult {
        let url: URL
        let duration: Double
        let thumbnailPNG: Data?
    }

    enum WriterError: LocalizedError {
        case cannotStart(String)
        case noFramesCaptured
        case finishFailed(String)

        var errorDescription: String? {
            switch self {
            case .cannotStart(let reason): return "Couldn’t start recording: \(reason)"
            case .noFramesCaptured: return "No video frames were captured."
            case .finishFailed(let reason): return "Couldn’t finish recording: \(reason)"
            }
        }
    }

    let queue = DispatchQueue(label: "com.ochi.capture.stream-writer", qos: .userInitiated)
    let url: URL

    private let config: Configuration
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let mixer: RealtimeAudioMixer?
    private let frameDuration: CMTime

    // Guarded exclusively by `queue`
    private var sessionStarted = false
    private var isPaused = false
    private var needsResumeOffset = false
    private var isFinalizing = false
    private var timeOffset = CMTime.zero
    private var lastVideoOutputPTS = CMTime.invalid
    private var lastAudioOutputPTS = CMTime.invalid
    private var hasInitialThumbnail = false
    private var hasSettledThumbnail = false
    private var onFirstFrame: (() -> Void)?

    // Shared across queues for synchronous thumbnail lookup at stop time
    private let thumbLock = NSLock()
    private var storedThumbnailPNG: Data?
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    init(config: Configuration, onFirstFrame: (() -> Void)? = nil) throws {
        self.config = config
        self.url = config.url
        self.onFirstFrame = onFirstFrame
        self.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, config.fps)))

        let writer = try AVAssetWriter(outputURL: config.url, fileType: .mp4)
        // Appends the compact moov atom at EOF on stop (~50ms) instead of copying the entire MP4.
        writer.shouldOptimizeForNetworkUse = false

        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: max(500, config.videoKbps) * 1_000,
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
            AVVideoExpectedSourceFrameRateKey: max(1, config.fps),
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoAllowFrameReorderingKey: false,
        ]
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: max(2, config.width),
            AVVideoHeightKey: max(2, config.height),
            AVVideoCompressionPropertiesKey: compression,
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else {
            throw WriterError.cannotStart("video encoder unavailable")
        }
        writer.add(videoInput)

        var createdAudio: AVAssetWriterInput?
        var createdMixer: RealtimeAudioMixer?
        if config.hasAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: RealtimeAudioMixer.sampleRate,
                AVNumberOfChannelsKey: RealtimeAudioMixer.channelCount,
                AVEncoderBitRateKey: 128_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                createdAudio = input
                if config.mixesDualAudio {
                    createdMixer = RealtimeAudioMixer()
                }
            }
        }

        guard writer.startWriting() else {
            let reason = writer.error?.localizedDescription ?? "unknown error"
            throw WriterError.cannotStart(reason)
        }

        self.writer = writer
        self.videoInput = videoInput
        self.audioInput = createdAudio
        self.mixer = createdMixer
        super.init()
    }

    func currentThumbnailPNG() -> Data? {
        thumbLock.lock()
        defer { thumbLock.unlock() }
        return storedThumbnailPNG
    }

    func pause() {
        queue.sync {
            guard !isFinalizing else { return }
            isPaused = true
            mixer?.resetForPause()
        }
    }

    func resume() {
        queue.sync {
            guard !isFinalizing else { return }
            if sessionStarted {
                needsResumeOffset = true
            }
            isPaused = false
        }
    }

    func cancel() {
        queue.sync {
            isFinalizing = true
            isPaused = true
            if writer.status == .writing {
                writer.cancelWriting()
            }
        }
        try? FileManager.default.removeItem(at: url)
    }

    func finish() async throws -> FinishResult {
        let (didStart, duration) = queue.sync { () -> (Bool, Double) in
            isFinalizing = true
            guard sessionStarted else { return (false, 0) }
            if let mixer, let audioInput {
                for buffer in mixer.flush() where audioInput.isReadyForMoreMediaData {
                    audioInput.append(buffer)
                }
            }
            videoInput.markAsFinished()
            audioInput?.markAsFinished()
            var endTime = lastVideoOutputPTS.isValid ? CMTimeAdd(lastVideoOutputPTS, frameDuration) : .zero
            if lastAudioOutputPTS.isValid, lastAudioOutputPTS > endTime {
                endTime = lastAudioOutputPTS
            }
            if endTime > .zero {
                writer.endSession(atSourceTime: endTime)
            }
            let sec = max(0, endTime.seconds)
            return (true, sec)
        }

        guard didStart else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw WriterError.noFramesCaptured
        }

        await writer.finishWriting()

        guard writer.status == .completed else {
            let reason = writer.error?.localizedDescription ?? "writer status \(writer.status.rawValue)"
            throw WriterError.finishFailed(reason)
        }

        return FinishResult(url: url, duration: duration, thumbnailPNG: currentThumbnailPNG())
    }

    // MARK: SCStreamOutput

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        appendSampleBuffer(sampleBuffer, of: type)
    }

    /// Directly callable from unit tests on `queue` (or any caller via `queue` dispatch).
    func appendSampleBuffer(_ sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isFinalizing, !isPaused, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        switch type {
        case .screen:
            handleVideo(sampleBuffer)
        case .audio:
            guard config.capturesSystemAudio else { return }
            handleAudio(sampleBuffer, isMicrophone: false)
        case .microphone:
            guard config.capturesMicrophone else { return }
            handleAudio(sampleBuffer, isMicrophone: true)
        @unknown default:
            break
        }
    }

    private func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        // ScreenCaptureKit emits idle/blank status buffers with no pixel buffer; skip those.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete
        {
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid, !rawPTS.isIndefinite else { return }

        if !sessionStarted {
            timeOffset = rawPTS
            writer.startSession(atSourceTime: .zero)
            sessionStarted = true
            let callback = onFirstFrame
            onFirstFrame = nil
            callback?()
        } else if needsResumeOffset {
            let resumeAnchor = lastVideoOutputPTS.isValid
                ? CMTimeAdd(lastVideoOutputPTS, frameDuration)
                : .zero
            timeOffset = CMTimeSubtract(rawPTS, resumeAnchor)
            needsResumeOffset = false
        }

        let outputPTS = CMTimeSubtract(rawPTS, timeOffset)
        guard outputPTS >= .zero else { return }
        if lastVideoOutputPTS.isValid, outputPTS <= lastVideoOutputPTS { return }

        guard videoInput.isReadyForMoreMediaData else { return }
        guard let adjusted = Self.retime(sampleBuffer, offset: timeOffset) else { return }
        if videoInput.append(adjusted) {
            lastVideoOutputPTS = outputPTS
            maybeCaptureThumbnail(pixelBuffer, at: outputPTS.seconds)
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer, isMicrophone: Bool) {
        guard sessionStarted, !needsResumeOffset, let audioInput else { return }
        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid, !rawPTS.isIndefinite else { return }

        let outputPTS = CMTimeSubtract(rawPTS, timeOffset)
        guard outputPTS >= .zero else { return }

        if let mixer {
            let buffers = mixer.append(sampleBuffer, isMicrophone: isMicrophone, outputPTS: outputPTS)
            for buffer in buffers {
                guard audioInput.isReadyForMoreMediaData else { break }
                let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
                if !lastAudioOutputPTS.isValid || pts > lastAudioOutputPTS {
                    if audioInput.append(buffer) {
                        lastAudioOutputPTS = pts
                    }
                }
            }
        } else {
            guard audioInput.isReadyForMoreMediaData else { return }
            if lastAudioOutputPTS.isValid, outputPTS <= lastAudioOutputPTS { return }
            guard let adjusted = Self.retime(sampleBuffer, offset: timeOffset) else { return }
            if audioInput.append(adjusted) {
                lastAudioOutputPTS = outputPTS
            }
        }
    }

    private func maybeCaptureThumbnail(_ pixelBuffer: CVPixelBuffer, at seconds: Double) {
        let captureInitial = !hasInitialThumbnail
        let captureSettled = !hasSettledThumbnail && seconds >= 0.8
        guard captureInitial || captureSettled else { return }
        if captureInitial { hasInitialThumbnail = true }
        if captureSettled { hasSettledThumbnail = true }

        // Render downscaled CIImage immediately into a CGImage so we don't retain the CVPixelBuffer pool frame.
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return }
        let scale = min(1.0, 400.0 / max(extent.width, extent.height))
        let scaled = scale < 1.0
            ? ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : ciImage
        guard let cgImage = Self.ciContext.createCGImage(scaled, from: scaled.extent) else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let png = Self.encodePNG(cgImage), let self else { return }
            self.thumbLock.lock()
            self.storedThumbnailPNG = png
            self.thumbLock.unlock()
        }
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return output as Data
    }

    private static func retime(_ sampleBuffer: CMSampleBuffer, offset: CMTime) -> CMSampleBuffer? {
        guard offset != .zero else { return sampleBuffer }
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count
        ) == noErr, count > 0 else { return nil }

        var timings = [CMSampleTimingInfo](
            repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid),
            count: count
        )
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count
        ) == noErr else { return nil }

        for i in 0..<timings.count {
            if timings[i].presentationTimeStamp.isValid {
                timings[i].presentationTimeStamp = CMTimeSubtract(timings[i].presentationTimeStamp, offset)
            }
            if timings[i].decodeTimeStamp.isValid {
                timings[i].decodeTimeStamp = CMTimeSubtract(timings[i].decodeTimeStamp, offset)
            }
        }

        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: timings.count,
            sampleTimingArray: &timings,
            sampleBufferOut: &copy
        )
        return status == noErr ? copy : nil
    }
}
