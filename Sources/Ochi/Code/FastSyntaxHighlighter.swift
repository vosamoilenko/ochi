import Foundation

/// Zero-JSC native Swift UTF-8 syntax highlighter and fast language detector for common developer
/// languages. Runs 100x–500x faster than JavaScriptCore + highlight.js and avoids spinning up a
/// ~16 MB JSC heap for routine code clips. Falls back to `HighlightEngine`'s JSC engine for
/// uncommon grammars or ambiguous auto-detection.
enum FastSyntaxHighlighter {
    private struct LangSpec {
        let keywords: Set<String>
        let types: Set<String>
        let lineComment: UInt8 // 0 = none, 0x2F = "//", 0x23 = "#", 0x2D = "--"
        let blockComment: Bool // /* ... */
        let backtickString: Bool
        let singleQuoteString: Bool
        let hashMeta: Bool // #include / #define / #if
        let atMeta: Bool // @MainActor / @decorator
        let caseInsensitiveKeywords: Bool
    }

    static func supports(_ language: String) -> Bool {
        specs[language] != nil || language == "json" || language == "yaml" || language == "diff"
            || language == "xml" || language == "html" || language == "css" || language == "scss"
    }

    // MARK: - Fast Detection

    /// Fast scored lexical detector for common languages. Returns `nil` when confidence is low so
    /// the caller can fall back to highlight.js. Intentionally does not return `"diff"` so short
    /// unified diffs keep relying on `CodeHeuristic.declaredLanguage` (matching highlightAuto).
    static func detect(_ source: String) -> CodeDetection? {
        var copy = source
        return copy.withUTF8 { buf in
            let n = min(buf.count, 8192)
            guard n >= 8 else { return nil }

            // JSON check: starts with `{` or `[` after whitespace and contains `"key":`
            var p = 0
            while p < n, isWS(buf[p]) { p &+= 1 }
            if p < n, (buf[p] == 0x7B || buf[p] == 0x5B) { // { or [
                if containsASCII(buf, limit: n, "\":") {
                    // Reject Swift/JS/CSS blocks that happen to contain ":"
                    if !containsASCII(buf, limit: n, "func ")
                        && !containsASCII(buf, limit: n, "function ")
                        && !containsASCII(buf, limit: n, ";")
                    {
                        return CodeDetection(language: "json", relevance: 8)
                    }
                }
            }

            // XML / HTML
            if p + 4 < n, buf[p] == 0x3C { // '<'
                if hasPrefixCI(buf, at: p, limit: n, "<?xml")
                    || hasPrefixCI(buf, at: p, limit: n, "<!doctype")
                    || hasPrefixCI(buf, at: p, limit: n, "<html")
                    || hasPrefixCI(buf, at: p, limit: n, "<div")
                    || hasPrefixCI(buf, at: p, limit: n, "<svg")
                {
                    return CodeDetection(language: "xml", relevance: 8)
                }
            }

            var swift = 0, python = 0, sql = 0, css = 0, yaml = 0
            var js = 0, ts = 0, rust = 0, go = 0, bash = 0, cpp = 0, java = 0

            // Strong multi-char syntax tokens
            if containsASCII(buf, limit: n, "->") { swift += 2; rust += 2; cpp += 1 }
            if containsASCII(buf, limit: n, "=>") { js += 2; ts += 2; rust += 1 }
            if containsASCII(buf, limit: n, "::") { rust += 3; cpp += 2 }
            if containsASCII(buf, limit: n, "```") { return nil }
            if containsASCII(buf, limit: n, "#include") { cpp += 6 }
            if containsASCII(buf, limit: n, "@MainActor") || containsASCII(buf, limit: n, "@Observable")
                || containsASCII(buf, limit: n, "@State") || containsASCII(buf, limit: n, "@Test")
            { swift += 5 }
            if containsASCII(buf, limit: n, "std::") || containsASCII(buf, limit: n, "nullptr") { cpp += 5 }
            if containsASCII(buf, limit: n, "fn ") && containsASCII(buf, limit: n, "let mut") { rust += 6 }
            if containsASCII(buf, limit: n, "package main") || containsASCII(buf, limit: n, "fmt.") { go += 6 }
            if containsASCII(buf, limit: n, ":=") { go += 3 }
            if containsASCII(buf, limit: n, "console.log") || containsASCII(buf, limit: n, "document.") { js += 4 }
            if containsASCII(buf, limit: n, "#!/bin/") || containsASCII(buf, limit: n, "#!/usr/bin/env bash")
                || containsASCII(buf, limit: n, "#!/usr/bin/env sh")
            { bash += 7 }

            // Line-start & keyword scan
            var i = 0
            var lineStart = true
            var yamlLines = 0
            var cssProps = 0
            var braceCount = 0
            var semiCount = 0
            while i < n {
                let b = buf[i]
                if b == 0x0A {
                    lineStart = true
                    i &+= 1
                    continue
                }
                if b == 0x7B || b == 0x7D { braceCount &+= 1 }
                else if b == 0x3B { semiCount &+= 1 }

                if lineStart {
                    var lp = i
                    var indent = 0
                    while lp < n, (buf[lp] == 0x20 || buf[lp] == 0x09) {
                        indent &+= 1
                        lp &+= 1
                    }
                    if lp < n {
                        // YAML: `key:` or `- key: val`
                        if buf[lp] == 0x2D && lp + 1 < n && buf[lp + 1] == 0x20 { // "- "
                            if indent >= 2 { yamlLines &+= 1 }
                        } else if isIdentStart(buf[lp]) {
                            var ke = lp &+ 1
                            while ke < n, (isIdentCont(buf[ke]) || buf[ke] == 0x2D) { ke &+= 1 }
                            if ke < n && buf[ke] == 0x3A { // ':'
                                let after = ke &+ 1
                                if after == n || buf[after] == 0x0A || buf[after] == 0x0D {
                                    yamlLines &+= 2
                                } else if buf[after] == 0x20 {
                                    if braceCount > 0 { cssProps &+= 1 }
                                    else { yamlLines &+= 1 }
                                }
                            }
                        } else if buf[lp] == 0x2E && lp + 1 < n && isIdentStart(buf[lp + 1]) { // .selector
                            if containsASCII(buf, limit: n, "{") { css += 3 }
                        }
                    }
                    lineStart = false
                }

                if isIdentStart(b) {
                    let start = i
                    i &+= 1
                    while i < n, isIdentCont(buf[i]) { i &+= 1 }
                    let len = i - start
                    if len >= 2 && len <= 14 {
                        scoreWord(
                            buf: buf, start: start, len: len,
                            swift: &swift, python: &python, sql: &sql, css: &css,
                            js: &js, ts: &ts, rust: &rust, go: &go, bash: &bash,
                            cpp: &cpp, java: &java
                        )
                    }
                    continue
                }
                i &+= 1
            }

            if braceCount == 0 && semiCount == 0 && yamlLines >= 3 { yaml += yamlLines * 2 }
            if braceCount >= 2 && cssProps >= 2 { css += cssProps * 2 + 2 }
            if ts > 0 && js > 0 { ts += js }

            let candidates: [(String, Int)] = [
                ("swift", swift), ("python", python), ("sql", sql), ("css", css), ("yaml", yaml),
                ("typescript", ts), ("javascript", js), ("rust", rust), ("go", go),
                ("bash", bash), ("cpp", cpp), ("java", java)
            ]
            var bestLang = ""
            var bestScore = 0
            var secondScore = 0
            for (lang, score) in candidates {
                if score > bestScore {
                    secondScore = bestScore
                    bestScore = score
                    bestLang = lang
                } else if score > secondScore {
                    secondScore = score
                }
            }
            guard bestScore >= 4, bestScore > secondScore else { return nil }
            return CodeDetection(language: bestLang, relevance: bestScore)
        }
    }

