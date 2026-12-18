import Foundation
import Testing

@testable import Ochi

@Suite("Code sensitivity")
struct CodeSensitivityTests {
    @Test func strictRejectsOneLiners() {
        let source = "let x = items.filter { $0.isActive }"
        #expect(CodeHeuristic.isCode(source, tuning: .balanced))
        #expect(!CodeHeuristic.isCode(source, tuning: .strict))
        #expect(CodeHeuristic.isCode(source, tuning: .loose))
    }

    @Test func looseSurvivesAStraySentence() {
        let source = """
            This is the function I was telling you about earlier.
            func greet() {
                print("hi")
            }
            """
        #expect(!CodeHeuristic.isCode(source, tuning: .balanced))
        #expect(CodeHeuristic.isCode(source, tuning: .loose))
    }

    @Test func theDensityGateMoves() {
        let source = "cd /tmp\nrm -rf build\nnotes go here\nand more notes"
        let verdict = CodeHeuristic.verdict(for: source, tuning: .balanced)
        #expect(verdict.codeLineRatio == 0.5)
        #expect(!verdict.isCode)
        #expect(!CodeHeuristic.isCode(source, tuning: .strict))
        #expect(CodeHeuristic.isCode(source, tuning: .loose))
    }

    @Test func allPresetsAgreeOnTheUnambiguous() {
        let code = """
            struct Clip {
                let id: UUID
                var kind: ClipKind
                var text: String?
            }
            """
        let prose = """
            Thanks for the update on this.
            I will take a look tomorrow morning and get back to you.
            """
        for tuning in [CodeHeuristic.Tuning.strict, .balanced, .loose] {
            #expect(CodeHeuristic.isCode(code, tuning: tuning))
            #expect(!CodeHeuristic.isCode(prose, tuning: tuning))
        }
    }

    @Test func theThresholdIsClampedOnRead() {
        var wild = CodeHeuristic.Tuning()
        wild.densityThreshold = 9
        #expect(wild.threshold == CodeHeuristic.Tuning.densityRange.upperBound)
        wild.densityThreshold = -3
        #expect(wild.threshold == CodeHeuristic.Tuning.densityRange.lowerBound)
    }

    @Test func theDefaultTuningIsBalanced() {
        #expect(CodeSettings().tuning == .balanced)
        #expect(CodeSettings().isEnabled)
        #expect(CodeHeuristic.isCode("import Foundation"))
    }
}

@Suite("Preset cost")
struct PresetCostTests {
    private func codeCount(_ tuning: CodeHeuristic.Tuning) -> Int {
        CodeHeuristicTests.code.filter { CodeHeuristic.isCode($0.source, tuning: tuning) }.count
    }

    private func falsePositives(_ tuning: CodeHeuristic.Tuning) -> [String] {
        CodeHeuristicTests.text
            .filter { CodeHeuristic.isCode($0.source, tuning: tuning) }
            .map(\.name)
    }

    @Test func looseIsCleanOnTheCorpusAndThatProvesLittle() {
        #expect(falsePositives(.loose).isEmpty)
        #expect(codeCount(.loose) == CodeHeuristicTests.code.count)
    }

    @Test func strictRefusesEverySingleLineSnippet() {
        let refused = CodeHeuristicTests.code.filter {
            !CodeHeuristic.isCode($0.source, tuning: .strict)
        }
        #expect(refused.count == 12)
        for sample in refused {
            #expect(sample.source.split(separator: "\n").count == 1, "\(sample.name) is multi-line")
        }
        #expect(falsePositives(.strict).isEmpty)
    }

    @Test func looseAcceptsCommentedSnippets() {
        let source = """
            func greet() {
                print("hi")
            }
            This is the function I was telling you about earlier.
            """
        #expect(!CodeHeuristic.isCode(source, tuning: .balanced))
        #expect(CodeHeuristic.isCode(source, tuning: .loose))
        #expect(CodeHeuristic.verdict(for: source, tuning: .loose).codeLineRatio == 0.75)
    }
}

@Suite("Loose preset")
struct LoosePresetTests {
    static let english: [(name: String, source: String)] = [
        ("a reply to a colleague", """
            Let me know what you think about the new layout.
            Use the staging link if you want to click around first.
            """),
        ("instructions to a friend", """
            Go to the corner and turn left at the bakery.
            When you see the church you have gone too far.
            Print the map if you think you might get lost.
            """),
        ("a considered opinion", """
            If we ship on Friday nobody will be around to watch it.
            Do we really need the deadline to be that tight?
            Let us push it to Monday and sleep properly.
            """),
        ("a recipe method", """
            Make the dough the night before and leave it in the fridge.
            When it has doubled, knock it back and shape it.
            Do not skip the resting time or it will be tough.
            """),
        ("a note about a meeting", """
            Select a room that actually has a working screen.
            Try to keep it under half an hour this time.
            End on the actions so people know what to do.
            """),
        ("a piece of advice", """
            Use your judgement here rather than the checklist.
            Case by case is slower but it is the honest way.
            """)
    ]

