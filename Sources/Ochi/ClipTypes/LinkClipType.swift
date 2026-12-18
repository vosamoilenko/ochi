import AppKit
import SwiftUI

struct LinkClipType: ClipType {
    let name = "Link clip"
    let filterFamily = ClipFilter.links

    func variants(for clip: Clip) -> [ClipVariant] {
        guard clip.linkURL != nil, clip.hasLinkName else { return [] }
        return LinkReading.allCases.map { ClipVariant(id: $0.rawValue, label: $0.label) }
    }

    func helpText(_ clip: Clip, _ context: CardContext) -> String {
        let url = clip.linkURL ?? ""
        guard variants(for: clip).count > 1 else { return url }
        let reading = LinkReading.onCard(context.variant(clip))
        let paste = LinkReading.forPaste(context.variant(clip))
        let shift = paste == reading ? "" : "\n⇧ pastes the URL"
        return "\(url)\n\(reading.label) — ↑ / ⇧↑ to change reading\(shift)"
    }

    func card(_ clip: Clip, _ context: CardContext) -> AnyView {
        AnyView(
            LinkTileBody(
                clip: clip,
                shelf: context.shelf,
                thumbnails: context.thumbnails,
                text: LinkReading.onCard(context.variant(clip)).text(for: clip)
            )
        )
    }

    func write(_ clip: Clip, to pasteboard: NSPasteboard, _ options: PasteOptions) async -> Bool {
        guard let url = clip.linkURL else { return false }
        pasteboard.clearContents()
        if options.plainOnly {
            pasteboard.setString(LinkReading.forPaste(options.variant).text(for: clip), forType: .string)
        } else {
            pasteboard.setString(url, forType: .string)
            if let parsed = URL(string: url) {
                pasteboard.setString(parsed.absoluteString, forType: .URL)
            }
        }
        return true
    }
}

// MARK: - Readings

enum LinkReading: String, CaseIterable, Sendable {
    case title
    case url
    case markdown

    static func onCard(_ variant: ClipVariant?) -> LinkReading {
        LinkReading(variant) ?? .title
    }

    static func forPaste(_ variant: ClipVariant?) -> LinkReading {
        LinkReading(variant) ?? .url
    }

    private init?(_ variant: ClipVariant?) {
        guard let id = variant?.id, let reading = LinkReading(rawValue: id) else { return nil }
        self = reading
    }

    var label: String {
        switch self {
        case .title: "Title"
        case .url: "URL"
        case .markdown: "Markdown"
        }
    }

    func text(for clip: Clip) -> String {
        switch self {
        case .title: clip.linkHeadline ?? ""
        case .url: clip.linkURL ?? ""
        case .markdown: "[\(Self.escaped(clip.linkHeadline ?? ""))](\(clip.linkURL ?? ""))"
        }
    }

    private static func escaped(_ title: String) -> String {
        title
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }
}

// MARK: - Detail

extension Clip {
    var linkURL: String? {
        kind == .link ? text : nil
    }

    var linkSource: String? {
        guard kind == .link else { return nil }
        if let siteName = linkSiteName, !siteName.isEmpty { return siteName }
        return linkURL.flatMap(LinkParser.host(of:))
    }

    var linkHeadline: String? {
        guard kind == .link else { return nil }
        if let title = linkTitle, !title.isEmpty { return title }
        guard let urlString = linkURL, let url = URL(string: urlString) else { return linkURL }
        let path = url.path()
        let query = url.query().map { "?\($0)" } ?? ""
        let tail = (path == "/" ? "" : path) + query
        return tail.isEmpty ? (LinkParser.host(of: urlString) ?? urlString) : tail
    }

    var hasLinkName: Bool {
        guard let title = linkTitle else { return false }
        return !title.isEmpty
    }

    var isLinkPreviewPending: Bool {
        kind == .link && !hasLinkPreview && !linkFetchAttempted
    }

    var hasLinkPreview: Bool {
        linkTitle != nil || linkImageFilename != nil
    }
}

// MARK: - Card

private struct LinkTileBody: View {
    let clip: Clip
    let shelf: ShelfSettings
    let thumbnails: ThumbnailCache?
    let text: String
    var preferences: Preferences = .shared

