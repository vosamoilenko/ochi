import AVFoundation
import FluidAudio
import Foundation
import Synchronization
import Testing
@testable import Ochi

struct LiveTranscriptionTests {
    @Test func previewCadenceFitsAShortDictation() {
        #expect(LiveTranscription.minimumPreviewSamples <= 16_000)
        #expect(LiveTranscription.previewStrideSamples <= 16_000)
        #expect(LiveTranscription.checkpointStartSamples > 16_000 * 15)
    }

    @Test func eachSnapshotReplacesThePreviousHypothesis() {
        #expect(LiveTranscription.preview(confirmed: "", volatile: " send the note ") == "send the note")
        #expect(LiveTranscription.preview(confirmed: "send the", volatile: "notes") == "send the notes")
        #expect(LiveTranscription.preview(confirmed: "done.", volatile: "") == "done.")
        #expect(LiveTranscription.preview(confirmed: "", volatile: "  ") == "")
    }

    @Test func longRecordingsOnlySendRecentWordsToTheView() {
        let long = String(repeating: "開発 ", count: 500)
        let text = LiveTranscription.preview(confirmed: long, volatile: "newest word")
        #expect(text.count <= 160)
        #expect(text.hasSuffix("開発 newest word"))
    }

    @Test(arguments: [16_000, 48_000])
    func sampleAccumulatorResamplesTo16kHzMono(rate: Int) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
        let frames = AVAudioFrameCount(rate / 10)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        buffer.floatChannelData![0].update(repeating: 0.1, count: Int(frames))

        let accumulator = SampleAccumulator()
        for _ in 0..<5 {
            accumulator.append(buffer)
        }
        let snapshot = accumulator.snapshot()
        // 500 ms at 16 kHz = 8,000 samples (allow small resampler filter priming variance).
        #expect(abs(snapshot.count - 8_000) <= 64)
        #expect(accumulator.count == snapshot.count)

        let taken = accumulator.takeAll()
        #expect(taken.count == snapshot.count)
        #expect(accumulator.count == 0)
    }

    @Test func sampleAccumulatorHandlesMidRecordingSampleRateSwitch() throws {
        let accumulator = SampleAccumulator()
        for rate in [48_000.0, 16_000.0] {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
            let frames = AVAudioFrameCount(rate / 5)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            buffer.floatChannelData![0].update(repeating: 0.25, count: Int(frames))
            accumulator.append(buffer)
        }
        // 200 ms + 200 ms = 400 ms at 16 kHz = 6,400 samples.
        #expect(abs(accumulator.count - 6_400) <= 64)
    }

    @Test func failedLoadCanRetryWithoutBlockingDictation() async throws {
        struct Offline: Error {}
        let models = SpeechModels()
        do {
            try await models.loadForTesting { throw Offline() }
            Issue.record("Expected Offline error")
        } catch is Offline {}
        #expect(!(await models.isLoaded))
        try await models.loadForTesting {}
        #expect(await models.isLoaded)
    }

    @Test func idleEvictionSleepsOnlyTheRemainingWindowAfterTouch() async throws {
        let models = SpeechModels(idleLimit: .milliseconds(200))
        try await models.loadForTesting {
            try await Task.sleep(for: .milliseconds(60))
        }
        #expect(await models.isLoaded)
        try await Task.sleep(for: .milliseconds(270))
        #expect(!(await models.isLoaded))
    }

    @Test func activeLeasePreventsIdleAndWarningMemoryPressureEviction() async throws {
        let models = SpeechModels(idleLimit: .milliseconds(120))
        await models.acquire()
        try await models.loadForTesting {}
        await models.handleMemoryPressure(critical: false)
        #expect(await models.isLoaded)
        try await Task.sleep(for: .milliseconds(180))
        #expect(await models.isLoaded)
        await models.handleMemoryPressure(critical: true)
        #expect(!(await models.isLoaded))
        await models.release()
    }

    @Test func downloadProgressQuantizesToWholePercentSteps() {
        #expect(SpeechModels.quantizedFraction(0.1234) == 0.12)
        #expect(SpeechModels.quantizedFraction(0.1249) == 0.12)
        #expect(SpeechModels.quantizedFraction(0.1251) == 0.13)
        #expect(SpeechModels.quantizedFraction(-0.5) == 0)
        #expect(SpeechModels.quantizedFraction(1.4) == 1)
    }

    @Test @MainActor func finishRecordingWaitsForCancelledPreviewAndUsesSamples() async throws {
        final class RecordingEvents: @unchecked Sendable {
            private let events = Mutex<[String]>([])
            func record(_ event: String) { events.withLock { $0.append(event) } }
            var all: [String] { events.withLock { $0 } }
        }

        struct SampleProvider: TranscriptionProvider {
            let events: RecordingEvents
            var prefersAudioSamples: Bool { true }
            func transcribe(fileURL: URL) async throws -> [TranscriptSegment] {
                events.record("file")
                return []
            }
            func transcribe(samples: [Float], reuse: BatchWindowReuseContext?) async throws -> [TranscriptSegment] {
                events.record("samples:\(samples.count):reuse=\(reuse != nil)")
                return [TranscriptSegment(start: 0, text: "fast transcript")]
            }
        }

        let events = RecordingEvents()
        let provider = SampleProvider(events: events)
        let session = TranscribeSession { provider }
        var delivered: String?
        session.onTranscript = { text, _ in delivered = text }

        let pendingLive = Task {
            try? await Task.sleep(for: .milliseconds(40))
            events.record("live-drained")
        }
        let reuse = BatchWindowReuseContext()
        await session.finishRecording(
            .samples([Float](repeating: 0.1, count: 8_000)),
            provider: provider,
            reuse: reuse,
            pendingLive: pendingLive,
            into: nil
        )

        #expect(delivered == "fast transcript")
        #expect(session.lastTranscript == "fast transcript")
        #expect(session.state == .idle)
        #expect(events.all == ["live-drained", "samples:8000:reuse=true"])
    }
}
