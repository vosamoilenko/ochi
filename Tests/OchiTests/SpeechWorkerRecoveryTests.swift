import Foundation
import OchiWire
import Synchronization
import Testing

@testable import Ochi

/// A dictation must survive its helper: the recording is still in memory when the helper is gone.
@Suite(.serialized) struct SpeechWorkerRecoveryTests {
    private let audio = [Float](repeating: 0.1, count: 16_000)

    @Test(arguments: [FakeSpeechWorker.Fault.dieOnAudio, .dieOnFinish])
    func aWorkerThatDiesMidDictationIsReplacedAndTheRecordingTranscribed(
        fault: FakeSpeechWorker.Fault
    ) async throws {
        let worker = try FakeSpeechWorker(fault)
        defer { worker.remove() }
        let session = handle(worker.client)
        session.enqueue(audio)

        let segments = try? await session.finish(fallbackSamples: audio)
        #expect(segments?.map(\.text) == ["batch 16000"])
    }

    /// Two and a half seconds of audio fill the pipe, so this also covers a client blocked inside `write`.
    @Test func aWorkerThatStopsAnsweringIsReplaced() async throws {
        let worker = try FakeSpeechWorker(.hangAfterReady)
        defer { worker.remove() }
        let long = [Float](repeating: 0.1, count: 40_000)
        let session = handle(worker.client, finishGrace: .milliseconds(200))
        session.enqueue(long)

        let segments = try? await session.finish(fallbackSamples: long)
        #expect(segments?.map(\.text) == ["batch 40000"])
    }

    @Test func aWorkerRestartedBehindTheSessionStillYieldsTheRecording() async throws {
        let worker = try FakeSpeechWorker(.dieOnAudio)
        defer { worker.remove() }
        let session = handle(worker.client)
        session.enqueue(audio)
        try await worker.waitForEvent("begin")
        try await waitUntilStopped(worker.client)
        // A wake-from-sleep prewarm does the same: a new helper that knows nothing about this session.
        try await worker.client.ping()

        let segments = try? await session.finish(fallbackSamples: audio)
        #expect(segments?.map(\.text) == ["batch 16000"])
    }

    /// Used to resume one continuation twice, which traps and takes the whole app down.
    @Test func aFailedWriteFailsTheRequestOnce() async throws {
        let worker = try FakeSpeechWorker(.closeInputAfterReady)
        defer { worker.remove() }
        try await worker.client.beginStreaming(
            sessionID: "s", model: .englishUnified, useVAD: true, onPartial: { _ in }
        )
        try await worker.waitForEvent("closed")

        await #expect(throws: (any Error).self) {
            _ = try await worker.client.finishStreaming(sessionID: "s")
        }
        try await worker.client.ping()
    }

    @Test func aRequestInFlightDoesNotHangWhenItsWorkerIsReplaced() async throws {
        let worker = try FakeSpeechWorker(.dieHoldingOutput)
        defer { worker.remove() }
        let client = worker.client
        let answered = Flag()
        Task {
            _ = try? await client.transcribeFile(path: "/x.wav", model: .englishUnified, useVAD: true)
            answered.value.store(true, ordering: .relaxed)
        }
        try await worker.waitForEvent("transcribeFile")
        try await waitUntilStopped(client)
        try await client.ping()

        let deadline = ContinuousClock.now + .seconds(5)
        while !answered.value.load(ordering: .relaxed), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let didAnswer = answered.value.load(ordering: .relaxed)
        #expect(didAnswer)
    }

    @Test func aSessionCancelledBeforeItStartsNeverReachesTheWorker() async throws {
        let worker = try FakeSpeechWorker(.none)
        defer { worker.remove() }
        let client = worker.client
        try await client.ping()
        let begin = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await client.beginStreaming(
                sessionID: "late", model: .englishUnified, useVAD: true, onPartial: { _ in }
            )
        }
        _ = await begin.result
        // Requests are read in order, so the pong proves a `begin` would have been logged by now.
        try await client.ping()
        #expect(!worker.events.contains("begin"))
    }

    /// One 64 MB frame is the wire limit: about 17.5 minutes of audio.
    @Test func aRecordingLongerThanOneFrameIsTranscribed() async throws {
        let worker = try FakeSpeechWorker(.none)
        defer { worker.remove() }
        let count = Int(SpeechWireFrame.maxPayloadBytes) / MemoryLayout<Float>.size + 1_000
        let text = try? await worker.client.transcribeSamples(
            [Float](repeating: 0, count: count), model: .multilingualV3, useVAD: false
        )
        #expect(text == "batch \(count)")
    }

    private final class Flag: Sendable {
        let value = Atomic<Bool>(false)
    }

    private func handle(
        _ client: SpeechWorkerClient, finishGrace: Duration = .seconds(45)
    ) -> WorkerStreamingSessionHandle {
        WorkerStreamingSessionHandle(
            model: .englishUnified,
            useVAD: true,
            publishCaptions: false,
            cleanFillers: false,
            client: client,
            finishGrace: finishGrace,
            onPartial: { _ in }
        )
    }

    /// Only after the worker logged something: a client that never spawned is not running either.
    private func waitUntilStopped(_ client: SpeechWorkerClient) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if await !client.isRunning { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
