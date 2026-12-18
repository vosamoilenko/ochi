import AVFoundation
import Foundation
import Testing

@testable import Ochi

@Suite struct AudioSidecarTests {
    private static func tone(frames: AVAudioFrameCount, rate: Double = 48_000) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData?[0])
        for frame in 0..<Int(frames) {
            samples[frame] = sin(Float(frame) * 2 * .pi * 440 / Float(rate)) * 0.5
        }
        return buffer
    }

    @Test func closeFlushesEveryQueuedBufferIntoAPrivateFile() throws {
        let sidecar = try AudioSidecar(prefix: "notch-test")
        defer { try? FileManager.default.removeItem(at: sidecar.url) }
        for _ in 0..<10 {
            sidecar.write(copyOf: try Self.tone(frames: 4_800))
        }
        sidecar.close()

        let file = try AVAudioFile(forReading: sidecar.url)
        let seconds = Double(file.length) / file.fileFormat.sampleRate
        // AAC pads and primes by a few frames either way.
        #expect(abs(seconds - 1.0) < 0.1)

        let fileMode = try FileManager.default.attributesOfItem(atPath: sidecar.url.path)[.posixPermissions]
        #expect((fileMode as? NSNumber)?.intValue == 0o600)
        let directory = sidecar.url.deletingLastPathComponent().path
        let directoryMode = try FileManager.default.attributesOfItem(atPath: directory)[.posixPermissions]
        #expect((directoryMode as? NSNumber)?.intValue == 0o700)
    }

    @Test func aCopyDoesNotShareTheSamples() throws {
        let original = try Self.tone(frames: 64)
        let copy = try #require(AudioSidecar.copy(original))
        let before = try #require(copy.floatChannelData?[0])[10]
        try #require(original.floatChannelData?[0])[10] = 9
        #expect(try #require(copy.floatChannelData?[0])[10] == before)
        #expect(copy.frameLength == original.frameLength)
    }

    @Test func writesAfterCloseAreDropped() throws {
        let sidecar = try AudioSidecar(prefix: "notch-test")
        defer { try? FileManager.default.removeItem(at: sidecar.url) }
        sidecar.close()
        sidecar.write(copyOf: try Self.tone(frames: 1_600))
        sidecar.close()
        #expect(!FileManager.default.fileExists(atPath: sidecar.url.path))
    }
}
