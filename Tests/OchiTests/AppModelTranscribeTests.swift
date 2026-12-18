import Foundation
import Testing

@testable import Ochi

@Suite @MainActor struct AppModelTranscribeTests {
    private func model() throws -> AppModel {
        AppModel(store: try ClipStore.inMemory(vault: StubSecretVault()))
    }

    private func settle(_ model: AppModel, until: (AppModel) -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline {
            if until(model) { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func aTranscriptBecomesAnOrdinaryTextClip() async throws {
        let model = try model()
        model.insertTranscript("  what was said  ", into: nil)
        await settle(model) { !$0.clips.isEmpty }

        let clip = try #require(model.clips.first)
        #expect(clip.kind == .text)
        #expect(clip.text == "what was said")
        #expect(clip.sourceBundleID == "transcription")
    }

    @Test func aBlankTranscriptInsertsNothing() async throws {
        let model = try model()
        model.insertTranscript("   \n ", into: nil)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.clips.isEmpty)
    }
}