    private var imageName: String? { clip.linkImageFilename }

    private var isLoading: Bool {
        clip.isLinkPreviewPending && preferences.linkPreviewsEnabled
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Token.Palette.slateSink
            if imageName != nil || isLoading { unfurled } else { bare }
        }
        .animation(Motion.contentFade, value: imageName)
        .animation(Motion.contentFade, value: isLoading)
    }

    // MARK: Unfurled

    private var unfurled: some View {
        VStack(alignment: .leading, spacing: 0) {
            banner
            headline
                .padding(.top, shelf.linkChipOverhang + Token.Metric.base)
                .padding(.horizontal, shelf.contentInset)
                .padding(.bottom, shelf.footerReserve)
            Spacer(minLength: 0)
        }
        .overlay(alignment: .topLeading) { seamChip }
    }

    @ViewBuilder
    private var banner: some View {
        Group {
            if let imageName {
                BlobImage(name: imageName, thumbnails: thumbnails)
            } else {
                SkeletonBand()
            }
        }
        .frame(height: shelf.linkImageHeight)
        .frame(maxWidth: .infinity)
        .clipped()
        .overlay(alignment: .bottom) {
            Token.Palette.tileScrim.frame(height: shelf.linkImageHeight * 0.4)
        }
    }

    private var seamChip: some View {
        LinkSourceChip(clip: clip, shelf: shelf, thumbnails: thumbnails)
            .padding(.leading, shelf.contentInset)
            .padding(.top, shelf.linkImageHeight - shelf.linkChipOverhang)
    }

    // MARK: Bare

    private var bare: some View {
        VStack(alignment: .leading, spacing: Token.Metric.base + 2) {
            LinkSourceChip(clip: clip, shelf: shelf, thumbnails: thumbnails)
            headline
            Spacer(minLength: 0)
        }
        .padding(.horizontal, shelf.contentInset)
        .padding(.top, shelf.contentInset)
        .padding(.bottom, shelf.footerReserve)
    }

    // MARK: Shared

    private var headline: some View {
        Text(text)
            .font(shelf.bodyStrongFont)
            .contentTransition(.numericText())
            .lineSpacing(1)
            .foregroundStyle(Token.Palette.boneWhite)
            .lineLimit(imageName == nil ? 3 : 2)
            .truncationMode(.tail)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LinkSourceChip: View {
    let clip: Clip
    let shelf: ShelfSettings
    let thumbnails: ThumbnailCache?

    var body: some View {
        HStack(spacing: Token.Metric.base) {
            mark
            Text(clip.linkSource ?? "")
                .font(shelf.metaFont)
                .foregroundStyle(Token.Palette.boneWhite)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, Token.Metric.base + 1)
        .padding(.vertical, Token.Metric.base - 1)
        .glassEffect(Token.Surface.overlay, in: Capsule(style: .continuous))
        .frame(maxWidth: shelf.cardWidth - shelf.contentInset * 2, alignment: .leading)
    }

    @ViewBuilder
    private var mark: some View {
        if clip.linkIconFilename != nil {
            BlobImage(
                name: clip.linkIconFilename,
                thumbnails: thumbnails,
                contentMode: .fit,
                ground: .clear
            )
                .frame(width: shelf.linkIconSize, height: shelf.linkIconSize)
                .clipShape(RoundedRectangle(cornerRadius: Token.Metric.base - 1, style: .continuous))
        } else {
            Image(systemName: "link")
                .font(.system(size: shelf.linkIconSize - 2, weight: .semibold))
                .foregroundStyle(Token.Palette.ashMid)
                .frame(width: shelf.linkIconSize, height: shelf.linkIconSize)
        }
    }
}

private struct SkeletonBand: View {
    @State private var phase: CGFloat = -1

    var body: some View {
        Token.Palette.graphiteRise
            .overlay {
                GeometryReader { geometry in
                    LinearGradient(
                        colors: [.clear, Token.Palette.hairlineHover, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: geometry.size.width * 0.5)
                    .offset(x: phase * geometry.size.width * 1.5)
                }
            }
            .onAppear {
                withAnimation(Motion.shimmer) { phase = 1 }
            }
    }
}
