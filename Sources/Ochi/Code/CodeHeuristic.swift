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
        guard source.count <= maxLength else { return empty }

        let lines = source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(maxScannedLines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let content = lines.filter { !$0.isEmpty }
        guard !content.isEmpty else { return empty }

        if let first = content.first, isDeclarative(first) {
            return Verdict(isCode: true, codeLineRatio: 1, proseLineCount: 0, scannedLineCount: content.count)
        }

        let prose = content.filter(isProse).count
        let structural = content.filter { hasSignal($0) }.count
        let ratio = Double(structural) / Double(content.count)

        let isCode: Bool
        if tuning.vetoProse, prose > 0 {
            isCode = false
        } else if content.count == 1 {
            isCode = tuning.allowSingleLine && strongSignal(content[0])
        } else {
            isCode = ratio > tuning.threshold
        }
        return Verdict(
            isCode: isCode,
            codeLineRatio: ratio,
            proseLineCount: prose,
            scannedLineCount: content.count
        )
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
