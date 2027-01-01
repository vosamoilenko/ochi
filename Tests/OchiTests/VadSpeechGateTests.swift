import FluidAudio
import Foundation
import OchiWire
import Testing

@testable import Ochi

@Suite struct VadSpeechGateTests {
    private func chunk(_ value: Float, count: Int = VadSpeechGate.chunkSize) -> [Float] {
        [Float](repeating: value, count: count)
    }

    @Test func pureSilenceEmitsNothingAndFlagsNoSpeech() {
        var gate = VadSpeechGate()
        for _ in 0..<6 {
            let emitted = gate.push(chunk(0.01)) { _ in 0.05 }
            #expect(emitted.isEmpty)
        }
        #expect(gate.flush().isEmpty)
        #expect(!gate.didDetectSpeech)
        #expect(gate.emittedSampleCount == 0)
    }

    @Test func speechTriggerPrependsBoundedPrePadRingBuffer() {
        var gate = VadSpeechGate(prePadSamples: 7_168, silenceHoldChunks: 3)

        // Feed 3 silent chunks (12,288 samples): tagged with values 1, 2, 3.
        #expect(gate.push(chunk(1)) { _ in 0.02 }.isEmpty)
        #expect(gate.push(chunk(2)) { _ in 0.02 }.isEmpty)
        #expect(gate.push(chunk(3)) { _ in 0.02 }.isEmpty)

        // Trigger speech on chunk 4 (value 9): should emit 7,168 trailing pre-pad samples + 4,096 speech samples.
        let emitted = gate.push(chunk(9)) { _ in 0.9 }
        #expect(gate.didDetectSpeech)
        #expect(emitted.count == 7_168 + 4_096)
        // First pre-pad sample comes from chunk 2 (last 3,072 of chunk 2 + all 4,096 of chunk 3).
        #expect(emitted.first == 2)
        #expect(emitted[3_071] == 2)
        #expect(emitted[3_072] == 3)
        #expect(emitted[7_167] == 3)
        #expect(emitted[7_168] == 9)
        #expect(emitted.last == 9)
    }

    @Test func hysteresisAndSilenceHoldCloseGateAfterExtendedPause() {
        var gate = VadSpeechGate(prePadSamples: 0, silenceHoldChunks: 2)

        // Open speech gate.
        #expect(gate.push(chunk(1)) { _ in 0.8 }.count == 4_096)

        // Hysteresis band (0.40 is between negative 0.35 and positive 0.50): stays open without counting toward silence hold.
        #expect(gate.push(chunk(2)) { _ in 0.40 }.count == 4_096)
        #expect(gate.push(chunk(3)) { _ in 0.40 }.count == 4_096)

        // Two silent chunks below negative threshold are emitted as trailing hold, then gate closes.
        #expect(gate.push(chunk(4)) { _ in 0.10 }.count == 4_096)
        #expect(gate.push(chunk(5)) { _ in 0.10 }.count == 4_096)

        // Third silent chunk is suppressed.
        #expect(gate.push(chunk(6)) { _ in 0.10 }.isEmpty)
        #expect(gate.flush().isEmpty)
    }

    @Test func flushEmitsTrailingPartialChunkWhileGateIsOpen() {
        var gate = VadSpeechGate(prePadSamples: 0, silenceHoldChunks: 4)
        #expect(gate.push(chunk(1)) { _ in 0.9 }.count == 4_096)
        #expect(gate.push(chunk(2, count: 1_234)) { _ in 0.9 }.isEmpty)

        let tail = gate.flush()
        #expect(tail.count == 1_234)
        #expect(tail.first == 2)
    }

