import Foundation

struct EditBuffer: Equatable, Sendable {
    var text: String
    var selectedRange: NSRange
}

/// Offsets are `NSString` UTF-16 units to match `NSTextView`; Swift string indices would put a caret inside an emoji.
enum EditEngine {
    static func indent(_ b: EditBuffer, width: Int) -> EditBuffer {
        let source = b.text as NSString
        let selection = valid(b.selectedRange, in: source)
        let block = touchedLines(selection, in: source)
        let spansLines = selection.length > 0 && source.substring(with: selection).contains("\n")
        let wholeLine = selection.length > 0
            && selection.location == block.location
            && selection.upperBound >= contentEnd(ofLineAt: selection.location, in: source)

        guard spansLines || wholeLine else {
            let lineStart = lineStart(at: selection.location, in: source)
            let column = selection.location - lineStart
            let tabWidth = max(width, 1)
            let count = tabWidth - (column % tabWidth)
            return replacing(selection, with: String(repeating: " ", count: count), in: b)
        }

        return editTouchedLines(b, selection: selection, block: block) { _, _ in
            (String(repeating: " ", count: max(width, 0)), 0, 0)
        }
    }

    static func outdent(_ b: EditBuffer, width: Int) -> EditBuffer {
        let source = b.text as NSString
        let selection = valid(b.selectedRange, in: source)
        let block = touchedLines(selection, in: source)
        return editTouchedLines(b, selection: selection, block: block) { line, _ in
            if line.hasPrefix("\t") { return ("", 0, 1) }
            let ns = line as NSString
            var count = 0
            while count < min(max(width, 0), ns.length), ns.character(at: count) == 0x20 {
                count += 1
            }
            return ("", 0, count)
        }
    }

    static func newline(_ b: EditBuffer, width: Int) -> EditBuffer {
        let original = b.text as NSString
        let selection = valid(b.selectedRange, in: original)
        let deleted = replacing(selection, with: "", in: b)
        let source = deleted.text as NSString
        var caret = deleted.selectedRange.location
        let start = lineStart(at: caret, in: source)

        while caret > start, isHorizontalWhitespace(source.character(at: caret - 1)) {
            caret -= 1
        }
        var right = deleted.selectedRange.location
        while right < source.length, isHorizontalWhitespace(source.character(at: right)) { right += 1 }
        let removesRightTail = right == contentEnd(ofLineAt: deleted.selectedRange.location, in: source)
        let removalEnd = removesRightTail ? right : deleted.selectedRange.location
        let trimmed = replacing(NSRange(location: caret, length: removalEnd - caret), with: "", in: deleted)
        let text = trimmed.text as NSString

        var indentEnd = start
        while indentEnd < text.length, isHorizontalWhitespace(text.character(at: indentEnd)) {
            indentEnd += 1
        }
        let baseIndent = text.substring(with: NSRange(location: start, length: indentEnd - start))
        let opener = caret > start ? text.character(at: caret - 1) : 0
        let closer = matchingCloser(for: opener)
        let addsLevel = closer != nil || opener == 0x3A
        let innerIndent = baseIndent + (addsLevel ? String(repeating: " ", count: max(width, 0)) : "")
        let expandsPair = closer != nil && caret < text.length && text.character(at: caret) == closer
        let insertion = expandsPair
            ? "\n" + innerIndent + "\n" + baseIndent
            : "\n" + innerIndent
        let result = replacing(NSRange(location: caret, length: 0), with: insertion, in: trimmed)
        let caretOffset = (("\n" + innerIndent) as NSString).length
        return EditBuffer(text: result.text, selectedRange: NSRange(location: caret + caretOffset, length: 0))
    }