    // MARK: - Highlighting

    static func spans(_ source: String, language: String) -> [CodeSpan]? {
        if source.isEmpty { return [CodeSpan(text: "", scope: .plain)] }
        switch language {
        case "json": return highlightJSON(source)
        case "yaml": return highlightYAML(source)
        case "diff": return highlightDiff(source)
        case "xml", "html": return highlightXML(source)
        case "css", "scss": return highlightCSS(source)
        default:
            guard let spec = specs[language] else { return nil }
            return highlightGeneric(source, spec: spec)
        }
    }

    // MARK: - Generic C/Swift/Python/Rust/Go/JS/SQL/Bash Tokenizer

    private static func highlightGeneric(_ source: String, spec: LangSpec) -> [CodeSpan] {
        var copy = source
        return copy.withUTF8 { buf in
            let n = buf.count
            var spans: [CodeSpan] = []
            spans.reserveCapacity(min(4096, max(16, n / 12)))

            @inline(__always)
            func emit(_ start: Int, _ end: Int, _ scope: CodeScope) {
                guard start < end else { return }
                let text = String(decoding: buf[start..<end], as: UTF8.self)
                if !spans.isEmpty, spans[spans.count - 1].scope == scope {
                    spans[spans.count - 1].text.append(text)
                } else {
                    spans.append(CodeSpan(text: text, scope: scope))
                }
            }

            var i = 0
            var plainStart = 0

            while i < n {
                let b = buf[i]

                // Line comment
                if spec.lineComment == 0x2F && b == 0x2F && i + 1 < n && buf[i + 1] == 0x2F {
                    emit(plainStart, i, .plain)
                    let start = i
                    i &+= 2
                    while i < n, buf[i] != 0x0A { i &+= 1 }
                    emit(start, i, .comment)
                    plainStart = i
                    continue
                }
                if spec.lineComment == 0x23 && b == 0x23 {
                    emit(plainStart, i, .plain)
                    let start = i
                    i &+= 1
                    while i < n, buf[i] != 0x0A { i &+= 1 }
                    emit(start, i, .comment)
                    plainStart = i
                    continue
                }
                if spec.lineComment == 0x2D && b == 0x2D && i + 1 < n && buf[i + 1] == 0x2D {
                    emit(plainStart, i, .plain)
                    let start = i
                    i &+= 2
                    while i < n, buf[i] != 0x0A { i &+= 1 }
                    emit(start, i, .comment)
                    plainStart = i
                    continue
                }

                // Block comment /* ... */
                if spec.blockComment && b == 0x2F && i + 1 < n && buf[i + 1] == 0x2A {
                    emit(plainStart, i, .plain)
                    let start = i
                    i &+= 2
                    while i + 1 < n, !(buf[i] == 0x2A && buf[i + 1] == 0x2F) { i &+= 1 }
                    i = (i + 1 < n) ? (i &+ 2) : n
                    emit(start, i, .comment)
                    plainStart = i
                    continue
                }

                // Strings: "...", '...', `...`
                if b == 0x22
                    || (spec.singleQuoteString && b == 0x27)
                    || (spec.backtickString && b == 0x60)
                {
                    emit(plainStart, i, .plain)
                    let start = i
                    let quote = b
                    let isTriple = (quote == 0x22 || quote == 0x27)
                        && i + 2 < n && buf[i + 1] == quote && buf[i + 2] == quote
                    if isTriple {
                        i &+= 3
                        while i + 2 < n {
                            if buf[i] == 0x5C { i &+= 2; continue }
                            if buf[i] == quote && buf[i + 1] == quote && buf[i + 2] == quote {
                                i &+= 3
                                break
                            }
                            i &+= 1
                        }
                        if i + 2 >= n && !(i >= 3 && buf[i - 1] == quote && buf[i - 2] == quote && buf[i - 3] == quote) {
                            i = n
                        }
                    } else {
                        i &+= 1
                        while i < n {
                            let c = buf[i]
                            if c == 0x5C { // '\'
                                i = min(n, i &+ 2)
                                continue
                            }
                            if c == quote {
                                i &+= 1
                                break
                            }
                            if c == 0x0A && quote != 0x60 { break }
                            i &+= 1
                        }
                    }
                    emit(start, i, .string)
                    plainStart = i
                    continue
                }

                // Preprocessor / attribute meta (#include, @MainActor)
                if (spec.hashMeta && b == 0x23) || (spec.atMeta && b == 0x40) {
                    if i + 1 < n, isIdentStart(buf[i + 1]) {
                        emit(plainStart, i, .plain)
                        let start = i
                        i &+= 2
                        while i < n, isIdentCont(buf[i]) { i &+= 1 }
                        emit(start, i, .meta)
                        plainStart = i
                        continue
                    }
                }

                // Numbers
                if b >= 0x30 && b <= 0x39 {
                    let prevIsIdent = i > 0 && isIdentCont(buf[i - 1])
                    if !prevIsIdent {
                        emit(plainStart, i, .plain)
                        let start = i
                        i &+= 1
                        while i < n {
                            let c = buf[i]
                            if (c >= 0x30 && c <= 0x39)
                                || (c >= 0x61 && c <= 0x66) || (c >= 0x41 && c <= 0x46)
                                || c == 0x78 || c == 0x58 || c == 0x6F || c == 0x4F
                                || c == 0x62 || c == 0x42 || c == 0x5F || c == 0x2E
                            {
                                i &+= 1
                            } else {
                                break
                            }
                        }
                        emit(start, i, .number)
                        plainStart = i
                        continue
                    }
                }

                // Identifiers / keywords / types
                if isIdentStart(b) {
                    let start = i
                    i &+= 1
                    while i < n, isIdentCont(buf[i]) { i &+= 1 }
                    let word = String(decoding: buf[start..<i], as: UTF8.self)
                    let lookup = spec.caseInsensitiveKeywords ? word.lowercased() : word
                    let scope: CodeScope
                    if spec.keywords.contains(lookup) {
                        scope = .keyword
                    } else if spec.types.contains(word)
                        || (b >= 0x41 && b <= 0x5A && (i - start) >= 2 && hasLowercase(buf, start: start + 1, end: i))
                    {
                        scope = .entity
                    } else if i < n && buf[i] == 0x28 { // function call `foo(`
                        scope = .entity
                    } else if start > 0 && buf[start - 1] == 0x2E { // `.property`
                        scope = .property
                    } else {
                        continue
                    }
                    emit(plainStart, start, .plain)
                    emit(start, i, scope)
                    plainStart = i
                    continue
                }

                i &+= 1
            }

            emit(plainStart, n, .plain)
            return spans
        }
    }

