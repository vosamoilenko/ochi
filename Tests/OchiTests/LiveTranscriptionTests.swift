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
        #expect(LiveResultCoordinator.minimumTrailingSilenceSamples >= 3_200)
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
        #expect(abs(snapshot.samples.count - 8_000) <= 64)
        #expect(snapshot.lastSpeechSampleEnd > 7_000)
        #expect(accumulator.count == snapshot.samples.count)

        let taken = accumulator.takeAll()
        #expect(taken.samples.count == snapshot.samples.count)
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

    @Test func sampleAccumulatorTracksTrailingSilenceAfterSpeechEvenWithRoomNoise() {
        let accumulator = SampleAccumulator()
        // 400 ms quiet room floor (~0.002 RMS), then 500 ms speech (~0.08 RMS), then 320 ms room floor.
        let room: (Int) -> [Float] = { count in
            (0..<count).map { sin(Float($0) * 0.1) * 0.002 }
        }
        let speech: (Int) -> [Float] = { count in
            (0..<count).map { sin(Float($0) * 0.2) * 0.1 }
        }
        accumulator.append(samples: room(6_400))
        let afterSpeech = accumulator.append(samples: speech(8_000))
        #expect(afterSpeech.lastSpeechSampleEnd >= 14_080)
        let afterPause = accumulator.append(samples: room(5_120))
        #expect(afterPause.lastSpeechSampleEnd == afterSpeech.lastSpeechSampleEnd)
        #expect(afterPause.trailingSilenceSamples >= LiveResultCoordinator.minimumTrailingSilenceSamples)
    }

    @Test func coordinatorPath1InstantResolveSkipsFinalDecodeWhenTailIsSilent() async {
        let coordinator = LiveResultCoordinator()
        let settledSnap = SampleAccumulator.AudioSnapshot(
            samples: [Float](repeating: 0, count: 20_000),
            lastSpeechSampleEnd: 15_000,
            lastStrictActivitySampleEnd: 15_320
        )
        _ = await coordinator.runPass(snapshot: settledSnap) {
            LiveResultCoordinator.Settled(
                sampleCount: settledSnap.samples.count,
                lastSpeechSampleEnd: settledSnap.lastSpeechSampleEnd,
                lastActivitySampleEnd: settledSnap.lastStrictActivitySampleEnd,
                segments: [TranscriptSegment(start: 0, text: "already done.")],
                text: "already done."
            )
        }

        // Only silence arrived between sample 20_000 and stop at 24_000.
        let silentTailStop = SampleAccumulator.AudioSnapshot(
            samples: [Float](repeating: 0, count: 24_000),
            lastSpeechSampleEnd: 15_000,
            lastStrictActivitySampleEnd: 15_320
        )
        let instant = coordinator.tryInstantResolve(finalSnapshot: silentTailStop)
        #expect(instant?.text == "already done.")

        // Any strict activity after settled activity invalidates Path 1 so nothing is clipped.
        let lateSpeechStop = SampleAccumulator.AudioSnapshot(
            samples: [Float](repeating: 0, count: 24_000),
            lastSpeechSampleEnd: 15_000,
            lastStrictActivitySampleEnd: 22_000
        )
        #expect(coordinator.tryInstantResolve(finalSnapshot: lateSpeechStop) == nil)
    }

    @Test func coordinatorPath2AdoptsInFlightEndpointPassWithoutCancelling() async {
        let coordinator = LiveResultCoordinator()
        let snap = SampleAccumulator.AudioSnapshot(
            samples: [Float](repeating: 0, count: 20_000),
            lastSpeechSampleEnd: 15_000,
            lastStrictActivitySampleEnd: 15_000
        )
        let started = AsyncStream<Void>.makeStream()
        let liveRunner = Task {
            await coordinator.runPass(snapshot: snap) {
                started.continuation.yield()
                try? await Task.sleep(for: .milliseconds(35))
                guard !Task.isCancelled else { return nil }
                return LiveResultCoordinator.Settled(
                    sampleCount: snap.samples.count,
                    lastSpeechSampleEnd: snap.lastSpeechSampleEnd,
                    lastActivitySampleEnd: snap.lastStrictActivitySampleEnd,
                    segments: [TranscriptSegment(start: 0, text: "adopted in flight.")],
                    text: "adopted in flight."
                )
            }
        }
        for await _ in started.stream { break }
        // Cancel the outer loop like stopRecording() does; coordinator must adopt the inner pass.
        liveRunner.cancel()

        let finalSnap = SampleAccumulator.AudioSnapshot(
            samples: [Float](repeating: 0, count: 22_000),
            lastSpeechSampleEnd: 15_000,
            lastStrictActivitySampleEnd: 15_000
        )
        let adopted = await coordinator.resolveAtStop(finalSnapshot: finalSnap)
        #expect(adopted?.text == "adopted in flight.")
    }

    @Test func coordinatorPath3CancelsStaleInFlightPassWhenNewSpeechArrived() async {
        let coordinator = LiveResultCoordinator()
        let snap = SampleAccumulator.AudioSnapshot(
            samples: [Float](repeating: 0, count: 20_000),
            lastSpeechSampleEnd: 15_000,
            lastStrictActivitySampleEnd: 15_000
        )
        let started = AsyncStream<Void>.makeStream()
        let wasCancelled = Mutex<Bool>(false)
        let liveRunner = Task {
            await coordinator.runPass(snapshot: snap) {
                started.continuation.yield()
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    wasCancelled.withLock { $0 = true }
                    return nil
                }
                return nil
            }
        }
        for await _ in started.stream { break }
        liveRunner.cancel()

        let newSpeechSnap = SampleAccumulator.AudioSnapshot(
            samples: [Float](repeating: 0, count: 24_000),
            lastSpeechSampleEnd: 23_000,
            lastStrictActivitySampleEnd: 23_000
        )
        let resolved = await coordinator.resolveAtStop(finalSnapshot: newSpeechSnap)
        #expect(resolved == nil)
        #expect(wasCancelled.withLock { $0 })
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

    @Test func warningMemoryPressureDoesNotEvictIdleModel() async throws {
        let models = SpeechModels(idleLimit: .seconds(60))
        try await models.loadForTesting {}
        await models.handleMemoryPressure(critical: false)
        #expect(await models.isLoaded)
        await models.handleMemoryPressure(critical: true)
        #expect(!(await models.isLoaded))
    }

    @Test func downloadProgressQuantizesToWholePercentSteps() {
        #expect(SpeechModels.quantizedFraction(0.1234) == 0.12)
        #expect(SpeechModels.quantizedFraction(0.1249) == 0.12)
        #expect(SpeechModels.quantizedFraction(0.1251) == 0.13)
        #expect(SpeechModels.quantizedFraction(-0.5) == 0)
        #expect(SpeechModels.quantizedFraction(1.4) == 1)
    }

    @Test @MainActor func finishRecordingAdoptsCoordinatorBeforeCallingProvider() async throws {
        final class Counter: @unchecked Sendable {
            private let count = Mutex<Int>(0)
            func inc() { count.withLock { $0 += 1 } }
            var value: Int { count.withLock { $0 } }
        }

        struct CountingProvider: TranscriptionProvider {
            let calls: Counter
            var prefersAudioSamples: Bool { true }
            func transcribe(fileURL: URL) async throws -> [TranscriptSegment] {
                calls.inc()
                return []
            }
            func transcribe(samples: [Float], reuse: BatchWindowReuseContext?) async throws -> [TranscriptSegment] {
                calls.inc()
                return [TranscriptSegment(start: 0, text: "fallback transcript")]
            }
        }

        let calls = Counter()
        let provider = CountingProvider(calls: calls)
        let session = TranscribeSession { provider }
        var delivered: String?
        session.onTranscript = { text, _ in delivered = text }

        let coordinator = LiveResultCoordinator()
        let snap = SampleAccumulator.AudioSnapshot(
            samples: [Float](repeating: 0, count: 20_000),
            lastSpeechSampleEnd: 15_000,
            lastStrictActivitySampleEnd: 15_000
        )
        _ = await coordinator.runPass(snapshot: snap) {
            LiveResultCoordinator.Settled(
                sampleCount: snap.samples.count,
                lastSpeechSampleEnd: snap.lastSpeechSampleEnd,
                lastActivitySampleEnd: snap.lastStrictActivitySampleEnd,
                segments: [TranscriptSegment(start: 0, text: "instant settled")],
                text: "instant settled"
            )
        }

        await session.finishRecording(
            .samples(snap),
            provider: provider,
            reuse: BatchWindowReuseContext(),
            coordinator: coordinator,
            pendingLive: nil,
            into: nil
        )

        #expect(delivered == "instant settled")
        #expect(calls.value == 0)
        #expect(session.state == .idle)
    }

    @Test @MainActor func finishRecordingFallsBackToProviderWhenLateSpeechInvalidatesCoordinator() async throws {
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
            try? await Task.sleep(for: .milliseconds(30))
            events.record("live-drained")
        }
        let snap = SampleAccumulator.AudioSnapshot(
            samples: [Float](repeating: 0.1, count: 8_000),
            lastSpeechSampleEnd: 8_000,
            lastStrictActivitySampleEnd: 8_000
        )
        await session.finishRecording(
            .samples(snap),
            provider: provider,
            reuse: BatchWindowReuseContext(),
            coordinator: LiveResultCoordinator(),
            pendingLive: pendingLive,
            into: nil
        )

        #expect(delivered == "fast transcript")
        #expect(session.lastTranscript == "fast transcript")
        #expect(session.state == .idle)
        #expect(events.all == ["live-drained", "samples:8000:reuse=true"])
    }

    @Test func clipboardServiceMarkOwnWriteSyncSuppressesSelfCapture() async throws {
        let store = try ClipStore.inMemory(vault: StubSecretVault())
        let service = ClipboardService(store: store, initialChangeCount: 10)
        service.markOwnWriteSync(changeCount: 11)
        let reading = PasteboardReading(
            changeCount: 11,
            snapshot: PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "dictated text"),
            sourceBundleID: "com.ochi.app"
        )
        let captured = await service.handle(reading)
        #expect(captured == nil)
        #expect(try await store.records().isEmpty)
    }
}
