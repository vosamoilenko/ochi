import Foundation

/// Not `hljs.highlightAuto` relevance: it ranks languages against each other and does not separate code from prose;
/// one line of English scored above a four-line Python function.
enum CodeHeuristic {
    static let maxLength = 20_000
    private static let maxScannedLines = 50

    struct Tuning: Equatable, Sendable {
        var densityThreshold: Double = 0.5
        var vetoProse = true
        var allowSingleLine = true

        static let balanced = Tuning()
        static let strict = Tuning(densityThreshold: 0.7, vetoProse: true, allowSingleLine: false)
        static let loose = Tuning(densityThreshold: 0.34, vetoProse: false, allowSingleLine: true)

        /// Clamped on read too: a stored 0 or 1 would make the gate meaningless.
        static let densityRange: ClosedRange<Double> = 0.2...0.9

        var threshold: Double {
            min(max(densityThreshold, Self.densityRange.lowerBound), Self.densityRange.upperBound)
        }
    }

    struct Verdict: Equatable, Sendable {
        var isCode: Bool
        var codeLineRatio: Double
        var proseLineCount: Int
        var scannedLineCount: Int
    }

    static func isCode(_ source: String, tuning: Tuning = .balanced) -> Bool {
        verdict(for: source, tuning: tuning).isCode
    }

    static func verdict(for source: String, tuning: Tuning = .balanced) -> Verdict {
        let empty = Verdict(isCode: false, codeLineRatio: 0, proseLineCount: 0, scannedLineCount: 0)
        // UTF-8 byte count is an upper bound on Character count; reject massive strings in O(1) first.
        guard source.utf8.count <= maxLength * 4, source.count <= maxLength else { return empty }

        var copy = source
        return copy.withUTF8 { buf in
            let n = buf.count
            guard n > 0 else { return empty }

            var lineCount = 0
            var contentCount = 0
            var proseCount = 0
            var structuralCount = 0
            var firstLineStrong = false
            var firstNonEmptyChecked = false

            var pos = 0
            while pos <= n && lineCount < maxScannedLines {
                let rawStart = pos
                var rawEnd = pos
                while rawEnd < n, buf[rawEnd] != 0x0A { rawEnd &+= 1 }
                pos = rawEnd &+ 1
                lineCount &+= 1

                // Trim ASCII/Unicode leading & trailing horizontal whitespace.
                var s = rawStart
                var e = rawEnd
                while s < e, isTrimWS(buf[s]) { s &+= 1 }
                while e > s, isTrimWS(buf[e &- 1]) { e &-= 1 }
                guard s < e else { continue }

                if !firstNonEmptyChecked {
                    firstNonEmptyChecked = true
                    if isDeclarativeUTF8(buf, s, e) {
                        // Count remaining non-empty lines up to maxScannedLines for exact scannedLineCount parity.
                        var total = 1
                        while pos <= n && lineCount < maxScannedLines {
                            var re = pos
                            while re < n, buf[re] != 0x0A { re &+= 1 }
                            var ls = pos; var le = re
                            while ls < le, isTrimWS(buf[ls]) { ls &+= 1 }
                            while le > ls, isTrimWS(buf[le &- 1]) { le &-= 1 }
                            if ls < le { total &+= 1 }
                            pos = re &+ 1
                            lineCount &+= 1
                        }
                        return Verdict(isCode: true, codeLineRatio: 1, proseLineCount: 0, scannedLineCount: total)
                    }
                    firstLineStrong = strongSignalUTF8(buf, s, e)
                    if firstLineStrong || weakSignalUTF8(buf, s, e) { structuralCount &+= 1 }
                    if isProseUTF8(buf, s, e) { proseCount &+= 1 }
                    contentCount = 1
                    continue
                }

                contentCount &+= 1
                if isProseUTF8(buf, s, e) { proseCount &+= 1 }
                if strongSignalUTF8(buf, s, e) || weakSignalUTF8(buf, s, e) { structuralCount &+= 1 }
            }

            guard contentCount > 0 else { return empty }
            let ratio = Double(structuralCount) / Double(contentCount)
            let isCode: Bool
            if tuning.vetoProse, proseCount > 0 {
                isCode = false
            } else if contentCount == 1 {
                isCode = tuning.allowSingleLine && firstLineStrong
            } else {
                isCode = ratio > tuning.threshold
            }
            return Verdict(
                isCode: isCode,
                codeLineRatio: ratio,
                proseLineCount: proseCount,
                scannedLineCount: contentCount
            )
        }
    }