    // MARK: - JSON / YAML / Diff / XML / CSS Specialized Tokenizers

    private static func highlightJSON(_ source: String) -> [CodeSpan] {
        var copy = source
        return copy.withUTF8 { buf in
            let n = buf.count
            var spans: [CodeSpan] = []
            spans.reserveCapacity(min(2048, max(16, n / 16)))

            @inline(__always)
            func emit(_ start: Int, _ end: Int, _ scope: CodeScope) {
                guard start < end else { return }
                let text = String(decoding: buf[start..<end], as: UTF8.self)
                if !spans.isEmpty, spans[spans.count - 1].scope == scope {
                    spans[spans.count - 1].text.append(text)
                } else {
                    spans.append(CodeSpan(text: text, scope: scope))
                }
            }

            var i = 0
            var plainStart = 0
            while i < n {
                let b = buf[i]
                if b == 0x22 { // '"'
                    emit(plainStart, i, .plain)
                    let start = i
                    i &+= 1
                    while i < n {
                        if buf[i] == 0x5C { i = min(n, i &+ 2); continue }
                        if buf[i] == 0x22 { i &+= 1; break }
                        i &+= 1
                    }
                    var look = i
                    while look < n, isWS(buf[look]) { look &+= 1 }
                    let isKey = look < n && buf[look] == 0x3A
                    emit(start, i, isKey ? .property : .string)
                    plainStart = i
                } else if (b >= 0x30 && b <= 0x39) || (b == 0x2D && i + 1 < n && buf[i + 1] >= 0x30 && buf[i + 1] <= 0x39) {
                    emit(plainStart, i, .plain)
                    let start = i
                    i &+= 1
                    while i < n {
                        let c = buf[i]
                        if (c >= 0x30 && c <= 0x39) || c == 0x2E || c == 0x65 || c == 0x45 || c == 0x2B || c == 0x2D {
                            i &+= 1
                        } else { break }
                    }
                    emit(start, i, .number)
                    plainStart = i
                } else if b == 0x74 || b == 0x66 || b == 0x6E { // true / false / null
                    let start = i
                    while i < n, buf[i] >= 0x61 && buf[i] <= 0x7A { i &+= 1 }
                    let len = i - start
                    if (len == 4 && (eqASCII(buf, start, "true") || eqASCII(buf, start, "null")))
                        || (len == 5 && eqASCII(buf, start, "false"))
                    {
                        emit(plainStart, start, .plain)
                        emit(start, i, .keyword)
                        plainStart = i
                    }
                } else {
                    i &+= 1
                }
            }
            emit(plainStart, n, .plain)
            return spans
        }
    }

