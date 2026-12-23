import Foundation
import Testing

@testable import Ochi

@Suite("Highlight engine")
struct HighlightEngineTests {
    @Test func detectsCommonLanguages() async {
        let cases: [(String, String)] = [
            ("swift", "func greet(name: String) -> String {\n    return \"hi \\(name)\"\n}"),
            ("python", "def fib(n):\n    if n < 2:\n        return n\n    return fib(n-1)"),
            ("sql", "SELECT id, name FROM users WHERE id > 10 ORDER BY name;"),
            ("css", ".card {\n  display: flex;\n  border-radius: 8px;\n}"),
            ("yaml", "version: 2\njobs:\n  build:\n    docker:\n      - image: swift:6.0")
        ]
        for (expected, source) in cases {
            let detected = await HighlightEngine.shared.detect(source)
            #expect(detected?.language == expected, "\(source.prefix(20)) → \(detected?.language ?? "nil")")
        }
    }

    @Test func shortDiffsDefeatStatisticalDetection() async {
        let diff = "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-let a = 1\n+let a = 2"
        #expect(await HighlightEngine.shared.detect(diff)?.language != "diff")
        #expect(CodeHeuristic.declaredLanguage(diff) == "diff")
    }

    @Test func spansReconstructTheSourceExactly() async {
        let sources = [
            "let x = \"hi\" // note",
            "if (a < b && c > d) { return \"x\"; }",
            "const s = 'it\\'s';\nconst t = `a & b`;",
            "<div class=\"row\">a &amp; b</div>",
            "// nothing to highlight here at all"
        ]
        for source in sources {
            let spans = await HighlightEngine.shared.spans(source, language: nil)
            #expect(spans.map(\.text).joined() == source)
        }
    }

    @Test func scopesAreAssigned() async {
        let spans = await HighlightEngine.shared.spans("let x = \"hi\" // note", language: "swift")
        #expect(spans.contains { $0.scope == .keyword })
        #expect(spans.contains { $0.scope == .string })
        #expect(spans.contains { $0.scope == .comment })
    }

    @Test func fragmentsStillHighlight() async {
        let fragment = "    guard !name.isEmpty else { return }\n    return \"hi\""
        let spans = await HighlightEngine.shared.spans(fragment, language: "swift")
        #expect(spans.map(\.text).joined() == fragment)
        #expect(spans.contains { $0.scope != .plain })
    }

    @Test func anUnknownLanguageFallsBack() async {
        let source = "let x = 1"
        let spans = await HighlightEngine.shared.spans(source, language: "not-a-language")
        #expect(spans.map(\.text).joined() == source)
    }

    @Test func emptyInputIsSafe() async {
        #expect(await HighlightEngine.shared.spans("", language: "swift").map(\.text).joined() == "")
    }

    // MARK: HTML parsing

    @Test func nestedSpansTakeTheInnermostScope() {
        let html = #"<span class="hljs-meta">@<span class="hljs-string">main</span></span> x"#
        let spans = HighlightEngine.spans(fromHighlightedHTML: html)
        #expect(spans.map(\.text).joined() == "@main x")
        #expect(spans.first { $0.text == "main" }?.scope == .string)
    }

    @Test func entitiesAreDecoded() {
        let spans = HighlightEngine.spans(fromHighlightedHTML: "a &amp; b &lt;c&gt; &quot;d&quot; &#x27;e&#39;")
        #expect(spans.map(\.text).joined() == "a & b <c> \"d\" 'e'")
    }

    @Test func unterminatedMarkupIsLiteral() {
        #expect(HighlightEngine.spans(fromHighlightedHTML: "a & b").map(\.text).joined() == "a & b")
        #expect(HighlightEngine.spans(fromHighlightedHTML: "a < b").map(\.text).joined() == "a < b")
    }

    @Test func adjacentRunsOfOneScopeMerge() {
        let html = #"<span class="hljs-keyword">le</span><span class="hljs-keyword">t</span>"#
        let spans = HighlightEngine.spans(fromHighlightedHTML: html)
        #expect(spans == [CodeSpan(text: "let", scope: .keyword)])
    }

    @Test func compoundClassNamesResolve() {
        #expect(CodeScope.named("title") == .entity)
        #expect(CodeScope.named("title.function") == .entity)
        #expect(CodeScope.named("variable.constant") == .property)
        #expect(CodeScope.named("something-nobody-has-heard-of") == .plain)
    }

    @Test func multiByteUTF8AndNumericEntitiesRoundTrip() {
        let html = #"<span class="hljs-comment">// café 日本語 🚀 &amp; &#x1F525; &#65;</span> <span class="hljs-title function_">run</span>"#
        let spans = HighlightEngine.spans(fromHighlightedHTML: html)
        #expect(spans.map(\.text).joined() == "// café 日本語 🚀 & 🔥 A run")
        #expect(spans.first?.scope == .comment)
        #expect(spans.last?.scope == .entity)
    }
}

