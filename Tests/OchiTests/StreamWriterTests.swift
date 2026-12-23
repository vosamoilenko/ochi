import AVFoundation
import CaptureCore
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import Testing

@testable import CaptureStudio

@Suite("StreamWriter and RealtimeAudioMixer")
struct StreamWriterTests {
    private static func makeVideoBuffer(width: Int, height: Int, pts: CMTime, color: (UInt8, UInt8, UInt8)) throws -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBuffer
        )
        #expect(status == kCVReturnSuccess)
        let pb = try #require(pixelBuffer)

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            // Fill a band so H.264 + thumbnail have real visible content.
            for y in stride(from: 0, to: height, by: 4) {
                let row = ptr + y * bytesPerRow
                for x in stride(from: 0, to: width, by: 4) {
                    let off = x * 4
                    row[off] = color.2
                    row[off + 1] = color.1
                    row[off + 2] = color.0
                    row[off + 3] = 255
                }
            }
        }

        var formatDesc: CMVideoFormatDescription?
        let descStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &formatDesc
        )
        #expect(descStatus == noErr)
        let desc = try #require(formatDesc)

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pb,
            formatDescription: desc,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        #expect(sbStatus == noErr)
        return try #require(sampleBuffer)
    }

    private static func makeAudioBuffer(
        sampleRate: Double,
        channels: Int,
        frameCount: Int,
        frequency: Double,
        amplitude: Float,
        pts: CMTime
    ) throws -> CMSampleBuffer {
        var samples = [Float](repeating: 0, count: frameCount * channels)
        for i in 0..<frameCount {
            let v = sin(Float(2.0 * Double.pi * frequency * Double(i) / sampleRate)) * amplitude
            for c in 0..<channels {
                samples[i * channels + c] = v
            }
        }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(channels * MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(channels * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        #expect(CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &formatDesc
        ) == noErr)
        let desc = try #require(formatDesc)

        let byteCount = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        #expect(CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &block
        ) == kCMBlockBufferNoErr)
        let bb = try #require(block)
        #expect(samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bb, offsetIntoDestination: 0, dataLength: byteCount)
        } == kCMBlockBufferNoErr)

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleSize = channels * MemoryLayout<Float>.size
        var sampleBuffer: CMSampleBuffer?
        #expect(CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: bb, formatDescription: desc,
            sampleCount: frameCount, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sampleBuffer
        ) == noErr)
        return try #require(sampleBuffer)
    }

    @Test func hardwareWriterRecordsPausesResumesMixesAudioAndFinishesFast() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "StreamWriterTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appending(path: "out.mp4")
        let writer = try StreamWriter(config: .init(
            url: url,
            width: 1920,
            height: 1080,
            fps: 30,
            videoKbps: Preset.medium.videoKbps,
            capturesSystemAudio: true,
            capturesMicrophone: true
        ))

        // First segment: 1.0s of 30fps 1080p video + 48kHz stereo system audio + 16kHz mono mic (AirPods-style).
        let baseSec = 100.0
        for i in 0..<30 {
            let t = CMTime(seconds: baseSec + Double(i) / 30.0, preferredTimescale: 600)
            let vbuf = try Self.makeVideoBuffer(width: 1920, height: 1080, pts: t, color: (40, 120, 220))
            let sbuf = try Self.makeAudioBuffer(sampleRate: 48_000, channels: 2, frameCount: 1600, frequency: 440, amplitude: 0.3, pts: t)
            let mbuf = try Self.makeAudioBuffer(sampleRate: 16_000, channels: 1, frameCount: 533, frequency: 880, amplitude: 0.3, pts: t)
            writer.queue.sync {
                writer.appendSampleBuffer(vbuf, of: .screen)
                writer.appendSampleBuffer(sbuf, of: .audio)
                writer.appendSampleBuffer(mbuf, of: .microphone)
            }
        }

        // Pause for 15 simulated seconds, then resume for another 0.5s.
        writer.pause()
        writer.resume()

        let resumeBase = baseSec + 16.0
        for i in 0..<15 {
            let t = CMTime(seconds: resumeBase + Double(i) / 30.0, preferredTimescale: 600)
            let vbuf = try Self.makeVideoBuffer(width: 1920, height: 1080, pts: t, color: (220, 80, 40))
            let sbuf = try Self.makeAudioBuffer(sampleRate: 48_000, channels: 2, frameCount: 1600, frequency: 440, amplitude: 0.3, pts: t)
            let mbuf = try Self.makeAudioBuffer(sampleRate: 16_000, channels: 1, frameCount: 533, frequency: 880, amplitude: 0.3, pts: t)
            writer.queue.sync {
                writer.appendSampleBuffer(vbuf, of: .screen)
                writer.appendSampleBuffer(sbuf, of: .audio)
                writer.appendSampleBuffer(mbuf, of: .microphone)
            }
        }

        // Wait briefly for the background utility thumbnail PNG encoding to settle.
        try await Task.sleep(for: .milliseconds(100))

        let finishStart = ContinuousClock.now
        let result = try await writer.finish()
        let finishElapsed = finishStart.duration(to: .now)

        #expect(finishElapsed < .seconds(1))
        #expect(Shrink.isVideoReadable(result.url))

        let asset = AVURLAsset(url: result.url)
        let duration = try await asset.load(.duration).seconds
        // 1.0s + 0.5s active recording (15s pause gap excluded!)
        #expect(duration > 1.3 && duration < 1.8)

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(videoTracks.count == 1)
        #expect(audioTracks.count == 1)

        // File size should be tiny compared to 21 Mbps (~3.9 MB for 1.5s); at 4 Mbps max it's well under 1.2 MB.
        let bytes = Shrink.fileSize(result.url)
        #expect(bytes > 0 && bytes < 1_500_000)

        // Live poster thumbnail was already captured and encoded to PNG.
        let png = try #require(result.thumbnailPNG)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let img = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(max(img.width, img.height) <= 400)
    }

    @Test func realtimeAudioMixerCombinesStreamsAndClampsSafely() throws {
        let mixer = try #require(RealtimeAudioMixer())
        let pts = CMTime.zero
        let sys = try Self.makeAudioBuffer(sampleRate: 48_000, channels: 2, frameCount: 480, frequency: 440, amplitude: 0.8, pts: pts)
        let mic = try Self.makeAudioBuffer(sampleRate: 48_000, channels: 1, frameCount: 480, frequency: 440, amplitude: 0.8, pts: pts)

        #expect(mixer.append(sys, isMicrophone: false, outputPTS: pts).isEmpty)
        let mixed = mixer.append(mic, isMicrophone: true, outputPTS: pts)
        #expect(mixed.count == 1)

        let extracted = try #require(RealtimeAudioMixer.extractStereo48k(from: mixed[0]))
        #expect(extracted.count == 480 * 2)
        // Peak sum 0.8 + 0.8 = 1.6 must clamp cleanly to [-1, 1] and remain non-silent.
        #expect(extracted.allSatisfy { $0 >= -1.0 && $0 <= 1.0 })
        #expect(extracted.contains { abs($0) > 0.9 })
    }
}
