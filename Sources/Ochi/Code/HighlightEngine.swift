import Foundation
import JavaScriptCore

/// An actor because `JSContext` is single-threaded and not `Sendable`.
actor HighlightEngine {
    static let shared = HighlightEngine()

    /// Detection is restricted to this list: unrestricted `highlightAuto` mis-detects short input
    /// (Swift as "livescript", JSON as "prolog").
    static let detectableLanguages = [
        "swift", "objectivec", "javascript", "typescript", "python", "ruby", "go", "rust",
        "java", "kotlin", "php", "csharp", "c", "cpp", "sql", "bash", "json", "yaml", "xml",
        "css", "scss", "diff", "dockerfile", "ini", "makefile", "lua", "dart", "graphql",
        "markdown", "perl", "r", "scala", "haskell", "elixir", "powershell"
    ]

    private var context: JSContext?
    private var hljs: JSValue?
    private var didLoad = false
    private var registeredLanguages: [String: Bool] = [:]

    func detect(_ source: String) -> CodeDetection? {
        guard let hljs = engine() else { return nil }
        guard let result = hljs.invokeMethod(
            "highlightAuto",
            withArguments: [Self.split(source).head, Self.detectableLanguages]
        ) else { return nil }
        guard let language = result.objectForKeyedSubscript("language")?.toString(),
              !language.isEmpty, language != "undefined"
        else { return nil }
        let relevance = Int(result.objectForKeyedSubscript("relevance")?.toInt32() ?? 0)
        return CodeDetection(language: language, relevance: relevance)
    }

    func spans(_ source: String, language: String?) -> [CodeSpan] {
        let plain = [CodeSpan(text: source, scope: .plain)]
        guard let hljs = engine() else { return plain }
        let (head, tail) = Self.split(source)
        let highlighted = spans(head, language: language, hljs: hljs)
            ?? [CodeSpan(text: head, scope: .plain)]
        return tail.isEmpty ? highlighted : highlighted + [CodeSpan(text: tail, scope: .plain)]
    }

    static let highlightLimit = 64 * 1024

    static func split(_ source: String) -> (head: String, tail: String) {
        guard source.utf8.count > highlightLimit else { return (source, "") }
        var end = source.utf8.index(source.utf8.startIndex, offsetBy: highlightLimit)
        // Back onto a scalar boundary: a byte offset can land inside a multi-byte character.
        while end > source.startIndex, end.samePosition(in: source.unicodeScalars) == nil {
            end = source.utf8.index(before: end)
        }
        if let newline = source[..<end].lastIndex(of: "\n") {
            end = source.index(after: newline)
        }
        return (String(source[..<end]), String(source[end...]))
    }

    private func spans(_ source: String, language: String?, hljs: JSValue) -> [CodeSpan]? {

        let result: JSValue?
        if let language, !language.isEmpty, isRegistered(language, in: hljs) {
            // `ignoreIllegals: true`: the strict parse throws on fragments such as an unclosed brace.
            result = hljs.invokeMethod(
                "highlight",
                withArguments: [source, ["language": language, "ignoreIllegals": true]]
            )
        } else {
            result = hljs.invokeMethod(
                "highlightAuto",
                withArguments: [source, Self.detectableLanguages]
            )
        }

        guard let html = result?.objectForKeyedSubscript("value")?.toString(), !html.isEmpty
        else { return nil }
        let parsed = Self.spans(fromHighlightedHTML: html)
        return parsed.isEmpty ? nil : parsed
    }

    // MARK: - Engine

    private func engine() -> JSValue? {
        if didLoad { return hljs }
        didLoad = true

        guard let url = Bundle.module.url(forResource: "highlight.min", withExtension: "js"),
              let script = try? String(contentsOf: url, encoding: .utf8)
        else {
            NSLog("HighlightEngine: highlight.min.js is missing from the bundle")
            return nil
        }

        let context = JSContext()
        context?.exceptionHandler = { _, exception in
            NSLog("HighlightEngine: JS exception — \(exception?.toString() ?? "unknown")")
        }
        context?.evaluateScript(script)
        guard let loaded = context?.objectForKeyedSubscript("hljs"), !loaded.isUndefined else {
            NSLog("HighlightEngine: highlight.js loaded but exported no `hljs`")
            return nil
        }
        self.context = context
        self.hljs = loaded
        return loaded
    }

    /// `hljs.highlight` throws on an unknown grammar rather than falling back.
    private func isRegistered(_ language: String, in hljs: JSValue) -> Bool {
        if let cached = registeredLanguages[language] { return cached }
        guard let result = hljs.invokeMethod("getLanguage", withArguments: [language]) else {
            registeredLanguages[language] = false
            return false
        }
        let ok = !result.isUndefined && !result.isNull
        registeredLanguages[language] = ok
        return ok
    }

    // MARK: - HTML → spans

    static func spans(fromHighlightedHTML html: String) -> [CodeSpan] {
        var spans: [CodeSpan] = []
        spans.reserveCapacity(min(2048, max(8, html.utf8.count / 24)))
        var stack: [CodeScope] = []
        stack.reserveCapacity(8)
        var buffer = ""
        buffer.reserveCapacity(128)
        var index = html.startIndex
        var runStart = index

        func appendSlice(_ from: String.Index, to: String.Index) {
            guard from < to else { return }
            buffer.append(contentsOf: html[from..<to])
        }

        func flush() {
            guard !buffer.isEmpty else { return }
            let scope = stack.last ?? .plain
            if !spans.isEmpty, spans[spans.count - 1].scope == scope {
                spans[spans.count - 1].text.append(buffer)
            } else {
                spans.append(CodeSpan(text: buffer, scope: scope))
            }
            buffer.removeAll(keepingCapacity: true)
        }

        while index < html.endIndex {
            let character = html[index]
            if character == "<" {
                appendSlice(runStart, to: index)
                guard let close = html[index...].firstIndex(of: ">") else {
                    buffer.append(contentsOf: html[index...])
                    index = html.endIndex
                    runStart = html.endIndex
                    break
                }
                let tag = html[html.index(after: index)..<close]
                flush()
                if tag.first == "/" {
                    if !stack.isEmpty { stack.removeLast() }
                } else {
                    stack.append(scope(fromTag: tag))
                }
                index = html.index(after: close)
                runStart = index
            } else if character == "&" {
                appendSlice(runStart, to: index)
                if let (decoded, next) = entity(in: html, from: index) {
                    buffer.append(decoded)
                    index = next
                } else {
                    buffer.append(character)
                    index = html.index(after: index)
                }
                runStart = index
            } else {
                index = html.index(after: index)
            }
        }
        appendSlice(runStart, to: index)
        flush()
        return spans
    }

    private static func scope(fromTag tag: Substring) -> CodeScope {
        guard let classStart = tag.range(of: "class=\"") else { return .plain }
        let rest = tag[classStart.upperBound...]
        guard let closeQuote = rest.firstIndex(of: "\"") else { return .plain }
        let classes = rest[..<closeQuote]
        var cursor = classes.startIndex
        while cursor < classes.endIndex {
            while cursor < classes.endIndex, classes[cursor] == " " {
                cursor = classes.index(after: cursor)
            }
            let wordStart = cursor
            while cursor < classes.endIndex, classes[cursor] != " " {
                cursor = classes.index(after: cursor)
            }
            let name = classes[wordStart..<cursor]
            if name.hasPrefix("hljs-") {
                let scope = CodeScope.named(String(name.dropFirst(5)))
                if scope != .plain { return scope }
            }
        }
        return .plain
    }

    private static func entity(in html: String, from start: String.Index) -> (Character, String.Index)? {
        let horizon = html.index(start, offsetBy: 12, limitedBy: html.endIndex) ?? html.endIndex
        guard let semicolon = html[start..<horizon].firstIndex(of: ";") else { return nil }
        let name = String(html[html.index(after: start)..<semicolon])
        let next = html.index(after: semicolon)

        switch name {
        case "amp": return ("&", next)
        case "lt": return ("<", next)
        case "gt": return (">", next)
        case "quot": return ("\"", next)
        case "apos": return ("'", next)
        case "nbsp": return (" ", next)
        default: break
        }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let value = digits.hasPrefix("x") || digits.hasPrefix("X")
            ? UInt32(digits.dropFirst(), radix: 16)
            : UInt32(digits)
        guard let value, let scalar = Unicode.Scalar(value) else { return nil }
        return (Character(scalar), next)
    }
}
