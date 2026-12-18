import SwiftUI

struct CodePreview: View {
    let shelf: ShelfSettings
    let code: CodeSettings

    var body: some View {
        VStack(alignment: .leading, spacing: Token.Metric.base + 2) {
            HStack(alignment: .top, spacing: Token.Metric.settingsSectionGap) {
                card
                verdicts
            }

            Text(caption)
                .font(Token.Typo.detail)
                .foregroundStyle(Token.Palette.fogLow)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, Token.Metric.base)
        .accessibilityHidden(true)
    }

    private var caption: String {
        code.isEnabled
            ? "Fixed samples, judged by the real detector at your sensitivity."
            : "With detection off every clip is a text card, whatever it contains."
    }

    // MARK: The card

    private var card: some View {
        Group {
            if code.isEnabled {
                CodeTileBody(clip: Self.cardSample.clip, shelf: shelf)
            } else {
                TextTileBody(
                    text: Self.cardSample.plainClip.text ?? "",
                    isPending: false,
                    shelf: shelf
                )
            }
        }
        .frame(width: shelf.cardWidth, height: shelf.cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: shelf.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: shelf.cardRadius, style: .continuous)
                .strokeBorder(Token.Palette.hairline, lineWidth: 1)
        }
    }

    // MARK: The verdicts

    private var verdicts: some View {
        VStack(alignment: .leading, spacing: Token.Metric.base) {
            ForEach(Self.samples) { sample in
                VerdictRow(sample: sample, isCode: isCode(sample))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isCode(_ sample: Sample) -> Bool {
        code.isEnabled && CodeHeuristic.isCode(sample.source, tuning: code.tuning)
    }

    // MARK: Samples

    struct Sample: Identifiable {
        let id: String
        let source: String
        let language: String?

        var summary: String {
            let first = source.split(separator: "\n").first.map(String.init) ?? source
            return first.count > 30 ? String(first.prefix(29)) + "…" : first
        }

        var clip: Clip { makeClip(kind: .code) }
        var plainClip: Clip { makeClip(kind: .text) }

        private func makeClip(kind: ClipKind) -> Clip {
            Clip(
                // The last group must be twelve hex digits, or the UUID does not parse.
                id: UUID(uuidString: "00000000-0000-0000-0000-0000000000"
                    + String(format: "%02d", id.count % 100))
                    ?? UUID(),
                kind: kind,
                createdAt: .distantPast,
                isFavorite: false,
                sourceBundleID: "preview",
                text: source,
                codeLanguage: kind == .code ? language : nil
            )
        }
    }

    static let cardSample = Sample(
        id: "card",
        source: """
        func total(_ items: [Item]) -> Int {
            items
                .filter { $0.isActive }
                .reduce(0) { $0 + $1.count }
        }
        """,
        language: "swift"
    )

    static let samples: [Sample] = [
        Sample(id: "snippet", source: cardSample.source, language: "swift"),
        Sample(id: "command", source: "git rebase -i main", language: "bash"),
        Sample(
            id: "note",
            source: """
            Run this before every deploy.
            npm run build
            npm test
            """,
            language: "bash"
        ),
        Sample(id: "prose", source: "The release notes are ready for review.", language: nil)
    ]
}

private struct VerdictRow: View {
    let sample: CodePreview.Sample
    let isCode: Bool

    var body: some View {
        HStack(spacing: Token.Metric.base) {
            Text(verbatim: sample.summary)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Token.Palette.ashMid)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: Token.Metric.base)

            Text(isCode ? "Code card" : "Text card")
                .font(Token.Typo.detail)
                .foregroundStyle(isCode ? Token.Palette.success : Token.Palette.fogLow)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background {
                    Capsule(style: .continuous)
                        .fill((isCode ? Token.Palette.success : Token.Palette.boneWhite)
                            .opacity(0.12))
                }
                .animation(Motion.hoverOverlay, value: isCode)
        }
    }
}
