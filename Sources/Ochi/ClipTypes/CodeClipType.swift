import AppKit
import SwiftUI

struct CodeClipType: ClipType {
    let name = "Code clip"
    let filterFamily = ClipFilter.text

    func helpText(_ clip: Clip, _ context: CardContext) -> String {
        clip.text ?? ""
    }

    func card(_ clip: Clip, _ context: CardContext) -> AnyView {
        AnyView(CodeTileBody(clip: clip, shelf: context.shelf))
    }

    func write(_ clip: Clip, to pasteboard: NSPasteboard, _ options: PasteOptions) async -> Bool {
        guard let text = clip.text else { return false }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return true
    }
}

// MARK: - Detail

extension Clip {
    var codeBadge: String? {
        guard kind == .code, let language = codeLanguage, !language.isEmpty else { return nil }
        return Self.badgeNames[language] ?? language.uppercased()
    }

    private static let badgeNames: [String: String] = [
        "objectivec": "Obj-C", "csharp": "C#", "cpp": "C++", "c": "C",
        "javascript": "JS", "typescript": "TS", "python": "Python", "swift": "Swift",
        "kotlin": "Kotlin", "ruby": "Ruby", "rust": "Rust", "java": "Java", "go": "Go",
        "php": "PHP", "bash": "Shell", "powershell": "PowerShell", "dockerfile": "Docker",
        "xml": "XML/HTML", "scss": "SCSS", "graphql": "GraphQL", "makefile": "Make",
        "markdown": "Markdown", "haskell": "Haskell", "elixir": "Elixir", "scala": "Scala",
        "dart": "Dart", "lua": "Lua", "perl": "Perl", "diff": "Diff", "ini": "INI", "r": "R"
    ]
}

// MARK: - Card

struct CodeTileBody: View {
    let clip: Clip
    let shelf: ShelfSettings

    @State private var spans: [CodeSpan] = []

    var body: some View {
        Token.Palette.slateSink
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: Self.lineGap) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        row(line).padding(.trailing, index == 0 ? badgeReserve : 0)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, shelf.contentInset)
                .padding(.top, shelf.contentInset)
                .padding(.bottom, shelf.footerReserve)
            }
            .overlay(alignment: .topTrailing) { badge }
            .clipped()
            // Keyed on the text and visible size, not only `clip.id`: an id key left old colours on new characters.
            .task(id: [AnyHashable(clip.id), AnyHashable(visibleSource), AnyHashable(clip.codeLanguage)]) {
                await load()
            }
    }

    private static let lineGap: CGFloat = 1

    // MARK: Lines

    private func row(_ line: [CodeSpan]) -> some View {
        text(for: line)
            .font(shelf.codeFont)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `Text`'s `+` is deprecated on macOS 26. Plain `Text(_:)` goes through `LocalizedStringKey` and renders `1556` as `1,556`,
    /// so lines are built as `AttributedString`.
    private func text(for line: [CodeSpan]) -> Text {
        guard !line.isEmpty else { return Text(verbatim: " ") }
        var attributed = AttributedString()
        for span in line {
            var run = AttributedString(span.text)
            run.foregroundColor = Token.Syntax.color(for: span.scope, theme: shelf.codeTheme)
            attributed += run
        }
        return Text(attributed)
    }

    private var lines: [[CodeSpan]] {
        let all = spans.isEmpty
            ? [[CodeSpan(text: visibleSource, scope: .plain)]]
            : spans.splitIntoLines()
        return Array(all.prefix(shelf.codeLineLimit))
    }

    // MARK: Source

    private var visibleSource: String {
        let lines = (clip.text ?? "")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(shelf.codeLineLimit)
            .map { $0.replacingOccurrences(of: "\t", with: "  ") }

        let indent = lines
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.prefix { $0 == " " }.count }
            .min() ?? 0
        guard indent > 0 else { return lines.joined(separator: "\n") }
        return lines.map { String($0.dropFirst(min(indent, $0.count))) }.joined(separator: "\n")
    }

    private func load() async {
        let source = visibleSource
        if let hit = CodeHighlightCache.cached(source, language: clip.codeLanguage) {
            spans = hit
        } else {
            spans = await CodeHighlightCache.spans(for: source, language: clip.codeLanguage)
        }
    }

    // MARK: Badge

    @ViewBuilder
    private var badge: some View {
        if let name = clip.codeBadge {
            Text(verbatim: name)
                .font(shelf.codeBadgeFont)
                .foregroundStyle(Token.Palette.boneWhite.opacity(0.62))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Token.Palette.graphiteRise)
                )
                .padding(shelf.contentInset)
        }
    }

    private var badgeReserve: CGFloat {
        guard let name = clip.codeBadge else { return 0 }
        return CGFloat(name.count) * 6.5 + shelf.contentInset * 2
    }
}