    @Test("balanced and strict refuse plain English", arguments: LoosePresetTests.english)
    func theOtherPresetsAreFine(sample: (name: String, source: String)) {
        #expect(!CodeHeuristic.isCode(sample.source, tuning: .balanced), "\(sample.name)")
        #expect(!CodeHeuristic.isCode(sample.source, tuning: .strict), "\(sample.name)")
    }

    /// Characterisation of a known defect: asserts the wrong answer, so fixing the `loose` preset
    /// turns this red.
    @Test("loose calls plain English code — known defect", arguments: LoosePresetTests.english)
    func loosePromotesEnglish(sample: (name: String, source: String)) {
        let verdict = CodeHeuristic.verdict(for: sample.source, tuning: .loose)
        #expect(verdict.isCode, "\(sample.name)")
        #expect(verdict.codeLineRatio == 1.0)
        #expect(verdict.proseLineCount == verdict.scannedLineCount)
    }

    @Test func mostOfTheKeywordTableIsAnEnglishWord() {
        let englishOpeners = ["let", "use", "if", "for", "do", "try", "with", "when", "make",
                              "go", "end", "select", "print", "case", "match", "where",
                              "return", "while", "switch", "break", "continue", "unless",
                              "insert", "update", "delete", "create", "drop", "join", "echo",
                              "from", "include", "require", "using", "static", "final",
                              "override", "yield", "throw", "else", "begin", "then"]
        // Long enough to clear the five-word floor in `isProse`.
        func sentences(_ word: String) -> String {
            let w = word.capitalized
            return "\(w) the report before the meeting starts today.\n"
                + "\(w) another one of them again tomorrow morning."
        }

        let carried = englishOpeners.filter { CodeHeuristic.isCode(sentences($0), tuning: .loose) }
        #expect(carried.count == englishOpeners.count)
        for word in englishOpeners {
            #expect(!CodeHeuristic.isCode(sentences(word), tuning: .balanced), "\(word)")
        }
    }

    @Test func theMarginIsOneLineWide() {
        let prose = """
            The map() function transforms each element of the array.
            It returns a new array and does not mutate the original.
            Use compactMap() when the transform can return nil.
            """
        let verdict = CodeHeuristic.verdict(for: prose, tuning: .loose)
        #expect(!verdict.isCode)
        #expect(abs(verdict.codeLineRatio - 1.0 / 3.0) < 0.001)
        #expect(CodeHeuristic.Tuning.loose.threshold == 0.34)
    }
}

@Suite("Code settings")
struct CodeSettingsCodableTests {
    @Test func aPartialBlobKeepsItsKnownKeys() throws {
        let data = Data(#"{"sensitivity":"strict"}"#.utf8)
        let decoded = try JSONDecoder().decode(CodeSettings.self, from: data)
        #expect(decoded.sensitivity == .strict)
        #expect(decoded.isEnabled == CodeSettings().isEnabled)
    }

    @Test func anUnknownSensitivityFallsBackRatherThanThrowing() throws {
        let data = Data(#"{"isEnabled":false,"sensitivity":"paranoid"}"#.utf8)
        let decoded = try JSONDecoder().decode(CodeSettings.self, from: data)
        #expect(!decoded.isEnabled)
        #expect(decoded.sensitivity == .balanced)
    }

    @Test func itRoundTrips() throws {
        var settings = CodeSettings()
        settings.isEnabled = false
        settings.sensitivity = .loose
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(CodeSettings.self, from: data) == settings)
    }

    @Test @MainActor func preferencesPersistIt() {
        let suite = MemoryDefaults()
        let preferences = Preferences(defaults: suite)
        #expect(preferences.code == CodeSettings())

        preferences.code.sensitivity = .strict
        preferences.code.isEnabled = false
        #expect(Preferences(defaults: suite).code.sensitivity == .strict)
        #expect(Preferences(defaults: suite).code.isEnabled == false)
    }
}

@Suite("Code card settings")
struct CodeCardSettingsTests {
    @Test func theFontScaleIsClampedOnWrite() {
        var shelf = ShelfSettings()
        shelf.codeFontScale = 12
        #expect(shelf.clamped.codeFontScale == ShelfSettings.codeFontScaleRange.upperBound)
        shelf.codeFontScale = 0
        #expect(shelf.clamped.codeFontScale == ShelfSettings.codeFontScaleRange.lowerBound)
    }