@Suite("Code detection")
struct CodeDetectionTests {
    private func store() throws -> ClipStore { try ClipStore.inMemory() }

    private func drain(_ store: ClipStore, tuning: CodeHeuristic.Tuning = CodeSettings().tuning) async throws {
        try await refineAll(CodeDetectRefiner(tuning: tuning), in: store)
    }

    private func isPending(_ store: ClipStore) async throws -> Bool {
        try await !store.pending(
            kinds: [.text],
            key: CodeDetectRefiner.stampKey,
            blockedBy: [],
            limit: 64
        ).isEmpty
    }

    @Test func aSnippetIsUpgradedToCode() async throws {
        let store = try store()
        let source = "func greet(name: String) -> String {\n    return \"hi\"\n}"
        try await store.upsert(.text(source), source: "test")

        var records = try await store.records()
        #expect(records.first?.kind == .text)

        try await drain(store)
        records = try await store.records()
        #expect(records.first?.kind == .code)
        #expect(records.first?.codeLanguage == "swift")
        #expect(records.first?.isRefined(by: CodeDetectRefiner.stampKey) == true)
        #expect(records.first?.previewText == source)
    }

    @Test func proseStaysTextButIsStillStamped() async throws {
        let store = try store()
        try await store.upsert(.text("Meet Sarah at three tomorrow near the office."), source: "test")
        try await drain(store)

        let record = try await store.records().first
        #expect(record?.kind == .text)
        #expect(record?.codeLanguage == nil)
        #expect(record?.isRefined(by: CodeDetectRefiner.stampKey) == true)
        #expect(try await !isPending(store))
    }

    @Test func reCopyingAnUpgradedClipDedupes() async throws {
        let store = try store()
        let source = "SELECT id FROM users WHERE id > 10;"
        try await store.upsert(.text(source), source: "test")
        try await drain(store)
        #expect(try await store.records().first?.kind == .code)

        let isNew = try await store.upsert(.text(source), source: "test")
        #expect(!isNew)
        let records = try await store.records()
        #expect(records.count == 1)
        #expect(records.first?.kind == .code)
    }

    @Test func otherKindsAreNeverExamined() async throws {
        let store = try store()
        try await store.upsert(.link(url: "https://example.com/a/b"), source: "test")
        try await store.upsert(.color(hex: "#E0A32E"), source: "test")
        #expect(try await !isPending(store))

        try await drain(store)
        let kinds = Set(try await store.records().map(\.kind))
        #expect(kinds == [.link, .color])
    }

    @Test func detectionIsIdempotent() async throws {
        let store = try store()
        try await store.upsert(.text("import Foundation"), source: "test")
        try await drain(store)
        let first = try await store.records().first

        try await drain(store)
        let second = try await store.records().first
        #expect(first?.refinedAt == second?.refinedAt)
        #expect(second?.kind == .code)
    }

    @Test func aStampedRowLeavesTheWorkList() async throws {
        let store = try store()
        try await store.upsert(.text("Some ordinary sentence about nothing."), source: "test")
        let id = try #require(try await store.records().first?.id)

        try await store.apply(.stamped(id), key: CodeDetectRefiner.stampKey, claimed: [.text])
        #expect(try await !isPending(store))
    }

    @Test func aDetectedLanguageIsWrittenThrough() async throws {
        let store = try store()
        try await store.upsert(.text("some text"), source: "test")
        let id = try #require(try await store.records().first?.id)

        try await store.apply(
            ClipPatch(id: id, kind: .code, detail: .code(language: "yaml")),
            key: CodeDetectRefiner.stampKey,
            claimed: [.text]
        )
        let record = try await store.records().first
        #expect(record?.kind == .code)
        #expect(record?.codeLanguage == "yaml")
    }
}

@Suite("Code badges")
struct CodeBadgeTests {
    private func clip(_ kind: ClipKind, language: String?) -> Clip {
        Clip(
            id: UUID(),
            kind: kind,
            createdAt: Date(),
            isFavorite: false,
            sourceBundleID: "test",
            text: "x",
            codeLanguage: language
        )
    }

    @Test func knownLanguagesGetTheirRealName() {
        #expect(clip(.code, language: "objectivec").codeBadge == "Obj-C")
        #expect(clip(.code, language: "csharp").codeBadge == "C#")
        #expect(clip(.code, language: "bash").codeBadge == "Shell")
    }

    @Test func unknownLanguagesAreUppercased() {
        #expect(clip(.code, language: "prolog").codeBadge == "PROLOG")
    }

    @Test func nonCodeClipsHaveNoBadge() {
        #expect(clip(.text, language: "swift").codeBadge == nil)
        #expect(clip(.code, language: nil).codeBadge == nil)
        #expect(clip(.code, language: "").codeBadge == nil)
    }
}
