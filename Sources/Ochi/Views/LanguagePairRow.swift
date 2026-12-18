import SwiftUI
import Translation

struct LanguageOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String

    static func supported() async -> [LanguageOption] {
        var seen: Set<String> = []
        return await LanguageAvailability().supportedLanguages
            .map(\.minimalIdentifier)
            .filter { seen.insert($0).inserted }
            .map {
                LanguageOption(id: $0, name: Locale.current.localizedString(forIdentifier: $0) ?? $0)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct LanguagePairRow: View {
    let pair: LanguagePair
    let options: [LanguageOption]
    let canMoveUp: Bool
    let canMoveDown: Bool
    let problem: LanguagePair.Problem?
    let update: (LanguagePair) -> Void
    let move: (Int) -> Void
    let remove: () -> Void

    @State private var status: LanguageAvailability.Status?
    @State private var downloadConfig: TranslationSession.Configuration?
    @State private var isDownloading = false
    @State private var downloadProblem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Token.Metric.base) {
            HStack(spacing: Token.Metric.base + 2) {
                menu(isSource: true)

                Image(systemName: "arrow.right")
                    .font(.system(size: Token.Metric.sourceIconSize, weight: .medium))
                    .foregroundStyle(Token.Palette.fogLow)

                menu(isSource: false)

                Spacer(minLength: Token.Metric.base)

                IconButton(symbol: "arrow.up", help: "Move \(title) earlier") { move(-1) }
                    .disabled(!canMoveUp)
                    .opacity(canMoveUp ? 1 : Token.Metric.disabledOpacity)

                IconButton(symbol: "arrow.down", help: "Move \(title) later") { move(1) }
                    .disabled(!canMoveDown)
                    .opacity(canMoveDown ? 1 : Token.Metric.disabledOpacity)

                IconButton(symbol: "xmark", help: "Remove \(title)", tint: Token.Palette.error, action: remove)
            }
            .frame(minHeight: Token.Metric.settingsRowHeight)

            availability
        }
        .task(id: pair) {
            downloadProblem = nil
            status = await TranslationService.status(of: pair)
        }
        // Attached unconditionally with a nil config: an `if` would mount the modifier in the same frame the config is set,
        // and the task would not see the change.
        .translationTask(downloadConfig) { session in
            // The session is non-`Sendable` and `prepareTranslation()` is `nonisolated`, so passing it is a sending error;
            // it never escapes this closure, which the region checker cannot see.
            nonisolated(unsafe) let session = session
            let problem = await Self.prepare(session)
            downloadProblem = problem
            if problem == nil { status = await TranslationService.status(of: pair) }
            isDownloading = false
            // `.translationTask` keys off the config, so clear it for the next click to be a change.
            downloadConfig = nil
        }
    }

    // MARK: Availability

    @ViewBuilder private var availability: some View {
        switch problem {
        case .duplicate:
            detail("Same as an earlier pair — this row is ignored.")
        case .selfReferential:
            detail("Source and target are the same — this row is ignored.")
        case nil:
            installState
        }
    }

    @ViewBuilder private var installState: some View {
        switch status {
        case .installed, nil:
            EmptyView()
        case .supported:
            if isDownloading {
                detail("Downloading — accept the system prompt if it asks.")
            } else if let downloadProblem {
                detail(downloadProblem)
            } else {
                HStack(spacing: Token.Metric.base + 2) {
                    detail("Not on this Mac yet — cards stay on the original until it is.")
                    Spacer(minLength: Token.Metric.base)
                    downloadButton
                }
            }
        case .unsupported:
            detail("Not offered on this Mac. Remove it — cards will never show it.")
        @unknown default:
            EmptyView()
        }
    }

    /// `prepareTranslation()` blocks on a system consent dialog, so it runs only from an explicit click, one pair at a time.
    private var downloadButton: some View {
        ChipButton(title: "Download") {
            isDownloading = true
            downloadProblem = nil
            downloadConfig = TranslationSession.Configuration(
                source: Locale.Language(identifier: pair.source),
                target: Locale.Language(identifier: pair.target)
            )
        }
    }

    nonisolated private static func prepare(_ session: TranslationSession) async -> String? {
        do {
            try await session.prepareTranslation()
            return nil
        } catch {
            return "Download it in System Settings → General → "
                + "Language & Region → Translation Languages."
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(Token.Typo.detail)
            .foregroundStyle(Token.Palette.fogLow)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Editing

    private func replacing(_ identifier: String, isSource: Bool) -> LanguagePair {
        isSource
            ? LanguagePair(id: pair.id, source: identifier, target: pair.target)
            : LanguagePair(id: pair.id, source: pair.source, target: identifier)
    }

    private var title: String {
        "\(name(of: pair.source)) to \(name(of: pair.target))"
    }

    private func name(of identifier: String) -> String {
        options.first { $0.id == identifier }?.name
            ?? Locale.current.localizedString(forIdentifier: identifier)
            ?? identifier
    }

    // MARK: The menus

    /// A `Menu`: `ChipButton` is a `Button` and would swallow the click; `Picker(.menu)` takes the system accent.
    private func menu(isSource: Bool) -> some View {
        let selected = isSource ? pair.source : pair.target
        return Menu {
            ForEach(options) { option in
                Button(option.name) { update(replacing(option.id, isSource: isSource)) }
            }
        } label: {
            HStack(spacing: Token.Metric.base) {
                Text(name(of: selected))
                    .font(Token.Typo.control)
                    .foregroundStyle(Token.Palette.boneWhite)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Token.Palette.ashMid)
            }
            .padding(.horizontal, Token.Metric.chipPaddingH)
            .padding(.vertical, Token.Metric.chipPaddingV)
            .background {
                Capsule().strokeBorder(Token.Palette.hairline, lineWidth: 1)
            }
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}