    @Test func biggerTextMeansFewerLines() {
        var small = ShelfSettings()
        small.codeFontScale = ShelfSettings.codeFontScaleRange.lowerBound
        var large = ShelfSettings()
        large.codeFontScale = ShelfSettings.codeFontScaleRange.upperBound

        #expect(large.codeFontSize > small.codeFontSize)
        #expect(large.codeLineLimit < small.codeLineLimit)
    }

    @Test func atLeastTwoLinesSurviveAnySetting() {
        for scale in [0.5, 0.72, 1.0] {
            for code in [0.8, 1.0, 1.4] {
                var shelf = ShelfSettings()
                shelf.cardScale = scale
                shelf.codeFontScale = code
                #expect(shelf.codeLineLimit >= 2)
                #expect(shelf.codeFontSize >= 9)
            }
        }
    }

    @Test func everyThemeColorsEveryScope() {
        for theme in ShelfSettings.CodeTheme.allCases {
            let keyword = Token.Syntax.color(for: .keyword, theme: theme)
            #expect(keyword != Token.Syntax.color(for: .comment, theme: theme))
            #expect(Token.Syntax.color(for: .addition, theme: theme) == Token.Palette.success)
            #expect(Token.Syntax.color(for: .deletion, theme: theme) == Token.Palette.error)
        }
        #expect(Token.Syntax.color(for: .keyword, theme: .muted) == Token.Syntax.keyword)
        #expect(Token.Syntax.color(for: .keyword, theme: .vivid) == Token.Syntax.vividKeyword)
        #expect(Token.Syntax.color(for: .keyword, theme: .mono) == Token.Palette.boneWhite)
        #expect(Token.Syntax.color(for: .string, theme: .mono)
            == Token.Syntax.color(for: .number, theme: .mono))
    }

    @Test func defaultsAreUnchanged() {
        let shelf = ShelfSettings()
        #expect(shelf.codeTheme == .muted)
        #expect(shelf.codeFontScale == 1.0)
        #expect(shelf.codeFontSize == 11)
    }

    @Test func aPartialShelfBlobKeepsTheCodeDefaults() throws {
        let data = Data(#"{"cardScale":0.9}"#.utf8)
        let decoded = try JSONDecoder().decode(ShelfSettings.self, from: data)
        #expect(decoded.cardScale == 0.9)
        #expect(decoded.codeTheme == .muted)
        #expect(decoded.codeFontScale == 1.0)
    }
}

@Suite("Code detection settings")
struct CodeDetectionGateTests {
    private func store() throws -> ClipStore { try ClipStore.inMemory() }

    private func refiner(_ sensitivity: CodeSettings.Sensitivity = .balanced) -> CodeDetectRefiner {
        var settings = CodeSettings()
        settings.sensitivity = sensitivity
        return CodeDetectRefiner(tuning: settings.tuning)
    }

    private func drained(
        _ store: ClipStore,
        _ sensitivity: CodeSettings.Sensitivity = .balanced,
        isEnabled: Bool = true
    ) async -> RefinementDrain {
        let drain = RefinementDrain(refiner: refiner(sensitivity), store: store, isEnabled: isEnabled)
        await drain.kick()
        await drain.settle()
        return drain
    }

    @Test func detectionOffLeavesTextAlone() async throws {
        let store = try store()
        try await store.upsert(.text("import Foundation"), source: "test")

        _ = await drained(store, isEnabled: false)

        let record = try #require(await store.records().first)
        #expect(record.kind == .text)
        #expect(!record.isRefined(by: CodeDetectRefiner.stampKey))
    }

    @Test func switchingItOnDrainsWhatItSkipped() async throws {
        let store = try store()
        try await store.upsert(.text("import Foundation"), source: "test")

        let drain = await drained(store, isEnabled: false)
        await drain.update(refiner: refiner(), isEnabled: true)
        await drain.settle()

        #expect(try await store.records().first?.kind == .code)
    }

    @Test func sensitivityReachesTheStore() async throws {
        let store = try store()
        try await store.upsert(.text("git rebase -i main"), source: "test")

        _ = await drained(store, .strict)

        let record = try #require(await store.records().first)
        #expect(record.kind == .text)
        #expect(record.isRefined(by: CodeDetectRefiner.stampKey))
    }

    @Test func recheckingReversesAVerdict() async throws {
        let store = try store()
        try await store.upsert(.text("git rebase -i main"), source: "test")

        let drain = await drained(store)
        #expect(try await store.records().first?.kind == .code)

        await drain.update(refiner: refiner(.strict), isEnabled: true)
        await drain.reset()
        await drain.settle()

        let record = try #require(await store.records().first)
        #expect(record.kind == .text)
        #expect(record.codeLanguage == nil)
        #expect(record.isRefined(by: CodeDetectRefiner.stampKey))
    }

