import AppKit
import CaptureCore
import SwiftUI

struct FileClipType: ClipType {
    let name = "File clip"
    let filterFamily = ClipFilter.files

    func variants(for clip: Clip) -> [ClipVariant] {
        guard clip.filePaths?.isEmpty == false else { return [] }
        return FileReading.allCases.map { ClipVariant(id: $0.rawValue, label: $0.label) }
    }

    func helpText(_ clip: Clip, _ context: CardContext) -> String {
        guard variants(for: clip).count > 1 else { return clip.fileName ?? "" }
        let variant = context.variant(clip)
        let reading = FileReading.onCard(variant)
        let paste = FileReading.forPaste(variant)
        let shift = paste == reading ? "" : "\n⇧ pastes \(paste.text(for: clip))"
        return "\(reading.text(for: clip))\n\(reading.label) — ↑ / ⇧↑ to change reading\(shift)"
    }

    func card(_ clip: Clip, _ context: CardContext) -> AnyView {
        if clip.blobFilename != nil {
            return AnyView(RecordingTileBody(clip: clip, shelf: context.shelf, thumbnails: context.thumbnails))
        }
        return AnyView(
            FileTileBody(
                clip: clip,
                shelf: context.shelf,
                text: FileReading.onCard(context.variant(clip)).text(for: clip)
            )
        )
    }

    func write(_ clip: Clip, to pasteboard: NSPasteboard, _ options: PasteOptions) async -> Bool {
        guard let paths = clip.filePaths else { return false }
        let urls = paths.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return false }
        pasteboard.clearContents()
        if options.plainOnly {
            let reading = FileReading.forPaste(options.variant)
            pasteboard.setString(
                urls.map { reading.text(for: $0) }.joined(separator: "\n"),
                forType: .string
            )
        } else {
            pasteboard.writeObjects(urls as [NSURL])
        }
        return true
    }
}

// MARK: - Readings

enum FileReading: String, CaseIterable, Sendable {
    case name
    case path
    case quoted

    static func onCard(_ variant: ClipVariant?) -> FileReading {
        FileReading(variant) ?? .name
    }

    static func forPaste(_ variant: ClipVariant?) -> FileReading {
        FileReading(variant) ?? .path
    }

    private init?(_ variant: ClipVariant?) {
        guard let id = variant?.id, let reading = FileReading(rawValue: id) else { return nil }
        self = reading
    }

    var label: String {
        switch self {
        case .name: "Name"
        case .path: "Full path"
        case .quoted: "Shell-quoted"
        }
    }

    func text(for url: URL) -> String {
        switch self {
        case .name: url.lastPathComponent
        case .path: url.path
        case .quoted: Self.quote(url.path)
        }
    }

    func text(for clip: Clip) -> String {
        guard let first = clip.filePaths?.first else { return clip.fileName ?? "" }
        let head = text(for: URL(fileURLWithPath: first))
        let extra = (clip.filePaths?.count ?? 1) - 1
        return extra > 0 ? "\(head) + \(extra) more" : head
    }

    private static func quote(_ path: String) -> String {
        "'\(path.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

// MARK: - Detail

extension Clip {
    var fileURL: URL? {
        filePaths?.first.map { URL(fileURLWithPath: $0) }
    }

    var isVideoFile: Bool {
        guard kind == .file, let url = fileURL else { return false }
        return Shrink.isVideo(url)
    }
}

// MARK: - Card

private struct RecordingTileBody: View {
    let clip: Clip
    let shelf: ShelfSettings
    let thumbnails: ThumbnailCache?

    var body: some View {
        BlobImage(name: clip.blobFilename, thumbnails: thumbnails, contentMode: shelf.imageContentMode)
            .opacity(clip.isMissing ? 0.35 : 1)
            .overlay(alignment: .bottom) {
                if shelf.imageScrimHeight > 0 {
                    Token.Palette.tileScrim.frame(height: shelf.imageScrimHeight)
                }
            }
            .overlay {
                if clip.isMissing {
                    Text("Moved or deleted")
                        .font(shelf.metaFont)
                        .foregroundStyle(Token.Palette.warning)
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: shelf.fileIconSize * 0.4))
                        .foregroundStyle(.white)
                        .padding(Token.Metric.base + 2)
                        .background(.black.opacity(0.45), in: Circle())
                }
            }
    }
}

private struct FileTileBody: View {
    let clip: Clip
    let shelf: ShelfSettings
    let text: String

    var body: some View {
        Token.Palette.slateSink
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: Token.Metric.base) {
                    icon
                    Text(text)
                        .font(shelf.bodyStrongFont)
                        .foregroundStyle(Token.Palette.boneWhite)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .minimumScaleFactor(0.8)
                        .contentTransition(.numericText())
                    if clip.isMissing {
                        Text("Moved or deleted")
                            .font(shelf.metaFont)
                            .foregroundStyle(Token.Palette.warning)
                    }
                }
                .opacity(clip.isMissing ? 0.45 : 1)
                .padding(.horizontal, shelf.contentInset)
                .padding(.top, shelf.contentInset)
                .padding(.bottom, shelf.footerReserve)
            }
    }

    @ViewBuilder
    private var icon: some View {
        if !clip.isMissing, let icon = FileTypeIcon.icon(for: clip.fileURL) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: shelf.fileIconSize, height: shelf.fileIconSize)
        } else {
            Image(systemName: "doc")
                .font(.system(size: shelf.fileIconSize, weight: .light))
                .foregroundStyle(Token.Palette.ashMid)
        }
    }
}
