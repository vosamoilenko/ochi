import Darwin
import Foundation
import OchiWire
import Testing

@testable import Ochi

@Suite struct SpeechWorkerTests {
    @Test func speechWireFramesRoundTripJSONAndPCMOverPipe() throws {
        var fds: [Int32] = [0, 0]
        #expect(Darwin.pipe(&fds) == 0)
        let readFD = fds[0]
        let writeFD = fds[1]
        defer {
            Darwin.close(readFD)
            Darwin.close(writeFD)
        }

        let req = SpeechWorkerRequest.begin(sessionID: "s1", model: .englishUnified, useVAD: true)
        let samples: [Float] = [0.0, -0.25, 0.5, 0.99, -1.0]

        let jsonBytes = try SpeechWireFrame.encodeJSON(req)
        let pcmBytes = SpeechWireFrame.encodePCM(samples)
        #expect(SpeechWireFrame.writeAll(jsonBytes, to: writeFD))
        #expect(SpeechWireFrame.writeAll(pcmBytes, to: writeFD))

        let first = try #require(SpeechWireFrame.readNext(from: readFD))
        guard case .json(let decodedData) = first else {
            Issue.record("Expected JSON frame")
            return
        }
        let decodedReq = try JSONDecoder().decode(SpeechWorkerRequest.self, from: decodedData)
        #expect(decodedReq == req)

        let second = try #require(SpeechWireFrame.readNext(from: readFD))
        guard case .pcm(let decodedSamples) = second else {
            Issue.record("Expected PCM frame")
            return
        }
        #expect(decodedSamples == samples)
    }

    @Test func aSampleBatchIsCompleteOnlyWhenEveryAnnouncedSampleArrived() {
        var batch = SpeechSampleBatch(expectedCount: 5)
        #expect(!batch.isComplete)
        batch.append([1, 2, 3])
        #expect(!batch.isComplete)
        batch.append([4, 5])
        #expect(batch.isComplete)
        #expect(batch.samples == [1, 2, 3, 4, 5])
        #expect(SpeechSampleBatch(expectedCount: 0).isComplete)
    }

    @Test func aTruncatedOrOversizedFrameEndsTheStreamInsteadOfYieldingData() throws {
        let whole = SpeechWireFrame.encodePCM([1, 2, 3])
        let oversized = Data([0xFF, 0xFF, 0xFF, 0xFF, SpeechWireFrame.kindPCM])
        for bytes in [whole.prefix(3), whole.prefix(9), oversized] {
            var fds: [Int32] = [0, 0]
            #expect(Darwin.pipe(&fds) == 0)
            defer { Darwin.close(fds[0]) }
            #expect(SpeechWireFrame.writeAll(Data(bytes), to: fds[1]))
            Darwin.close(fds[1])
            #expect(SpeechWireFrame.readNext(from: fds[0]) == nil)
        }
    }

    @Test func workerSubprocessPingsAutoExitsWhenIdleAndRespawnsCleanly() async throws {
        guard let workerURL = locateBuiltWorker() else {
            Issue.record("OchiSpeechWorker binary was not found next to test products")
            return
        }

        let client = SpeechWorkerClient(
            executableURL: workerURL,
            arguments: ["--idle-seconds", "0.3"]
        )
        defer { Task { await client.shutdown() } }

        try await client.ping()
        #expect(await client.isRunning)

        // Wait past the 300 ms idle timeout; worker must self-exit cleanly so CoreML pages return to OS.
        let deadline = ContinuousClock.now + .seconds(3)
        while await client.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await !client.isRunning)

        // Next request transparently respawns a fresh worker.
        try await client.ping()
        #expect(await client.isRunning)

        await client.shutdown()
        #expect(await !client.isRunning)
    }

    /// The app ignores SIGTERM in favour of a dispatch source, and an ignored signal stays ignored across exec.
    @Test func workerObeysTerminateFromAParentThatIgnoresSIGTERM() async throws {
        let workerURL = try #require(locateBuiltWorker())
        let previous = signal(SIGTERM, SIG_IGN)
        defer { signal(SIGTERM, previous) }

        let client = SpeechWorkerClient(executableURL: workerURL)
        try await client.ping()
        client.terminateSynchronously()

        let deadline = ContinuousClock.now + .seconds(5)
        while await client.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await !client.isRunning)
        await client.shutdown()
    }

    private func locateBuiltWorker() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(execDir.appendingPathComponent("OchiSpeechWorker"))
            candidates.append(execDir.deletingLastPathComponent().appendingPathComponent("OchiSpeechWorker"))
        }
        if let argv0 = ProcessInfo.processInfo.arguments.first {
            let dir = URL(fileURLWithPath: argv0).deletingLastPathComponent()
            candidates.append(dir.appendingPathComponent("OchiSpeechWorker"))
            candidates.append(dir.deletingLastPathComponent().appendingPathComponent("OchiSpeechWorker"))
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent(".build/debug/OchiSpeechWorker"))
        candidates.append(cwd.appendingPathComponent(".build/arm64-apple-macosx/debug/OchiSpeechWorker"))

        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }
}