    @Test func recheckingCanAlsoPromote() async throws {
        let store = try store()
        try await store.upsert(.text("git rebase -i main"), source: "test")

        let drain = await drained(store, .strict)
        #expect(try await store.records().first?.kind == .text)

        await drain.update(refiner: refiner(), isEnabled: true)
        await drain.reset()
        await drain.settle()
        #expect(try await store.records().first?.kind == .code)
    }

    @Test func recheckingWithDetectionOffJustClears() async throws {
        let store = try store()
        try await store.upsert(.text("import Foundation"), source: "test")

        let drain = await drained(store)
        #expect(try await store.records().first?.kind == .code)

        await drain.update(refiner: refiner(), isEnabled: false)
        await drain.reset()
        await drain.settle()

        let record = try #require(await store.records().first)
        #expect(record.kind == .text)
        #expect(!record.isRefined(by: CodeDetectRefiner.stampKey))
    }

    @Test func theSweepLeavesOtherKindsAlone() async throws {
        let store = try store()
        try await store.upsert(.link(url: "https://example.com/a/b"), source: "test")
        try await store.upsert(.color(hex: "#FF0000"), source: "test")

        _ = await drained(store).reset()
        #expect(Set(try await store.records().map(\.kind)) == [.link, .color])
    }

    @Test func aResetLeavesAnotherRefinersWorkAlone() async throws {
        let store = try store()
        try await store.upsert(.link(url: "https://example.com/a/b"), source: "test")
        let id = try #require(await store.records().first?.id)
        let preview = LinkPreview(title: "Example", siteName: "Example", summary: nil)
        try await store.apply(
            ClipPatch(id: id, kind: nil, detail: .link(preview)),
            key: LinkUnfurlRefiner.stampKey,
            claimed: [.link]
        )

        await drained(store).reset()

        let record = try #require(await store.records().first)
        #expect(record.linkTitle == "Example")
        #expect(record.isRefined(by: LinkUnfurlRefiner.stampKey))
    }

    @Test func theSweepRejudgesFavoritesToo() async throws {
        let store = try store()
        try await store.upsert(.text("import Foundation"), source: "test")
        let drain = await drained(store)

        let id = try #require(await store.records().first?.id)
        try await store.setFavorite(id, true)
        #expect(try await store.records().first?.kind == .code)

        await drain.update(refiner: refiner(), isEnabled: false)
        await drain.reset()

        let record = try #require(await store.records().first)
        #expect(record.kind == .text)
        #expect(record.isFavorite == true)
        #expect(!record.isRefined(by: CodeDetectRefiner.stampKey))
    }

    @Test func aSweepIsJudgedUnderOnePresetThroughout() async throws {
        let store = try store()
        try await store.setRetentionLimit(500)
        for i in 0..<120 {
            try await store.upsert(.text("git rebase -i branch\(i)"), source: "t")
        }

        let drain = RefinementDrain(refiner: refiner(), store: store, isEnabled: true)
        await drain.kick()
        await drain.update(refiner: refiner(.strict), isEnabled: true)
        await drain.settle()
        #expect(try await store.records().allSatisfy { $0.kind == .code })

        await drain.reset()
        await drain.settle()
        #expect(try await store.records().allSatisfy { $0.kind == .text })
    }
}

@Suite("Code preview samples")
struct CodePreviewSampleTests {
    private func verdicts(_ sensitivity: CodeSettings.Sensitivity) -> [Bool] {
        CodePreview.samples.map {
            CodeHeuristic.isCode($0.source, tuning: sensitivity.tuning)
        }
    }

    @Test func everyStepOfTheSettingMovesASample() {
        #expect(verdicts(.strict) != verdicts(.balanced))
        #expect(verdicts(.balanced) != verdicts(.loose))
    }

    @Test func noPresetAgreesAboutEverySample() {
        for sensitivity in CodeSettings.Sensitivity.allCases {
            let verdicts = verdicts(sensitivity)
            #expect(verdicts.contains(true), "\(sensitivity.label) calls nothing code")
            #expect(verdicts.contains(false), "\(sensitivity.label) calls everything code")
        }
    }

    @Test func theCardSampleIsCodeAtEverySensitivity() {
        for sensitivity in CodeSettings.Sensitivity.allCases {
            #expect(
                CodeHeuristic.isCode(CodePreview.cardSample.source, tuning: sensitivity.tuning),
                "\(sensitivity.label) would draw the preview card as plain text"
            )
        }
    }
}
