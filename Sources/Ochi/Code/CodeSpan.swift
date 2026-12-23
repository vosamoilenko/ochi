import Foundation

enum CodeScope: String, Sendable, Equatable, CaseIterable {
    case keyword
    case string
    case number
    case comment
    case entity
    case property
    case meta
    case deletion
    case addition
    case plain

    static func named(_ name: String) -> CodeScope {
        var copy = name
        return copy.withUTF8 { buf in
            named(utf8: buf, start: 0, end: buf.count)
        }
    }

    static func named(utf8 buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> CodeScope {
        var headEnd = start
        while headEnd < end, buf[headEnd] != 0x2E { // '.'
            headEnd &+= 1
        }
        let len = headEnd - start
        guard len > 0 else { return .plain }

        @inline(__always)
        func eq(_ literal: StaticString) -> Bool {
            guard literal.utf8CodeUnitCount == len else { return false }
            return literal.withUTF8Buffer { lit in
                for i in 0..<len where buf[start &+ i] != lit[i] { return false }
                return true
            }
        }

        switch buf[start] {
        case 0x61: // 'a'
            if eq("attr") || eq("attribute") { return .property }
            if eq("addition") { return .addition }
        case 0x62: // 'b'
            if eq("built_in") { return .entity }
            if eq("bullet") { return .number }
        case 0x63: // 'c'
            if eq("comment") { return .comment }
            if eq("class") { return .entity }
            if eq("char") { return .string }
        case 0x64: // 'd'
            if eq("doctag") { return .keyword }
            if eq("deletion") { return .deletion }
        case 0x66: // 'f'
            if eq("function") { return .entity }
        case 0x6B: // 'k'
            if eq("keyword") { return .keyword }
            if eq("keyword_") { return .meta }
        case 0x6C: // 'l'
            if eq("literal") { return .keyword }
            if eq("link") { return .property }
        case 0x6D: // 'm'
            if eq("meta") || eq("meta-keyword") || eq("meta-string") { return .meta }
        case 0x6E: // 'n'
            if eq("number") { return .number }
            if eq("name") { return .entity }
        case 0x6F: // 'o'
            if eq("operator") { return .keyword }
        case 0x70: // 'p'
            if eq("params") || eq("property") { return .property }
        case 0x71: // 'q'
            if eq("quote") { return .string }
        case 0x72: // 'r'
            if eq("regexp") { return .string }
        case 0x73: // 's'
            if eq("string") || eq("subst") { return .string }
            if eq("symbol") || eq("selector-attr") || eq("selector-pseudo") { return .property }
            if eq("section") || eq("selector-class") || eq("selector-id") { return .entity }
            if eq("selector-tag") { return .keyword }
        case 0x74: // 't'
            if eq("title") || eq("type") || eq("tag") { return .entity }
            if eq("template-variable") { return .string }
            if eq("template-tag") { return .meta }
        case 0x76: // 'v'
            if eq("variable") { return .property }
        default:
            break
        }
        return .plain
    }
}

struct CodeSpan: Sendable, Equatable {
    var text: String
    var scope: CodeScope
}

extension Array where Element == CodeSpan {
    func splitIntoLines() -> [[CodeSpan]] {
        var lines: [[CodeSpan]] = [[]]
        for span in self {
            let pieces = span.text.split(separator: "\n", omittingEmptySubsequences: false)
            for (offset, piece) in pieces.enumerated() {
                if offset > 0 { lines.append([]) }
                guard !piece.isEmpty else { continue }
                lines[lines.count - 1].append(CodeSpan(text: String(piece), scope: span.scope))
            }
        }
        return lines
    }
}

struct CodeDetection: Sendable, Equatable {
    var language: String
    var relevance: Int
}