    static func insertPair(_ b: EditBuffer, character: Character) -> EditBuffer? {
        let typed = String(character)
        let pairs = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'", "`": "`"]
        let closers = Set([")", "]", "}"])
        guard pairs[typed] != nil || closers.contains(typed) else { return nil }

        let source = b.text as NSString
        let selection = valid(b.selectedRange, in: source)
        if selection.length > 0 {
            guard let closer = pairs[typed] else { return nil }
            let selected = source.substring(with: selection)
            let result = replacing(selection, with: typed + selected + closer, in: b)
            return EditBuffer(
                text: result.text,
                selectedRange: NSRange(location: selection.location + (typed as NSString).length, length: selection.length)
            )
        }

        let nextIsTyped = selection.location < source.length
            && source.substring(with: source.rangeOfComposedCharacterSequence(at: selection.location)) == typed
        if nextIsTyped, closers.contains(typed) || pairs[typed] == typed {
            return EditBuffer(text: b.text, selectedRange: NSRange(location: selection.location + (typed as NSString).length, length: 0))
        }
        guard let closer = pairs[typed] else { return nil }

        if selection.location < source.length {
            let nextRange = source.rangeOfComposedCharacterSequence(at: selection.location)
            let next = source.substring(with: nextRange) as NSString
            if next.rangeOfCharacter(from: .alphanumerics).location != NSNotFound { return nil }
        }

        let result = replacing(selection, with: typed + closer, in: b)
        return EditBuffer(text: result.text, selectedRange: NSRange(location: selection.location + 1, length: 0))
    }

    static func deleteBackward(_ b: EditBuffer, width: Int) -> EditBuffer? {
        let source = b.text as NSString
        let selection = valid(b.selectedRange, in: source)
        guard selection.length == 0, selection.location > 0 else { return nil }
        let caret = selection.location
        if caret < source.length {
            let pair = source.substring(with: NSRange(location: caret - 1, length: 2))
            if ["()", "[]", "{}", "\"\"", "''", "``"].contains(pair) {
                return replacing(NSRange(location: caret - 1, length: 2), with: "", in: b)
            }
        }

        let start = lineStart(at: caret, in: source)
        guard caret > start else { return nil }
        let prefix = source.substring(with: NSRange(location: start, length: caret - start)) as NSString
        guard prefix.rangeOfCharacter(from: CharacterSet.whitespaces.inverted).location == NSNotFound,
              source.character(at: caret - 1) == 0x20
        else { return nil }
        let tabWidth = max(width, 1)
        var contiguousSpaces = 0
        while caret - contiguousSpaces > start,
              source.character(at: caret - contiguousSpaces - 1) == 0x20 {
            contiguousSpaces += 1
        }
        let stopDistance = (caret - start) % tabWidth == 0 ? tabWidth : (caret - start) % tabWidth
        let count = min(contiguousSpaces, stopDistance)
        return replacing(NSRange(location: caret - count, length: count), with: "", in: b)
    }

    static func toggleComment(_ b: EditBuffer, token: String) -> EditBuffer {
        guard !token.isEmpty else { return b }
        let source = b.text as NSString
        let selection = valid(b.selectedRange, in: source)
        let block = touchedLines(selection, in: source)
        let lines = lineRanges(in: block, source: source)
        let nonBlank = lines.filter { firstNonWhitespace(in: $0, source: source) < NSMaxRange($0) }
        guard !nonBlank.isEmpty else { return b }
        let allCommented = nonBlank.allSatisfy { range in
            let first = firstNonWhitespace(in: range, source: source)
            return first + (token as NSString).length <= NSMaxRange(range)
                && source.substring(with: NSRange(location: first, length: (token as NSString).length)) == token
        }

        if allCommented {
            return editTouchedLines(b, selection: selection, block: block) { line, _ in
                let ns = line as NSString
                var first = 0
                while first < ns.length, isHorizontalWhitespace(ns.character(at: first)) { first += 1 }
                guard first + (token as NSString).length <= ns.length,
                      ns.substring(with: NSRange(location: first, length: (token as NSString).length)) == token
                else { return ("", 0, 0) }
                var count = (token as NSString).length
                if first + count < ns.length, ns.character(at: first + count) == 0x20 { count += 1 }
                return ("", first, count)
            }
        }

        let minimumIndent = nonBlank.map { firstNonWhitespace(in: $0, source: source) - $0.location }.min() ?? 0
        return editTouchedLines(b, selection: selection, block: block) { line, _ in
            let ns = line as NSString
            guard ns.rangeOfCharacter(from: CharacterSet.whitespaces.inverted).location != NSNotFound else { return ("", 0, 0) }
            return (token + " ", minimumIndent, 0)
        }
    }

