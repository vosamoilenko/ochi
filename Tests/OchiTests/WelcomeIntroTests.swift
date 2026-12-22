import Testing

@testable import Ochi

@Suite @MainActor struct WelcomeIntroTests {
    @Test func allFourStepsHaveCopy() {
        #expect(WelcomeStep.allCases == [.shelf, .voice, .draw, .ready])
        for step in WelcomeStep.allCases {
            #expect(!step.eyebrow.isEmpty)
            #expect(!step.title.isEmpty)
            #expect(!step.subtitle.isEmpty)
        }
    }

    @Test func bloomEyesWakeUpChoreographyOpensAndLiftsToRest() {
        let eyes = BloomEyesModel()
        #expect(!eyes.isUIRevealed)
        #expect(!eyes.isAwake)
        #expect(eyes.open.x == 0)

        for _ in 0..<(6 * 120) {
            eyes.tick(dt: 1.0 / 120.0)
        }

        #expect(eyes.isUIRevealed)
        #expect(eyes.isAwake)
        #expect(eyes.open.x > 0.85)
        #expect(abs(eyes.posY.x - BloomEyesModel.restY) < 6)

        eyes.triggerHappy(duration: 0.6)
        for _ in 0..<24 {
            eyes.tick(dt: 1.0 / 120.0)
        }
        #expect(eyes.smile.x > 0.3)

        eyes.replayWakeUp()
        #expect(!eyes.isUIRevealed)
        #expect(!eyes.isAwake)
        #expect(eyes.open.x == 0)
    }
}
