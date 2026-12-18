import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ImageClipType: ClipType {
    let name = "Image clip"
    let filterFamily = ClipFilter.images

    /// No `UUID` parses as this id, which is how `optimization(for:)` tells the two apart.
    static let originalVariantID = "image.original"

    static let annotatedVariantID = "image.annotated"

    func variants(for clip: Clip) -> [ClipVariant] {
        guard clip.blobFilename != nil else { return [] }
        let derived = Self.offered.map {
            ClipVariant(id: $0.variantID, label: $0.format.label)
        }
        let isAnnotated = AnnotationRenderService.shared.hasAnnotations(clip: clip)
        guard isAnnotated || !derived.isEmpty else { return [] }
        let annotated = isAnnotated
            ? [ClipVariant(id: Self.annotatedVariantID, label: "Annotated")]
            : []
        return annotated + [ClipVariant(id: Self.originalVariantID, label: "Original")] + derived
    }

    func defaultVariant(for clip: Clip) -> ClipVariant? {
        variants(for: clip).first
    }

    @MainActor
    static var offered: [ImageOptimization] {
        let webP = ImageCompressionService.shared.isWebPAvailable
        return Preferences.shared.imageOptimizations.filter { webP || $0.format != .webp }
    }

    @MainActor
    static func optimization(for variant: ClipVariant?) -> ImageOptimization? {
        guard let variant, let id = ImageOptimization.optimizationID(for: variant.id)
        else { return nil }
        return offered.first { $0.id == id }
    }

    func width(in shelf: ShelfSettings, imageAspect: CGFloat?) -> CGFloat {
        guard shelf.imageFit == .aspect, let ratio = imageAspect, ratio > 0
        else { return shelf.cardWidth }
        return min(
            shelf.cardWidth * ShelfSettings.aspectWidthBand.upperBound,
            max(
                shelf.cardWidth * ShelfSettings.aspectWidthBand.lowerBound,
                (shelf.cardHeight * ratio).rounded()
            )
        )
    }

    func helpText(_ clip: Clip, _ context: CardContext) -> String {
        guard let text = clip.imageText, !text.isEmpty else { return name }
        return "\(name) — \(text.prefix(while: { !$0.isNewline }))"
    }

    func footnote(_ clip: Clip, _ context: CardContext) -> CardFootnote? {
        let hasText = clip.imageText?.isEmpty == false
        if let count = context.annotationCount(clip) {
            return CardFootnote(symbol: "pencil.tip.crop.circle", text: "\(count)")
        }
        if let optimization = Self.optimization(for: context.variant(clip)) {
            let bytes = context.compression(clip)?.byteCount
            return CardFootnote(
                symbol: hasText ? "text.viewfinder" : "arrow.down.right.and.arrow.up.left",
                text: "\(optimization.format.label) · \(bytes.map(Self.bytes(_:)) ?? "…")"
            )
        }
        guard let info = ImageCompressionService.shared.originalInfo(clip: clip) else {
            return hasText ? CardFootnote(symbol: "text.viewfinder") : nil
        }
        let size = "\(Int(info.pixelSize.width))×\(Int(info.pixelSize.height))"
        return CardFootnote(
            symbol: hasText ? "text.viewfinder" : "photo",
            text: "\(size) · \(Self.bytes(info.byteCount))"
        )
    }

    private static func bytes(_ count: Int) -> String { Int64(count).formattedBytes }

    func card(_ clip: Clip, _ context: CardContext) -> AnyView {
        AnyView(ImageTileBody(clip: clip, shelf: context.shelf, thumbnails: context.thumbnails))
    }

    /// `nil` imageText means OCR has not run yet, not "no text": nil re-reads the row and waits; only `""` declines.
    func write(_ clip: Clip, to pasteboard: NSPasteboard, _ options: PasteOptions) async -> Bool {
        if options.plainOnly {
            let text = if let stamped = clip.imageText { stamped }
                       else { await options.awaitImageText?(clip.id) ?? "" }
            guard !text.isEmpty else { return false }
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return true
        }

        if options.variant?.id == Self.annotatedVariantID, let resolve = options.awaitAnnotated {
            guard let name = clip.blobFilename,
                  let flattened = await resolve(clip.id, name)
            else { return false }
            pasteboard.clearContents()
            pasteboard.setData(flattened, forType: .png)
            return true
        }

        if let optimization = options.optimization, let resolve = options.awaitCompressed {
            guard let name = clip.blobFilename,
                  let encoded = await resolve(clip.id, name, optimization)
            else { return false }
            pasteboard.clearContents()
            pasteboard.setData(encoded, forType: Self.pasteboardType(for: optimization.format))
            return true
        }

        guard let name = clip.blobFilename, let blobs = options.blobs,
              let data = await blobs.blobData(name)
        else { return false }
        pasteboard.clearContents()
        pasteboard.setData(data, forType: .init(Self.pasteboardType(forBlob: name)))
        return true
    }

    private static func pasteboardType(for format: ImageFormat) -> NSPasteboard.PasteboardType {
        switch format {
        case .jpeg: .init(UTType.jpeg.identifier)
        case .heic: .init(UTType.heic.identifier)
        case .webp: .init(UTType.webP.identifier)
        }
    }

    private static func pasteboardType(forBlob name: String) -> String {
        switch URL(fileURLWithPath: name).pathExtension.lowercased() {
        case "png": NSPasteboard.PasteboardType.png.rawValue
        case "tiff": NSPasteboard.PasteboardType.tiff.rawValue
        case "jpg": "public.jpeg"
        case "heic": "public.heic"
        default: NSPasteboard.PasteboardType.png.rawValue
        }
    }
}

// MARK: - Card

private struct ImageTileBody: View {
    let clip: Clip
    let shelf: ShelfSettings
    let thumbnails: ThumbnailCache?

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Token.Palette.slateSink
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: shelf.imageContentMode)
            }
        }
        .overlay(alignment: .bottom) {
            if shelf.imageScrimHeight > 0 {
                Token.Palette.tileScrim.frame(height: shelf.imageScrimHeight)
            }
        }
        // The annotated render replaces the picture behind an unchanged blob name, so the name alone is not the identity.
        .task(id: AnnotatedKey(
            name: clip.blobFilename, revision: thumbnails?.annotatedRevision(clip.blobFilename) ?? 0
        )) {
            guard let name = clip.blobFilename, let thumbnails else { return }
            if let hit = thumbnails.cached(name) {
                image = hit
            } else {
                image = await thumbnails.load(name)
            }
        }
    }

}
