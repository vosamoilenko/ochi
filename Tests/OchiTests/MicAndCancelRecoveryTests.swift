import AVFoundation
import Foundation
import Testing

@testable import Ochi

@Suite struct MicAndCancelRecoveryTests {
    @Test func sampleAccumulatorSurvivesMidRecordingFormatSwitches() throws {
        let accumulator = SampleAccumulator()

        // Simulate AirPods starting at 48 kHz stereo A2DP, then switching to 16 kHz mono HFP,
        // then switching to 24 kHz mono wideband HFP.
        let formats: [(rate: Double, channels: AVAudioChannelCount, frames: AVAudioFrameCount)] = [
            (48_000, 2, 1_920), // 40 ms
            (16_000, 1, 640),   // 40 ms
            (24_000, 1, 960),   // 40 ms
        ]

        var previousCount = 0
        for spec in formats {
            let format = try #require(
                AVAudioFormat(standardFormatWithSampleRate: spec.rate, channels: spec.channels)
            )
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: spec.frames))
            buffer.frameLength = spec.frames
            if let data = buffer.floatChannelData {
                for ch in 0..<Int(spec.channels) {
                    for i in 0..<Int(spec.frames) {
                        data[ch][i] = sin(Float(i) * 0.05) * 0.2
                    }
                }
            }
            let progress = accumulator.append(buffer)
            #expect(progress.sampleCount > previousCount)
            previousCount = progress.sampleCount
        }

        // Total duration ~120 ms at 16 kHz ≈ 1920 samples (allow small resampler filter edge tolerance).
        let snap = accumulator.snapshot()
        #expect(snap.samples.count >= 1_700)
        #expect(snap.lastSpeechSampleEnd > 0)
    }

    @MainActor
    @Test func cancelPromptAutoDismissesAfterTimeout() async throws {
        let session = TranscribeSession(cancelPromptLimit: .milliseconds(80)) {
            ParakeetTranscriptionProvider()
        }
        session.setStateForTesting(.recording(live: ""))

        session.askCancel()
        #expect(session.isAskingCancel)

        let deadline = ContinuousClock.now + .seconds(2)
        while session.isAskingCancel && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!session.isAskingCancel)
        #expect(session.isRecording)
    }

    @MainActor
    @Test func keepRecordingDisarmsCancelPromptImmediately() {
        let session = TranscribeSession(cancelPromptLimit: .seconds(10)) {
            ParakeetTranscriptionProvider()
        }
        session.setStateForTesting(.recording(live: ""))

        session.askCancel()
        #expect(session.isAskingCancel)

        session.keepRecording()
        #expect(!session.isAskingCancel)
        #expect(session.isRecording)
    }
}
