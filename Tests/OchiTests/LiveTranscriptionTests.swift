import AVFoundation
import Testing
@testable import Ochi

struct LiveTranscriptionTests {
    @Test func firstWindowFitsAShortDictation() {
        let config = LiveTranscription.config
        #expect(config.chunkSeconds + config.rightContextSeconds <= 1.5)
        #expect(config.chunkSeconds < 1)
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
    func draftUsesOnlyTheFirstEightTenthsOfASecond(rate: Int) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
        let frames = AVAudioFrameCount(rate / 10)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        buffer.floatChannelData![0].update(repeating: 0.1, count: Int(frames))
        var opening = LiveTranscription.Opening()
        for _ in 0..<7 { #expect(opening.append(buffer) == nil) }
        #expect(opening.append(buffer)?.count == 12_800)
        for _ in 0..<8 { #expect(opening.append(buffer) == nil) }
    }

    #if arch(arm64)
    @Test func previewDecoderIsExclusiveUntilResetAndDiscardedOnEviction() async throws {
        let models = SpeechModels()
        await models.preparePreview { _ in }?.value
        let first = try #require(await models.takePreview())
        #expect(await models.takePreview() == nil)
        await models.returnPreview(first)
        let second = try #require(await models.takePreview())
        #expect(first === second)
        await models.unload()
        await models.returnPreview(second)
        #expect(await models.takePreview() == nil)
    }

    @Test func failedPreviewLoadCanRetryWithoutBlockingDictation() async {
        struct Offline: Error {}
        let models = SpeechModels()
        await models.preparePreview { _ in throw Offline() }?.value
        #expect(await models.takePreview() == nil)
        await models.preparePreview { _ in }?.value
        #expect(await models.takePreview() != nil)
    }

    @Test func cancelledPreviewLoadCanRetryOnTheNextDictation() async {
        let models = SpeechModels()
        let load = await models.preparePreview { _ in
            try await Task.sleep(for: .seconds(10))
        }
        let waiter = Task {
            if let load {
                await withTaskCancellationHandler {
                    await load.value
                } onCancel: {
                    load.cancel()
                }
            }
        }
        waiter.cancel()
        await waiter.value
        #expect(await models.takePreview() == nil)
        await models.preparePreview { _ in }?.value
        #expect(await models.takePreview() != nil)
    }

    @Test func idleEvictionSleepsOnlyTheRemainingWindowAfterTouch() async throws {
        // 200 ms limit with a 60 ms load: 1x idle expires at ~260 ms, whereas the old 2x bug held until ~400 ms.
        let models = SpeechModels(idleLimit: .milliseconds(200))
        await models.preparePreview { _ in
            try await Task.sleep(for: .milliseconds(60))
        }?.value
        let loaded = try #require(await models.takePreview())
        await models.returnPreview(loaded)
        try await Task.sleep(for: .milliseconds(270))
        #expect(await models.takePreview() == nil)
    }

    @Test func downloadProgressQuantizesToWholePercentSteps() {
        #expect(SpeechModels.quantizedFraction(0.1234) == 0.12)
        #expect(SpeechModels.quantizedFraction(0.1249) == 0.12)
        #expect(SpeechModels.quantizedFraction(0.1251) == 0.13)
        #expect(SpeechModels.quantizedFraction(-0.5) == 0)
        #expect(SpeechModels.quantizedFraction(1.4) == 1)
    }
    #endif
}