    @inline(__always)
    private static func isTrimWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0D
    }

    @inline(__always)
    private static func eqPrefix(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ lit: StaticString) -> Bool {
        let len = lit.utf8CodeUnitCount
        guard e - s >= len else { return false }
        return lit.withUTF8Buffer { l in
            for i in 0..<len where buf[s &+ i] != l[i] { return false }
            return true
        }
    }

    private static func isDeclarativeUTF8(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> Bool {
        let b = buf[s]
        switch b {
        case 0x23: return eqPrefix(buf, s, e, "#!")
        case 0x3C: return eqPrefix(buf, s, e, "<?xml") || eqPrefix(buf, s, e, "<!DOCTYPE")
        case 0x2D: return eqPrefix(buf, s, e, "--- a/")
        case 0x64: return eqPrefix(buf, s, e, "diff --git")
        case 0x40: return eqPrefix(buf, s, e, "@@ ")
        default: return false
        }
    }

    /// Single-pass UTF-8 prose check: ends in `.`, `?`, or `!`, has >= 5 space-separated words, and zero code punctuation.
    private static func isProseUTF8(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> Bool {
        let last = buf[e &- 1]
        guard last == 0x2E || last == 0x3F || last == 0x21 else { return false }
        var words = 0
        var inWord = false
        var i = s
        while i < e {
            let b = buf[i]
            if b < 128 && codePunctMask[Int(b)] != 0 { return false }
            if b == 0x20 {
                inWord = false
            } else if !inWord {
                inWord = true
                words &+= 1
            }
            i &+= 1
        }
        return words >= 5
    }

    /// Lookup table for `{}[]<>=+*/\|&^~;$@`_` (128 entries).
    private static let codePunctMask: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 128)
        for ch in "{}[]<>=+*/\\|&^~;$@`_".utf8 { t[Int(ch)] = 1 }
        return t
    }()

    /// Lookup table for `(){}[]:;,` used to trim the leading token in `startsWith`.
    private static let tokenTrimMask: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 128)
        for ch in "(){}[]:;,".utf8 { t[Int(ch)] = 1 }
        return t
    }()

    /// Single-pass UTF-8 strong signal: braces, 2-char operators, trailing `;`, command keyword, or call/subscript.
    private static func strongSignalUTF8(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> Bool {
        if buf[e &- 1] == 0x3B { return true } // trailing ';'
        var hasParenOrBracket = false
        var i = s
        while i < e {
            let b = buf[i]
            switch b {
            case 0x7B, 0x7D, 0x5B, 0x5D: // { } [ ]
                return true
            case 0x28: // '('
                hasParenOrBracket = true
            case 0x2D: // -> -=
                if i + 1 < e && (buf[i + 1] == 0x3E || buf[i + 1] == 0x3D) { return true }
            case 0x3D: // => ==
                if i + 1 < e && (buf[i + 1] == 0x3E || buf[i + 1] == 0x3D) { return true }
            case 0x3A: // ::
                if i + 1 < e && buf[i + 1] == 0x3A { return true }
            case 0x21: // !=
                if i + 1 < e && buf[i + 1] == 0x3D { return true }
            case 0x3E: // >=
                if i + 1 < e && buf[i + 1] == 0x3D { return true }
            case 0x3C: // <= </
                if i + 1 < e && (buf[i + 1] == 0x3D || buf[i + 1] == 0x2F) { return true }
            case 0x26: // &&
                if i + 1 < e && buf[i + 1] == 0x26 { return true }
            case 0x7C: // || |>
                if i + 1 < e && (buf[i + 1] == 0x7C || buf[i + 1] == 0x3E) { return true }
            case 0x2B: // +=
                if i + 1 < e && buf[i + 1] == 0x3D { return true }
            case 0x2A: // *= **
                if i + 1 < e && (buf[i + 1] == 0x3D || buf[i + 1] == 0x2A) { return true }
            case 0x2F: // /= />
                if i + 1 < e && (buf[i + 1] == 0x3D || buf[i + 1] == 0x3E) { return true }
            case 0x3F: // ?. ??
                if i + 1 < e && (buf[i + 1] == 0x2E || buf[i + 1] == 0x3F) { return true }
            default:
                break
            }
            i &+= 1
        }
        if startsWithUTF8(commandKeywords, buf, s, e) { return true }
        if hasParenOrBracket && hasCallOrSubscriptUTF8(buf, s, e) { return true }
        return false
    }

    /// Matches `[A-Za-z_$][\w.$]*[(\[][^)\]]+[)\]]` with matched length > 3 (pure UTF-8, zero regex).
    private static func hasCallOrSubscriptUTF8(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> Bool {
        var i = s
        while i < e {
            let b = buf[i]
            if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F || b == 0x24 {
                let start = i
                i &+= 1
                while i < e {
                    let c = buf[i]
                    if (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
                        || (c >= 0x30 && c <= 0x39) || c == 0x5F || c == 0x2E || c == 0x24
                    {
                        i &+= 1
                    } else { break }
                }
                if i < e && (buf[i] == 0x28 || buf[i] == 0x5B) {
                    var j = i &+ 1
                    while j < e && buf[j] != 0x29 && buf[j] != 0x5D { j &+= 1 }
                    if j < e && j > i &+ 1 && (j &+ 1 - start) > 3 {
                        return true
                    }
                }
            } else {
                i &+= 1
            }
        }
        return false
    }

    private static func weakSignalUTF8(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> Bool {
        if startsWithUTF8(keywords, buf, s, e) { return true }

        // YAML key: `^-?\s*(?:["']?[a-z_][\w.\-]*["']?)\s*:`
        var p = s
        if p < e && buf[p] == 0x2D {
            p &+= 1
            while p < e, (buf[p] == 0x20 || buf[p] == 0x09) { p &+= 1 }
        }
        if p < e && (buf[p] == 0x22 || buf[p] == 0x27) { p &+= 1 }
        if p < e && ((buf[p] >= 0x61 && buf[p] <= 0x7A) || buf[p] == 0x5F) {
            var k = p &+ 1
            while k < e {
                let c = buf[k]
                if (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
                    || (c >= 0x30 && c <= 0x39) || c == 0x5F || c == 0x2E || c == 0x2D
                {
                    k &+= 1
                } else { break }
            }
            if k < e && (buf[k] == 0x22 || buf[k] == 0x27) { k &+= 1 }
            while k < e, (buf[k] == 0x20 || buf[k] == 0x09) { k &+= 1 }
            if k < e && buf[k] == 0x3A { return true }
        }

        // Assignment: `^(?:[a-z_][\w.]*|[A-Z][A-Z0-9_]*)\s*=\s*\S`
        let b0 = buf[s]
        if (b0 >= 0x61 && b0 <= 0x7A) || b0 == 0x5F {
            var k = s &+ 1
            while k < e {
                let c = buf[k]
                if (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
                    || (c >= 0x30 && c <= 0x39) || c == 0x5F || c == 0x2E
                { k &+= 1 } else { break }
            }
            while k < e, (buf[k] == 0x20 || buf[k] == 0x09) { k &+= 1 }
            if k < e && buf[k] == 0x3D {
                k &+= 1
                while k < e, (buf[k] == 0x20 || buf[k] == 0x09) { k &+= 1 }
                if k < e { return true }
            }
        } else if b0 >= 0x41 && b0 <= 0x5A {
            var k = s &+ 1
            while k < e {
                let c = buf[k]
                if (c >= 0x41 && c <= 0x5A) || (c >= 0x30 && c <= 0x39) || c == 0x5F { k &+= 1 } else { break }
            }
            let identLen = k - s
            var after = k
            while after < e, (buf[after] == 0x20 || buf[after] == 0x09) { after &+= 1 }
            if after < e && buf[after] == 0x3D {
                after &+= 1
                while after < e, (buf[after] == 0x20 || buf[after] == 0x09) { after &+= 1 }
                if after < e { return true }
            }
            // Directive: `^[A-Z][A-Z0-9_]+\s+\S`
            if identLen >= 2 && after > k && after < e { return true }
        }

        // Closing delimiter line `})];,` of length <= 3
        if e - s <= 3 {
            var allDelims = true
            for j in s..<e {
                let c = buf[j]
                if c != 0x7D && c != 0x29 && c != 0x5D && c != 0x3B && c != 0x2C {
                    allDelims = false
                    break
                }
            }
            if allDelims { return true }
        }

        // Comments: // /* */ --
        if e - s >= 2 {
            let b1 = buf[s &+ 1]
            if (b0 == 0x2F && (b1 == 0x2F || b1 == 0x2A))
                || (b0 == 0x2A && b1 == 0x2F)
                || (b0 == 0x2D && b1 == 0x2D)
            {
                return true
            }
        }
        return false
    }

    private static func startsWithUTF8(
        _ set: Set<String>,
        _ buf: UnsafeBufferPointer<UInt8>,
        _ s: Int,
        _ e: Int
    ) -> Bool {
        var end = s
        while end < e, buf[end] != 0x20 { end &+= 1 }
        var ws = s
        var we = end
        while ws < we, buf[ws] < 128 && tokenTrimMask[Int(buf[ws])] != 0 { ws &+= 1 }
        while we > ws, buf[we &- 1] < 128 && tokenTrimMask[Int(buf[we &- 1])] != 0 { we &-= 1 }
        let len = we - ws
        guard len >= 2 && len <= 12 else { return false }
        var lower = [UInt8]()
        lower.reserveCapacity(len)
        for j in ws..<we {
            let c = buf[j]
            lower.append((c >= 65 && c <= 90) ? (c &+ 32) : c)
        }
        return set.contains(String(decoding: lower, as: UTF8.self))
    }

    // MARK: - Self-declared languages

    /// A short unified diff comes back from `highlightAuto` as `bash`, so self-announcing formats are matched here.
    static func declaredLanguage(_ source: String) -> String? {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).prefix(4)
        guard let first = lines.first.map({ $0.trimmingCharacters(in: .whitespaces) }) else {
            return nil
        }

        if first.hasPrefix("diff --git") || first.hasPrefix("--- a/") || first.hasPrefix("Index: ") {
            return "diff"
        }
        if first.hasPrefix("---"), lines.dropFirst().first?.hasPrefix("+++") == true {
            return "diff"
        }
        if first.hasPrefix("@@ "), first.contains(" @@") { return "diff" }

        if first.hasPrefix("#!") {
            let words = first.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "/" })
            for word in words.reversed() where word != "env" {
                let name = word.drop(while: { !$0.isLetter }).prefix { $0.isLetter }
                if let language = shebangLanguages[String(name).lowercased()] { return language }
            }
        }
        if first.hasPrefix("<?xml") || first.lowercased().hasPrefix("<!doctype html") { return "xml" }
        return nil
    }

    private static let shebangLanguages: [String: String] = [
        "bash": "bash", "sh": "bash", "zsh": "bash", "fish": "bash", "ksh": "bash",
        "python": "python", "ruby": "ruby", "perl": "perl", "node": "javascript",
        "swift": "swift", "php": "php", "lua": "lua", "r": "r", "osascript": "javascript"
    ]

    // MARK: - Line classification

    private static func isDeclarative(_ line: String) -> Bool {
        line.hasPrefix("#!")
            || line.hasPrefix("<?xml")
            || line.hasPrefix("<!DOCTYPE")
            || line.hasPrefix("--- a/")
            || line.hasPrefix("diff --git")
            || line.hasPrefix("@@ ")
    }

    /// The word floor rejects `};` and `return nil.`; the punctuation ban rejects code ending in a full stop. Both are load-bearing.
    private static func isProse(_ line: String) -> Bool {
        guard let last = line.last, ".?!".contains(last) else { return false }
        guard line.split(separator: " ").count >= 5 else { return false }
        return !line.contains(where: codePunctuation.contains)
    }

    /// `.` `,` `'` `-` and `:` are absent on purpose: they are common in English and would fire the prose veto on nothing.
    private static let codePunctuation = Set("{}[]<>=+*/\\|&^~;$@`_")

    private static func hasSignal(_ line: String) -> Bool {
        strongSignal(line) || weakSignal(line)
    }

    nonisolated(unsafe) private static let callOrSubscriptRegex = #/[A-Za-z_$][\w.$]*[(\[][^)\]]+[)\]]/#
    nonisolated(unsafe) private static let yamlKeyRegex = #/^-?\s*(?:["']?[a-z_][\w.\-]*["']?)\s*:/#
    nonisolated(unsafe) private static let assignmentRegex = #/^(?:[a-z_][\w.]*|[A-Z][A-Z0-9_]*)\s*=\s*\S/#
    nonisolated(unsafe) private static let directiveRegex = #/^[A-Z][A-Z0-9_]+\s+\S/#

    /// No general keyword match: `for`, `if`, `return`, `from` and `select` also open English sentences.
    private static func strongSignal(_ line: String) -> Bool {
        if line.contains(where: braces.contains) { return true }
        if operators.contains(where: line.contains) { return true }
        if line.hasSuffix(";") { return true }
        if startsWith(commandKeywords, line) { return true }
        // `map()` alone is how people write about functions in English; require something inside the brackets.
        if (line.contains("(") || line.contains("[")),
           let match = line.firstMatch(of: callOrSubscriptRegex),
           line.distance(from: match.range.lowerBound, to: match.range.upperBound) > 3 { return true }
        return false
    }

    private static func weakSignal(_ line: String) -> Bool {
        if startsWith(keywords, line) { return true }
        // The key must start lowercase, `_` or a quote: capitalised labels (`Flour: 500g`) are a list, not config.
        // The bare-key form keeps YAML headers like `jobs:` scoring.
        if line.contains(":"), line.firstMatch(of: yamlKeyRegex) != nil {
            return true
        }
        // Same casing rule: `Width = 144` is a note, `database_url=...` is config.
        if line.contains("="), line.firstMatch(of: assignmentRegex) != nil {
            return true
        }
        if let first = line.first, first.isUppercase, line.firstMatch(of: directiveRegex) != nil { return true }
        if line.count <= 3, line.allSatisfy({ "})];,".contains($0) }) { return true }
        // `#` (Markdown heading, hashtag) and a bare `*` (Markdown bullet) are excluded on purpose.
        if line.hasPrefix("//") || line.hasPrefix("/*") || line.hasPrefix("*/")
            || line.hasPrefix("--") { return true }
        return false
    }

    private static let braces = Set("{}[]")

    /// A bare `=` is excluded: it occurs in prose notes.
    private static let operators = [
        "->", "=>", "::", "==", "!=", ">=", "<=", "&&", "||", "+=", "-=", "*=", "/=",
        "?.", "??", "</", "/>", "**", "|>"
    ]

    private static let commandKeywords: Set<String> = [
        "func", "function", "fn", "def", "class", "struct", "enum", "protocol", "interface",
        "extension", "impl", "trait", "namespace", "import", "export", "const", "var",
        "async", "await", "throws", "guard", "defer", "elif", "println", "printf",
        "git", "npm", "yarn", "pnpm", "bun", "cargo", "docker", "kubectl", "brew", "pip",
        "sudo", "chmod", "chown", "mkdir", "curl", "wget", "grep", "sed", "awk", "ssh",
        "#include", "#define", "#import", "@property", "@objc", "@main"
    ]

    private static let keywords: Set<String> = commandKeywords.union([
        "module", "package", "from", "include", "require", "use", "using",
        "let", "val", "static", "public", "private", "internal", "protected",
        "final", "override", "return", "yield", "throw",
        "if", "else", "for", "while", "switch", "case", "do", "try", "catch",
        "break", "continue", "with", "match", "when", "unless",
        "select", "insert", "update", "delete", "create", "alter", "drop", "where", "join",
        "echo", "print", "cd", "ls", "rm", "cp", "mv", "make", "swift", "go", "cat", "touch",
        "end", "fi", "done", "esac", "then", "elsif", "endif", "begin"
    ])

    private static func startsWith(_ set: Set<String>, _ line: String) -> Bool {
        guard let first = line.split(separator: " ").first else { return false }
        let word = first.trimmingCharacters(in: CharacterSet(charactersIn: "(){}[]:;,")).lowercased()
        return set.contains(word)
    }
}