    private static func highlightYAML(_ source: String) -> [CodeSpan] {
        var copy = source
        return copy.withUTF8 { buf in
            let n = buf.count
            var spans: [CodeSpan] = []
            spans.reserveCapacity(min(2048, max(16, n / 16)))

            @inline(__always)
            func emit(_ start: Int, _ end: Int, _ scope: CodeScope) {
                guard start < end else { return }
                let text = String(decoding: buf[start..<end], as: UTF8.self)
                if !spans.isEmpty, spans[spans.count - 1].scope == scope {
                    spans[spans.count - 1].text.append(text)
                } else {
                    spans.append(CodeSpan(text: text, scope: scope))
                }
            }

            var i = 0
            while i < n {
                let lineStart = i
                var lineEnd = i
                while lineEnd < n, buf[lineEnd] != 0x0A { lineEnd &+= 1 }
                let nextLine = lineEnd < n ? lineEnd &+ 1 : n

                var p = lineStart
                while p < lineEnd, (buf[p] == 0x20 || buf[p] == 0x09) { p &+= 1 }
                if p < lineEnd && buf[p] == 0x23 {
                    emit(lineStart, p, .plain)
                    emit(p, nextLine, .comment)
                    i = nextLine
                    continue
                }
                if p + 1 < lineEnd && buf[p] == 0x2D && buf[p + 1] == 0x20 {
                    p &+= 2
                }
                // Check for key:
                var colon = p
                while colon < lineEnd, buf[colon] != 0x3A && buf[colon] != 0x23 { colon &+= 1 }
                if colon < lineEnd && buf[colon] == 0x3A && colon > p
                    && (colon + 1 == lineEnd || buf[colon + 1] == 0x20)
                {
                    emit(lineStart, p, .plain)
                    emit(p, colon, .property)
                    let valStart = colon &+ 1
                    emit(colon, valStart, .plain)
                    var vp = valStart
                    while vp < lineEnd, buf[vp] == 0x20 { vp &+= 1 }
                    emit(valStart, vp, .plain)
                    if vp < lineEnd {
                        if buf[vp] == 0x23 {
                            emit(vp, lineEnd, .comment)
                        } else if buf[vp] >= 0x30 && buf[vp] <= 0x39 {
                            emit(vp, lineEnd, .number)
                        } else {
                            emit(vp, lineEnd, .string)
                        }
                    }
                    emit(lineEnd, nextLine, .plain)
                } else {
                    emit(lineStart, nextLine, .plain)
                }
                i = nextLine
            }
            return spans
        }
    }

    private static func highlightDiff(_ source: String) -> [CodeSpan] {
        var copy = source
        return copy.withUTF8 { buf in
            let n = buf.count
            var spans: [CodeSpan] = []
            var i = 0
            while i < n {
                let start = i
                while i < n, buf[i] != 0x0A { i &+= 1 }
                if i < n { i &+= 1 }
                let b = buf[start]
                let scope: CodeScope
                if b == 0x2B && !(start + 2 < i && buf[start + 1] == 0x2B && buf[start + 2] == 0x2B) {
                    scope = .addition
                } else if b == 0x2D && !(start + 2 < i && buf[start + 1] == 0x2D && buf[start + 2] == 0x2D) {
                    scope = .deletion
                } else if b == 0x40 && start + 1 < i && buf[start + 1] == 0x40 {
                    scope = .meta
                } else {
                    scope = .plain
                }
                let text = String(decoding: buf[start..<i], as: UTF8.self)
                if !spans.isEmpty, spans[spans.count - 1].scope == scope {
                    spans[spans.count - 1].text.append(text)
                } else {
                    spans.append(CodeSpan(text: text, scope: scope))
                }
            }
            return spans
        }
    }