    @Test func aShortLastWordAfterAPauseIsNotDropped() async throws {
        var gate = VadSpeechGate(prePadSamples: 4_096, silenceHoldChunks: 2)
        #expect(gate.push(chunk(1)) { _ in 0.02 }.isEmpty)
        // Shorter than one VAD chunk, so nobody has looked at it when the recording stops.
        #expect(gate.push(chunk(2, count: 3_000)) { _ in 0.9 }.isEmpty)

        let tail = try await gate.flushAsync { _ in 0.9 }
        #expect(tail == chunk(1) + chunk(2, count: 3_000))
        #expect(gate.emittedSampleCount == 7_096)
    }

    @Test func aSilentRemainderIsStillSuppressed() async throws {
        var gate = VadSpeechGate()
        #expect(gate.push(chunk(1, count: 3_000)) { _ in 0.9 }.isEmpty)
        #expect(try await gate.flushAsync { _ in 0.02 }.isEmpty)
        #expect(!gate.didDetectSpeech)
    }

    @Test func heldAudioIsHandedOverOnceWhenDetectionFails() {
        var gate = VadSpeechGate(prePadSamples: 4_096)
        #expect(gate.push(chunk(1)) { _ in 0.02 }.isEmpty)
        #expect(gate.push(chunk(2, count: 100)) { _ in 0.02 }.isEmpty)
        #expect(gate.releaseHeldAudio() == chunk(1) + chunk(2, count: 100))
        #expect(gate.releaseHeldAudio().isEmpty)
    }

    @Test func pcmBufferRoundTripsSamplesAt16kMono() throws {
        let input: [Float] = [0.0, 0.25, -0.5, 0.75, -0.125]
        let buffer = try #require(UnifiedSpeechEngine.makePCMBuffer(from: input))
        #expect(buffer.format.sampleRate == 16_000)
        #expect(buffer.format.channelCount == 1)
        #expect(Int(buffer.frameLength) == input.count)
        let data = try #require(buffer.floatChannelData?[0])
        let output = Array(UnsafeBufferPointer(start: data, count: input.count))
        #expect(output == input)
    }

    @MainActor
    @Test func speechPreferencesDefaultAndPersist() {
        let suiteName = "com.ochi.tests.speech-prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = Preferences(defaults: defaults)
        #expect(prefs.speechModel == .englishUnified)
        #expect(prefs.cleanFillerWords == true)

        prefs.speechModel = .multilingualV3
        prefs.cleanFillerWords = false

        let reloaded = Preferences(defaults: defaults)
        #expect(reloaded.speechModel == .multilingualV3)
        #expect(reloaded.cleanFillerWords == false)
    }

    @MainActor
    @Test func finishRecordingPrefersStreamingSessionOverBatchProvider() async {
        struct FailIfBatchCalledProvider: TranscriptionProvider {
            var prefersAudioSamples: Bool { true }
            func transcribe(fileURL: URL) async throws -> [TranscriptSegment] {
                throw TranscriptionError("batch file should not run")
            }
            func transcribe(samples: [Float], reuse: BatchWindowReuseContext?) async throws -> [TranscriptSegment] {
                throw TranscriptionError("batch samples should not run")
            }
        }

        final class MockStreamingSession: StreamingTranscriptionSession, @unchecked Sendable {
            func enqueue(_ samples: [Float]) {}
            func finish(fallbackSamples: [Float]) async throws -> [TranscriptSegment] {
                [TranscriptSegment(start: 0, text: "Um, hello world .")]
            }
            func cancel() {}
        }

        let provider = FailIfBatchCalledProvider()
        let session = TranscribeSession { provider }
        var delivered: String?
        session.onTranscript = { text, _ in delivered = text }

        let snap = SampleAccumulator.AudioSnapshot(
            samples: [Float](repeating: 0.1, count: 16_000),
            lastSpeechSampleEnd: 16_000,
            lastStrictActivitySampleEnd: 16_000
        )
        await session.finishRecording(
            .samples(snap),
            provider: provider,
            streaming: MockStreamingSession(),
            reuse: nil,
            coordinator: nil,
            pendingLive: nil,
            into: nil
        )

        #expect(session.state == .idle)
        #expect(delivered == "Hello world.")
    }
}
