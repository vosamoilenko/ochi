import Foundation
import Testing
@testable import Ochi
@testable import OchiCLI

@Suite("OchiPerf: Clipboard & Code", .serialized)
struct ClipboardCodePerfSuite {
    @Test(.enabled(if: PerfConfig.suiteEnabled("clipboard")))
    func clipboardClassificationAndParsingPerf() {
        let snapshots: [PasteboardSnapshot] = [
            PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "Regular sentence copied from Notes about dinner plans."),
            PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "https://developer.apple.com/documentation/swift/array?language=swift"),
            PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "#4F46E5"),
            PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "oklch(62.8% 0.2577 29.23 / 0.85)"),
            PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "background: linear-gradient(90deg, #DF3000 0%, #FF9125 50%, #004373 100%);"),
            PasteboardSnapshot(types: ["public.utf8-plain-text"], plainText: "1 Apple Park Way, Cupertino, CA 95014"),
            PasteboardSnapshot(types: ["org.nspasteboard.ConcealedType", "public.utf8-plain-text"], plainText: "s3cr3t"),
            PasteboardSnapshot(types: ["public.file-url"], fileURLs: [URL(fileURLWithPath: "/tmp/demo.png")]),
        ]

        _ = PerfMeasure.sync(
            id: "clipboard.classify.batch_800",
            suite: "clipboard",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(60, min: 15),
            meta: ["snapshots_per_iter": "800"]
        ) {
            var count = 0
            for _ in 0..<100 {
                for snap in snapshots {
                    if ClipClassifier.classify(snap) != nil { count += 1 }
                }
            }
            PerfMeasure.blackHole(count)
        }

        let colors = [
            "#4F46E5", "#f0a", "rgb(255, 128, 64)", "rgba(12, 34, 56, 0.5)",
            "hsl(210deg, 80%, 55%)", "oklch(0.65 0.21 145 / 80%)",
            "oklab(51.1% 0.0279 -0.2284 / 0.8)", "not a color string at all"
        ]
        _ = PerfMeasure.sync(
            id: "clipboard.color_parser.batch_800",
            suite: "clipboard",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(80, min: 20),
            meta: ["inputs_per_iter": "800"]
        ) {
            var hits = 0
            for _ in 0..<100 {
                for c in colors where ColorParser.hex(from: c) != nil { hits += 1 }
            }
            PerfMeasure.blackHole(hits)
        }

        let urls = [
            "https://github.com/vosamoilenko/ochi/pull/13",
            "www.apple.com/macbook-pro",
            "http://localhost:3000/api/v1/health?check=1",
            "not a url with spaces in it",
            "just-a-word",
        ]
        _ = PerfMeasure.sync(
            id: "clipboard.link_parser.batch_500",
            suite: "clipboard",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(80, min: 20),
            meta: ["inputs_per_iter": "500"]
        ) {
            var hits = 0
            for _ in 0..<100 {
                for u in urls where LinkParser.url(from: u) != nil { hits += 1 }
            }
            PerfMeasure.blackHole(hits)
        }

        let addressInputs = [
            "1 Apple Park Way, Cupertino, CA 95014",
            "350 Fifth Avenue, New York, NY 10118",
            "No address here, just a plain note about meeting at 3pm tomorrow.",
            "func update() { print(42) }",
        ]
        _ = PerfMeasure.sync(
            id: "clipboard.address_parser.batch_40",
            suite: "clipboard",
            warmup: 2,
            iterations: PerfConfig.scale.scaled(20, min: 6),
            meta: ["inputs_per_iter": "40"]
        ) {
            var hits = 0
            for _ in 0..<10 {
                for a in addressInputs where AddressParser.candidate(in: a) != nil { hits += 1 }
            }
            PerfMeasure.blackHole(hits)
        }

        let redactInputs = [
            "OPENAI_API_KEY=sk-proj-abc1234567890defghijklmno",
            "Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abc123",
            "postgresql://admin:Sup3rS3cret!@db.internal:5432/prod",
            "Tr0ub4dor&3!x9Z",
            "Screenshot_2026_12_22.png",
            "searchIndexVectorMatrix2026",
            "Normal clipboard text without any credentials or secrets inside.",
            "-----BEGIN RSA PRIVATE KEY-----\nMIIEpAIBAAKCAQEA0Z3VS5JJcds3xfn\n-----END RSA PRIVATE KEY-----",
        ]
        _ = PerfMeasure.sync(
            id: "clipboard.redaction.batch_800",
            suite: "clipboard",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(40, min: 12),
            meta: ["inputs_per_iter": "800"]
        ) {
            var total = 0
            for _ in 0..<100 {
                for text in redactInputs { total &+= Redaction.mask(text).utf8.count }
            }
            PerfMeasure.blackHole(total)
        }

        let html = PerfFixtures.makeLargeHTML(targetBytes: 120 * 1024)
        let baseURL = URL(string: "https://example.com/posts/perf")!
        _ = PerfMeasure.sync(
            id: "clipboard.opengraph.120kb_html",
            suite: "clipboard",
            warmup: 3,
            iterations: PerfConfig.scale.scaled(40, min: 12),
            bytesPerOp: html.utf8.count,
            meta: ["htmlKB": "\(html.utf8.count / 1024)"]
        ) {
            PerfMeasure.blackHole(OpenGraphParser.card(from: html, baseURL: baseURL))
        }
    }

    @Test(.enabled(if: PerfConfig.suiteEnabled("code")))
    func codeHeuristicAndHighlightPerf() async {
        let snippets = [
            "func greet(name: String) -> String {\n    return \"Hello, \\(name)\"\n}",
            "const handler = async (req: Request): Promise<Response> => {\n  return new Response('ok');\n};",
            "diff --git a/main.swift b/main.swift\n--- a/main.swift\n+++ b/main.swift\n@@ -1,2 +1,2 @@\n-old\n+new",
            "Remember to ask whether the card is answering the question you actually had, or only the easy one.",
            "services:\n  api:\n    image: node:22\n    ports:\n      - 8080:8080",
        ]
        _ = PerfMeasure.sync(
            id: "code.heuristic.batch_500",
            suite: "code",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(50, min: 15),
            meta: ["snippets_per_iter": "500"]
        ) {
            var codeCount = 0
            for _ in 0..<100 {
                for s in snippets where CodeHeuristic.verdict(for: s).isCode { codeCount += 1 }
            }
            PerfMeasure.blackHole(codeCount)
        }

        let smallSwift = PerfFixtures.makeLargeSwiftCode(targetBytes: 2 * 1024)
        let largeSwift = PerfFixtures.makeLargeSwiftCode(targetBytes: 60 * 1024)

        // Cold JSContext + highlight.min.js evaluation (one-shot)
        let freshEngine = HighlightEngine()
        _ = await PerfMeasure.async(
            id: "code.highlight.cold_init",
            suite: "code",
            warmup: 0,
            iterations: 1,
            meta: ["engine": "JavaScriptCore+highlight.js"]
        ) {
            let spans = await freshEngine.spans(smallSwift, language: "swift")
            PerfMeasure.blackHole(spans.count)
        }

        // Known language small (2 KB)
        _ = await PerfMeasure.async(
            id: "code.highlight.known_2kb",
            suite: "code",
            warmup: 3,
            iterations: PerfConfig.scale.scaled(40, min: 12),
            bytesPerOp: smallSwift.utf8.count
        ) {
            let spans = await freshEngine.spans(smallSwift, language: "swift")
            PerfMeasure.blackHole(spans.count)
        }

        // Known language large (60 KB — stresses JSC + spans(fromHighlightedHTML:))
        _ = await PerfMeasure.async(
            id: "code.highlight.known_60kb",
            suite: "code",
            warmup: 1,
            iterations: PerfConfig.scale.scaled(10, min: 4),
            bytesPerOp: largeSwift.utf8.count
        ) {
            let spans = await freshEngine.spans(largeSwift, language: "swift")
            PerfMeasure.blackHole(spans.count)
        }

        // Auto-detect across all 35 languages
        _ = await PerfMeasure.async(
            id: "code.highlight.auto_detect_2kb",
            suite: "code",
            warmup: 1,
            iterations: PerfConfig.scale.scaled(10, min: 4),
            bytesPerOp: smallSwift.utf8.count,
            meta: ["languages": "\(HighlightEngine.detectableLanguages.count)"]
        ) {
            let det = await freshEngine.detect(smallSwift)
            PerfMeasure.blackHole(det?.language ?? "")
        }

        // Isolate Swift HTML -> [CodeSpan] parser (reveals per-tag regex cost)
        let syntheticHTML = String(
            repeating: "<span class=\"hljs-keyword\">func</span> <span class=\"hljs-title function_\">run</span>(<span class=\"hljs-params\">_ x: <span class=\"hljs-type\">Int</span></span>) -&gt; <span class=\"hljs-type\">String</span> { <span class=\"hljs-keyword\">return</span> <span class=\"hljs-string\">&quot;ok&quot;</span> }\n",
            count: 350
        )
        _ = PerfMeasure.sync(
            id: "code.highlight.html_to_spans_80kb",
            suite: "code",
            warmup: 3,
            iterations: PerfConfig.scale.scaled(20, min: 6),
            bytesPerOp: syntheticHTML.utf8.count,
            meta: ["tags": "\(350 * 7)"]
        ) {
            let spans = HighlightEngine.spans(fromHighlightedHTML: syntheticHTML)
            PerfMeasure.blackHole(spans.count)
        }
    }
}