    private static func highlightXML(_ source: String) -> [CodeSpan] {
        var copy = source
        return copy.withUTF8 { buf in
            let n = buf.count
            var spans: [CodeSpan] = []
            spans.reserveCapacity(min(2048, max(16, n / 16)))

            @inline(__always)
            func emit(_ start: Int, _ end: Int, _ scope: CodeScope) {
                guard start < end else { return }
                let text = String(decoding: buf[start..<end], as: UTF8.self)
                if !spans.isEmpty, spans[spans.count - 1].scope == scope {
                    spans[spans.count - 1].text.append(text)
                } else {
                    spans.append(CodeSpan(text: text, scope: scope))
                }
            }

            var i = 0
            var plainStart = 0
            while i < n {
                if buf[i] == 0x3C { // '<'
                    emit(plainStart, i, .plain)
                    if i + 3 < n && buf[i + 1] == 0x21 && buf[i + 2] == 0x2D && buf[i + 3] == 0x2D {
                        let start = i
                        i &+= 4
                        while i + 2 < n, !(buf[i] == 0x2D && buf[i + 1] == 0x2D && buf[i + 2] == 0x3E) { i &+= 1 }
                        i = (i + 2 < n) ? (i &+ 3) : n
                        emit(start, i, .comment)
                        plainStart = i
                        continue
                    }
                    let tagOpen = i
                    i &+= 1
                    if i < n && (buf[i] == 0x2F || buf[i] == 0x21 || buf[i] == 0x3F) { i &+= 1 }
                    emit(tagOpen, i, .plain)
                    let nameStart = i
                    while i < n, (isIdentCont(buf[i]) || buf[i] == 0x2D || buf[i] == 0x3A) { i &+= 1 }
                    emit(nameStart, i, .entity)
                    while i < n, buf[i] != 0x3E {
                        if buf[i] == 0x22 || buf[i] == 0x27 {
                            let q = buf[i]
                            let sStart = i
                            i &+= 1
                            while i < n, buf[i] != q { i &+= 1 }
                            if i < n { i &+= 1 }
                            emit(sStart, i, .string)
                        } else if isIdentStart(buf[i]) {
                            let aStart = i
                            while i < n, (isIdentCont(buf[i]) || buf[i] == 0x2D || buf[i] == 0x3A) { i &+= 1 }
                            emit(aStart, i, .property)
                        } else {
                            let pStart = i
                            i &+= 1
                            emit(pStart, i, .plain)
                        }
                    }
                    if i < n {
                        emit(i, i &+ 1, .plain)
                        i &+= 1
                    }
                    plainStart = i
                } else {
                    i &+= 1
                }
            }
            emit(plainStart, n, .plain)
            return spans
        }
    }

    private static func highlightCSS(_ source: String) -> [CodeSpan] {
        var copy = source
        return copy.withUTF8 { buf in
            let n = buf.count
            var spans: [CodeSpan] = []
            spans.reserveCapacity(min(2048, max(16, n / 16)))

            @inline(__always)
            func emit(_ start: Int, _ end: Int, _ scope: CodeScope) {
                guard start < end else { return }
                let text = String(decoding: buf[start..<end], as: UTF8.self)
                if !spans.isEmpty, spans[spans.count - 1].scope == scope {
                    spans[spans.count - 1].text.append(text)
                } else {
                    spans.append(CodeSpan(text: text, scope: scope))
                }
            }

            var i = 0
            var plainStart = 0
            var inBlock = false
            while i < n {
                let b = buf[i]
                if b == 0x2F && i + 1 < n && buf[i + 1] == 0x2A {
                    emit(plainStart, i, .plain)
                    let start = i
                    i &+= 2
                    while i + 1 < n, !(buf[i] == 0x2A && buf[i + 1] == 0x2F) { i &+= 1 }
                    i = (i + 1 < n) ? (i &+ 2) : n
                    emit(start, i, .comment)
                    plainStart = i
                } else if b == 0x7B {
                    inBlock = true; i &+= 1
                } else if b == 0x7D {
                    inBlock = false; i &+= 1
                } else if b == 0x22 || b == 0x27 {
                    emit(plainStart, i, .plain)
                    let q = b; let start = i; i &+= 1
                    while i < n, buf[i] != q { i &+= 1 }
                    if i < n { i &+= 1 }
                    emit(start, i, .string)
                    plainStart = i
                } else if b >= 0x30 && b <= 0x39 {
                    emit(plainStart, i, .plain)
                    let start = i
                    while i < n, (buf[i] >= 0x30 && buf[i] <= 0x39) || buf[i] == 0x2E || buf[i] == 0x25 || (buf[i] >= 0x61 && buf[i] <= 0x7A) {
                        i &+= 1
                    }
                    emit(start, i, .number)
                    plainStart = i
                } else if !inBlock && (b == 0x2E || b == 0x23) && i + 1 < n && isIdentStart(buf[i + 1]) {
                    emit(plainStart, i, .plain)
                    let start = i; i &+= 1
                    while i < n, (isIdentCont(buf[i]) || buf[i] == 0x2D) { i &+= 1 }
                    emit(start, i, .entity)
                    plainStart = i
                } else if inBlock && isIdentStart(b) {
                    let start = i
                    while i < n, (isIdentCont(buf[i]) || buf[i] == 0x2D) { i &+= 1 }
                    var look = i
                    while look < n, buf[look] == 0x20 { look &+= 1 }
                    if look < n && buf[look] == 0x3A {
                        emit(plainStart, start, .plain)
                        emit(start, i, .property)
                        plainStart = i
                    }
                } else {
                    i &+= 1
                }
            }
            emit(plainStart, n, .plain)
            return spans
        }
    }