    static func commentToken(forLanguage language: String?) -> String? {
        guard let language = language?.lowercased() else { return nil }
        switch language {
        case "swift", "objectivec", "javascript", "typescript", "go", "rust", "java",
             "kotlin", "php", "csharp", "c", "cpp", "scala", "dart":
            return "//"
        case "python", "ruby", "bash", "yaml", "dockerfile", "makefile", "perl", "r",
             "powershell", "elixir", "graphql":
            return "#"
        case "sql", "lua", "haskell": return "--"
        case "ini": return ";"
        case "json", "xml", "markdown", "css", "scss", "diff": return nil
        default: return nil
        }
    }

    static func moveLine(_ b: EditBuffer, up: Bool) -> EditBuffer {
        let source = b.text as NSString
        let selection = valid(b.selectedRange, in: source)
        let model = lineModel(source)
        let first = lineIndex(at: selection.location, model: model)
        let endpoint = selection.length > 0 ? selection.upperBound - 1 : selection.location
        let last = lineIndex(at: endpoint, model: model)
        guard up ? first > 0 : last < model.contents.count - 1 else { return b }

        var contents = model.contents
        let moved = Array(contents[first...last])
        contents.removeSubrange(first...last)
        let destination = up ? first - 1 : first + 1
        contents.insert(contentsOf: moved, at: destination)
        let text = contents.joined(separator: "\n")
        let newLocation: Int
        if up {
            newLocation = selection.location - (model.starts[first] - model.starts[first - 1])
        } else {
            newLocation = selection.location + (model.contents[last + 1] as NSString).length + 1
        }
        return EditBuffer(
            text: text,
            selectedRange: NSRange(location: newLocation, length: min(selection.length, (text as NSString).length - newLocation))
        )
    }

    static func deleteLine(_ b: EditBuffer) -> EditBuffer {
        let source = b.text as NSString
        let selection = valid(b.selectedRange, in: source)
        let block = touchedLines(selection, in: source)
        if block.location == 0, NSMaxRange(block) == source.length {
            return EditBuffer(text: "", selectedRange: NSRange(location: 0, length: 0))
        }
        if block.length == 0, block.location > 0, source.character(at: block.location - 1) == 0x0A {
            let result = replacing(NSRange(location: block.location - 1, length: 1), with: "", in: b)
            return EditBuffer(text: result.text, selectedRange: NSRange(location: block.location - 1, length: 0))
        }
        if NSMaxRange(block) < source.length || source.character(at: source.length - 1) == 0x0A {
            let result = replacing(block, with: "", in: b)
            return EditBuffer(text: result.text, selectedRange: NSRange(location: block.location, length: 0))
        }
        let removal = NSRange(location: block.location - 1, length: block.length + 1)
        let result = replacing(removal, with: "", in: b)
        return EditBuffer(text: result.text, selectedRange: NSRange(location: removal.location, length: 0))
    }

    // MARK: - UTF-16 line machinery

    private static func valid(_ range: NSRange, in source: NSString) -> NSRange {
        let location = min(max(range.location, 0), source.length)
        return NSRange(location: location, length: min(max(range.length, 0), source.length - location))
    }

    private static func replacing(_ range: NSRange, with replacement: String, in b: EditBuffer) -> EditBuffer {
        let source = b.text as NSString
        let safe = valid(range, in: source)
        let mutable = NSMutableString(string: source)
        mutable.replaceCharacters(in: safe, with: replacement)
        return EditBuffer(
            text: mutable as String,
            selectedRange: NSRange(location: safe.location + (replacement as NSString).length, length: 0)
        )
    }

