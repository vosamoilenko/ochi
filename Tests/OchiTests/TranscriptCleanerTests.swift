import Foundation
import Testing

@testable import Ochi

@Suite struct TranscriptCleanerTests {
    @Test func removesStraySpacesBeforePunctuation() {
        #expect(
            TranscriptCleaner.clean("Hello world . How are you , really ?", removeFillers: false)
                == "Hello world. How are you, really?"
        )
        #expect(
            TranscriptCleaner.clean("Can you fix this ? .", removeFillers: false)
                == "Can you fix this?"
        )
    }

    @Test func preservesEllipsesAndIdentifiers() {
        #expect(
            TranscriptCleaner.clean("Wait... check foo.bar in App.swift.", removeFillers: true)
                == "Wait... check foo.bar in App.swift."
        )
    }

    @Test func stripsStandaloneFillersAndRecapitalizes() {
        #expect(
            TranscriptCleaner.clean("Um, yes and no.", removeFillers: true)
                == "Yes and no."
        )
        #expect(
            TranscriptCleaner.clean("So I think, uh, we should ship it.", removeFillers: true)
                == "So I think, we should ship it."
        )
        #expect(
            TranscriptCleaner.clean("First done. Uh, second next.", removeFillers: true)
                == "First done. Second next."
        )
        #expect(
            TranscriptCleaner.clean("I am done, uh.", removeFillers: true)
                == "I am done."
        )
        #expect(
            TranscriptCleaner.clean("Bring an umbrella and err on caution.", removeFillers: true)
                == "Bring an umbrella and err on caution."
        )
    }

    @Test func preservesOpeningPunctuationAroundFillers() {
        #expect(
            TranscriptCleaner.clean("(um yes) and \"Uh, hello\"", removeFillers: true)
                == "(yes) and \"Hello\""
        )
    }

    @Test func collapsesStuttersWithoutBreakingValidDoubles() {
        #expect(
            TranscriptCleaner.clean("I I think the the model got bigger bigger bigger.", removeFillers: true)
                == "I think the model got bigger."
        )
        #expect(
            TranscriptCleaner.clean("I knew that that had had a very very big impact.", removeFillers: true)
                == "I knew that that had had a very very big impact."
        )
    }

    @Test func removeFillersFalseLeavesFillersAndStuttersIntact() {
        #expect(
            TranscriptCleaner.clean("Um I I think so .", removeFillers: false)
                == "Um I I think so."
        )
    }

    @Test func keepsRepeatedDigitsAndSpelledLetters() {
        #expect(
            TranscriptCleaner.clean("Call five five five one two two.", removeFillers: true)
                == "Call five five five one two two."
        )
        #expect(
            TranscriptCleaner.clean("Spell it A N N A.", removeFillers: true)
                == "Spell it A N N A."
        )
    }

    @Test func keepsTheSpaceBeforeAWordThatStartsWithADot() {
        #expect(
            TranscriptCleaner.clean("We use C#, .NET and a .gitignore file .", removeFillers: true)
                == "We use C#, .NET and a .gitignore file."
        )
    }
}