    // MARK: - Helpers & Keyword Tables

    @inline(__always)
    private static func isWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
    }

    @inline(__always)
    private static func isIdentStart(_ b: UInt8) -> Bool {
        (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A) || b == 0x5F || b == 0x24
    }

    @inline(__always)
    private static func isIdentCont(_ b: UInt8) -> Bool {
        isIdentStart(b) || (b >= 0x30 && b <= 0x39)
    }

    @inline(__always)
    private static func hasLowercase(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Bool {
        var i = start
        while i < end {
            if buf[i] >= 0x61 && buf[i] <= 0x7A { return true }
            i &+= 1
        }
        return false
    }

    @inline(__always)
    private static func eqASCII(_ buf: UnsafeBufferPointer<UInt8>, _ start: Int, _ lit: StaticString) -> Bool {
        let len = lit.utf8CodeUnitCount
        guard start + len <= buf.count else { return false }
        return lit.withUTF8Buffer { l in
            for i in 0..<len where buf[start &+ i] != l[i] { return false }
            return true
        }
    }

    private static func containsASCII(_ buf: UnsafeBufferPointer<UInt8>, limit: Int, _ lit: StaticString) -> Bool {
        let len = lit.utf8CodeUnitCount
        guard len > 0, limit >= len else { return false }
        return lit.withUTF8Buffer { l in
            let first = l[0]
            let end = limit - len
            var i = 0
            while i <= end {
                if buf[i] == first {
                    var j = 1
                    while j < len, buf[i &+ j] == l[j] { j &+= 1 }
                    if j == len { return true }
                }
                i &+= 1
            }
            return false
        }
    }

    private static func hasPrefixCI(_ buf: UnsafeBufferPointer<UInt8>, at start: Int, limit: Int, _ lit: StaticString) -> Bool {
        let len = lit.utf8CodeUnitCount
        guard start + len <= limit else { return false }
        return lit.withUTF8Buffer { l in
            for i in 0..<len {
                let b = buf[start &+ i]
                let f = (b >= 65 && b <= 90) ? (b &+ 32) : b
                if f != l[i] { return false }
            }
            return true
        }
    }

    private static func scoreWord(
        buf: UnsafeBufferPointer<UInt8>, start: Int, len: Int,
        swift: inout Int, python: inout Int, sql: inout Int, css: inout Int,
        js: inout Int, ts: inout Int, rust: inout Int, go: inout Int, bash: inout Int,
        cpp: inout Int, java: inout Int
    ) {
        @inline(__always)
        func eq(_ lit: StaticString) -> Bool {
            lit.utf8CodeUnitCount == len && eqASCII(buf, start, lit)
        }
        @inline(__always)
        func eqCI(_ lit: StaticString) -> Bool {
            lit.utf8CodeUnitCount == len && hasPrefixCI(buf, at: start, limit: buf.count, lit)
        }

        switch buf[start] {
        case 0x61: // a
            if eq("actor") || eq("associatedtype") { swift += 4 }
            else if eq("async") || eq("await") { swift += 1; js += 1; python += 1; rust += 1 }
        case 0x62: // b
            if eq("border") || eq("background") { css += 1 }
        case 0x63: // c
            if eq("const") { js += 2; ts += 1; rust += 1; cpp += 1 }
            else if eq("class") { swift += 1; python += 1; java += 2; js += 1 }
            else if eq("crate") { rust += 4 }
        case 0x64: // d
            if eq("def") { python += 5 }
            else if eq("defer") { swift += 3; go += 3 }
            else if eq("display") { css += 2 }
        case 0x65: // e
            if eq("elif") { python += 5 }
            else if eq("extension") { swift += 4 }
            else if eq("export") { js += 2; ts += 2; bash += 1 }
            else if eq("echo") { bash += 3 }
            else if eq("enum") { swift += 2; rust += 2; ts += 1 }
        case 0x66: // f
            if eq("func") { swift += 4; go += 3 }
            else if eq("function") { js += 4 }
            else if eq("fn") { rust += 5 }
            else if eq("fi") { bash += 3 }
            else if eq("fileprivate") { swift += 5 }
            else if eqCI("from") { sql += 3; python += 1 }
        case 0x67: // g
            if eq("guard") { swift += 5 }
            else if eq("go") { go += 2 }
        case 0x69: // i
            if eq("import") { swift += 1; python += 1; js += 1; go += 1; java += 1 }
            else if eq("impl") { rust += 5 }
            else if eq("interface") { ts += 4; go += 2; java += 2 }
            else if eq("isinstance") { python += 4 }
            else if eqCI("insert") { sql += 3 }
        case 0x6C: // l
            if eq("let") { swift += 2; rust += 2; js += 1 }
        case 0x6D: // m
            if eq("mut") || eq("match") { rust += 3 }
            else if eq("mutating") { swift += 4 }
        case 0x6E: // n
            if eq("nil") { swift += 3; go += 2 }
            else if eq("None") { python += 3 }
            else if eq("namespace") { cpp += 4 }
        case 0x6F: // o
            if eqCI("order") { sql += 2 }
        case 0x70: // p
            if eq("protocol") { swift += 5 }
            else if eq("pub") { rust += 4 }
            else if eq("package") { go += 3; java += 2 }
            else if eq("private") { swift += 1; java += 2; ts += 1 }
            else if eq("public") { swift += 1; java += 2 }
            else if eq("print") { python += 2; swift += 1 }
        case 0x72: // r
            if eq("return") { swift += 1; python += 1; js += 1; go += 1; rust += 1 }
            else if eq("readonly") { ts += 3 }
        case 0x73: // s
            if eq("struct") { swift += 2; rust += 2; go += 2; cpp += 2 }
            else if eq("self") { swift += 1; python += 2; rust += 2 }
            else if eqCI("select") { sql += 5 }
            else if eq("String") { swift += 2; rust += 1; java += 2 }
        case 0x74: // t
            if eq("throws") || eq("typealias") { swift += 5 }
            else if eq("trait") { rust += 4 }
            else if eq("typeof") { js += 2; ts += 2 }
        case 0x75: // u
            if eq("unwrap") { rust += 3 }
            else if eqCI("update") { sql += 2 }
        case 0x76: // v
            if eq("var") { swift += 2; js += 1; go += 1 }
            else if eq("void") { java += 2; cpp += 2 }
        case 0x77: // w
            if eqCI("where") { sql += 4; swift += 1 }
        case 0x53: // S
            if eq("SELECT") { sql += 6 }
            else if eq("String") { swift += 2; rust += 1; java += 2 }
            else if eq("System") { java += 3 }
        case 0x46: // F
            if eq("FROM") { sql += 5 }
        case 0x57: // W
            if eq("WHERE") { sql += 5 }
        case 0x4F: // O
            if eq("ORDER") { sql += 3 }
        case 0x49: // I
            if eq("INSERT") || eq("INNER") { sql += 4 }
            else if eq("Int") { swift += 2 }
        case 0x4A: // J
            if eq("JOIN") { sql += 4 }
        case 0x4E: // N
            if eq("None") { python += 4 }
        case 0x54: // T
            if eq("True") { python += 3 }
        case 0x46 + 0x00: break
        default: break
        }
    }

    private static let specs: [String: LangSpec] = {
        let swift = LangSpec(
            keywords: [
                "actor", "as", "associatedtype", "async", "await", "borrowing", "break", "case", "catch",
                "class", "consuming", "continue", "default", "defer", "deinit", "do", "else", "enum",
                "extension", "fallthrough", "false", "fileprivate", "final", "for", "func", "get", "guard",
                "if", "import", "in", "indirect", "infix", "init", "inout", "internal", "is", "isolated",
                "lazy", "let", "mutating", "nil", "nonisolated", "nonmutating", "open", "operator",
                "optional", "override", "package", "postfix", "prefix", "private", "protocol", "public",
                "repeat", "required", "rethrows", "return", "self", "Self", "set", "some", "static",
                "struct", "subscript", "super", "switch", "throw", "throws", "true", "try", "typealias",
                "unowned", "var", "weak", "where", "while", "any"
            ],
            types: [
                "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
                "Float", "Float16", "Double", "Bool", "String", "Substring", "Character", "Data", "Date",
                "URL", "UUID", "Array", "Dictionary", "Set", "Optional", "Result", "Error", "Void",
                "Any", "AnyObject", "Never", "Sendable", "Equatable", "Hashable", "Codable", "CGFloat",
                "CGRect", "CGSize", "CGPoint", "Task", "Duration"
            ],
            lineComment: 0x2F, blockComment: true, backtickString: false, singleQuoteString: false,
            hashMeta: true, atMeta: true, caseInsensitiveKeywords: false
        )
        let js = LangSpec(
            keywords: [
                "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger",
                "default", "delete", "do", "else", "enum", "export", "extends", "false", "finally", "for",
                "from", "function", "get", "if", "implements", "import", "in", "instanceof", "interface",
                "let", "module", "namespace", "new", "null", "of", "package", "private", "protected",
                "public", "readonly", "return", "set", "static", "super", "switch", "this", "throw",
                "true", "try", "type", "typeof", "undefined", "var", "void", "while", "with", "yield"
            ],
            types: [
                "Array", "Boolean", "Date", "Error", "Function", "JSON", "Map", "Math", "Number",
                "Object", "Promise", "RegExp", "Set", "String", "Symbol", "Record", "Partial",
                "Required", "Pick", "Omit", "Readonly", "Uint8Array", "Buffer", "string", "number", "boolean"
            ],
            lineComment: 0x2F, blockComment: true, backtickString: true, singleQuoteString: true,
            hashMeta: false, atMeta: true, caseInsensitiveKeywords: false
        )
        let python = LangSpec(
            keywords: [
                "False", "None", "True", "and", "as", "assert", "async", "await", "break", "case", "class",
                "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
                "if", "import", "in", "is", "lambda", "match", "nonlocal", "not", "or", "pass", "raise",
                "return", "try", "while", "with", "yield", "self", "cls"
            ],
            types: [
                "int", "float", "str", "bool", "bytes", "list", "dict", "set", "tuple", "object",
                "Exception", "ValueError", "TypeError", "KeyError", "Optional", "List", "Dict", "Any"
            ],
            lineComment: 0x23, blockComment: false, backtickString: false, singleQuoteString: true,
            hashMeta: false, atMeta: true, caseInsensitiveKeywords: false
        )
        let rust = LangSpec(
            keywords: [
                "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum",
                "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move",
                "mut", "pub", "ref", "return", "self", "Self", "static", "struct", "super", "trait",
                "true", "type", "unsafe", "use", "where", "while"
            ],
            types: [
                "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64", "u128", "usize",
                "f32", "f64", "bool", "char", "str", "String", "Vec", "Option", "Result", "Box", "Rc",
                "Arc", "HashMap", "HashSet", "Path", "PathBuf", "Some", "None", "Ok", "Err"
            ],
            lineComment: 0x2F, blockComment: true, backtickString: false, singleQuoteString: false,
            hashMeta: true, atMeta: false, caseInsensitiveKeywords: false
        )
        let go = LangSpec(
            keywords: [
                "break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough",
                "false", "for", "func", "go", "goto", "if", "import", "interface", "iota", "map", "nil",
                "package", "range", "return", "select", "struct", "switch", "true", "type", "var"
            ],
            types: [
                "bool", "byte", "complex64", "complex128", "error", "float32", "float64", "int", "int8",
                "int16", "int32", "int64", "rune", "string", "uint", "uint8", "uint16", "uint32", "uint64",
                "uintptr", "any"
            ],
            lineComment: 0x2F, blockComment: true, backtickString: true, singleQuoteString: true,
            hashMeta: false, atMeta: false, caseInsensitiveKeywords: false
        )
        let cLike = LangSpec(
            keywords: [
                "auto", "bool", "break", "case", "catch", "char", "class", "const", "constexpr", "continue",
                "default", "delete", "do", "double", "else", "enum", "explicit", "export", "extern",
                "false", "final", "float", "for", "friend", "goto", "if", "inline", "int", "interface",
                "long", "mutable", "namespace", "new", "noexcept", "null", "nullptr", "operator",
                "override", "package", "private", "protected", "public", "register", "return", "short",
                "signed", "sizeof", "static", "struct", "super", "switch", "template", "this", "throw",
                "throws", "true", "try", "typedef", "typename", "union", "unsigned", "using", "virtual",
                "void", "volatile", "while", "var", "val", "fun", "object", "sealed", "data", "when"
            ],
            types: [
                "size_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t", "int32_t", "int64_t",
                "String", "Integer", "Boolean", "List", "Map", "Set", "Object", "NSString", "NSArray",
                "NSDictionary", "NSObject", "id", "BOOL", "CGFloat", "vector", "string"
            ],
            lineComment: 0x2F, blockComment: true, backtickString: false, singleQuoteString: true,
            hashMeta: true, atMeta: true, caseInsensitiveKeywords: false
        )
        let sql = LangSpec(
            keywords: [
                "add", "all", "alter", "and", "as", "asc", "between", "by", "case", "cast", "check",
                "column", "commit", "constraint", "create", "cross", "default", "delete", "desc",
                "distinct", "drop", "else", "end", "exists", "false", "foreign", "from", "full", "group",
                "having", "if", "in", "index", "inner", "insert", "into", "is", "join", "key", "left",
                "like", "limit", "not", "null", "offset", "on", "or", "order", "outer", "primary",
                "references", "replace", "returning", "right", "rollback", "select", "set", "table",
                "then", "transaction", "trigger", "true", "union", "unique", "update", "values", "view",
                "virtual", "when", "where", "with"
            ],
            types: ["integer", "text", "real", "blob", "varchar", "boolean", "timestamp", "bigint", "uuid", "jsonb"],
            lineComment: 0x2D, blockComment: true, backtickString: true, singleQuoteString: true,
            hashMeta: false, atMeta: false, caseInsensitiveKeywords: true
        )
        let bash = LangSpec(
            keywords: [
                "case", "do", "done", "elif", "else", "esac", "export", "fi", "for", "function", "if",
                "in", "local", "readonly", "return", "select", "set", "shift", "source", "then", "trap",
                "unset", "until", "while", "echo", "printf", "cd", "pwd", "exit", "true", "false"
            ],
            types: [],
            lineComment: 0x23, blockComment: false, backtickString: true, singleQuoteString: true,
            hashMeta: false, atMeta: false, caseInsensitiveKeywords: false
        )
        let ruby = LangSpec(
            keywords: [
                "BEGIN", "END", "alias", "and", "begin", "break", "case", "class", "def", "defined?",
                "do", "else", "elsif", "end", "ensure", "false", "for", "if", "in", "module", "next",
                "nil", "not", "or", "redo", "rescue", "retry", "return", "self", "super", "then", "true",
                "undef", "unless", "until", "when", "while", "yield", "require", "attr_reader", "attr_accessor"
            ],
            types: ["String", "Integer", "Array", "Hash", "Symbol", "Object"],
            lineComment: 0x23, blockComment: false, backtickString: true, singleQuoteString: true,
            hashMeta: false, atMeta: false, caseInsensitiveKeywords: false
        )
        return [
            "swift": swift,
            "javascript": js,
            "typescript": js,
            "python": python,
            "rust": rust,
            "go": go,
            "c": cLike,
            "cpp": cLike,
            "objectivec": cLike,
            "java": cLike,
            "kotlin": cLike,
            "csharp": cLike,
            "php": cLike,
            "sql": sql,
            "bash": bash,
            "ruby": ruby
        ]
    }()
}