    private static func lineStart(at offset: Int, in source: NSString) -> Int {
        var index = min(max(offset, 0), source.length)
        while index > 0, source.character(at: index - 1) != 0x0A { index -= 1 }
        return index
    }

    private static func contentEnd(ofLineAt offset: Int, in source: NSString) -> Int {
        var index = min(max(offset, 0), source.length)
        while index < source.length, source.character(at: index) != 0x0A { index += 1 }
        return index
    }

    private static func touchedLines(_ selection: NSRange, in source: NSString) -> NSRange {
        let start = lineStart(at: selection.location, in: source)
        let endpoint = selection.length > 0 ? selection.upperBound - 1 : selection.location
        let contentEnd = contentEnd(ofLineAt: endpoint, in: source)
        let end = contentEnd < source.length ? contentEnd + 1 : contentEnd
        return NSRange(location: start, length: end - start)
    }

    private static func lineRanges(in block: NSRange, source: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var start = block.location
        let limit = NSMaxRange(block)
        while start < limit {
            let end = min(contentEnd(ofLineAt: start, in: source), limit)
            ranges.append(NSRange(location: start, length: end - start))
            start = end < limit && source.character(at: end) == 0x0A ? end + 1 : limit
        }
        if block.length == 0 { ranges.append(block) }
        return ranges
    }

    /// Edits apply from immutable ranges with one cumulative delta: re-scanning a partially edited string
    /// lands later edits on the wrong line.
    private static func editTouchedLines(
        _ b: EditBuffer,
        selection: NSRange,
        block: NSRange,
        edit: (String, Int) -> (insertion: String, column: Int, removal: Int)
    ) -> EditBuffer {
        let source = b.text as NSString
        let ranges = lineRanges(in: block, source: source)
        let mutable = NSMutableString(string: source)
        var delta = 0
        var caretDelta = 0
        for range in ranges {
            let line = source.substring(with: range)
            let change = edit(line, range.location)
            let location = range.location + change.column + delta
            mutable.replaceCharacters(in: NSRange(location: location, length: change.removal), with: change.insertion)
            let changeDelta = (change.insertion as NSString).length - change.removal
            let originalLocation = range.location + change.column
            if originalLocation <= selection.location {
                if selection.location >= originalLocation + change.removal {
                    caretDelta += changeDelta
                } else {
                    caretDelta += originalLocation + (change.insertion as NSString).length - selection.location
                }
            }
            delta += changeDelta
        }
        let output = mutable as String
        if selection.length > 0 {
            return EditBuffer(text: output, selectedRange: NSRange(location: block.location, length: block.length + delta))
        }
        return EditBuffer(text: output, selectedRange: NSRange(location: selection.location + caretDelta, length: 0))
    }

    private static func firstNonWhitespace(in range: NSRange, source: NSString) -> Int {
        var index = range.location
        while index < NSMaxRange(range), isHorizontalWhitespace(source.character(at: index)) { index += 1 }
        return index
    }

    private static func isHorizontalWhitespace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09
    }

    private static func matchingCloser(for opener: unichar) -> unichar? {
        switch opener {
        case 0x7B: return 0x7D
        case 0x5B: return 0x5D
        case 0x28: return 0x29
        default: return nil
        }
    }

    private struct LineModel {
        var contents: [String]
        var starts: [Int]
    }

    private static func lineModel(_ source: NSString) -> LineModel {
        var contents: [String] = []
        var starts: [Int] = []
        var start = 0
        while true {
            starts.append(start)
            let end = contentEnd(ofLineAt: start, in: source)
            contents.append(source.substring(with: NSRange(location: start, length: end - start)))
            guard end < source.length else { break }
            start = end + 1
        }
        return LineModel(contents: contents, starts: starts)
    }

    private static func lineIndex(at offset: Int, model: LineModel) -> Int {
        var result = 0
        for (index, start) in model.starts.enumerated() where start <= offset { result = index }
        return result
    }
}

private extension NSRange {
    var upperBound: Int { location + length }
}
