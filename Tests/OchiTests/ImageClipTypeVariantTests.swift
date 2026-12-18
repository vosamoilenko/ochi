import AnnotationCore
import AnnotationTools
import AppKit
import Foundation
import Testing

@testable import Ochi

/// `.serialized` because the variant tests set `Preferences.shared.imageOptimizations`, which has
/// no override seam.
@MainActor
@Suite(.serialized)
struct ImageClipTypeVariantTests {
    private func clip(blob: String? = "shot.png", text: String? = nil) -> Clip {
        Clip(
            id: UUID(),
            kind: .image,
            createdAt: Date(timeIntervalSince1970: 10),
            isFavorite: false,
            sourceBundleID: "com.apple.Preview",
            blobFilename: blob,
            imageText: text
        )
    }

    private let jpeg = ImageOptimization(format: .jpeg, quality: 0.8)
    private let heic = ImageOptimization(format: .heic, quality: 0.5)
    private let webp = ImageOptimization(format: .webp, quality: 0.7)

    /// Set and restored with no suspension in between: this is shared main-actor state and another
    /// suite must not observe it.
    private func withOptimizations<T>(_ rows: [ImageOptimization], _ body: () -> T) -> T {
        let saved = Preferences.shared.imageOptimizations
        Preferences.shared.imageOptimizations = rows
        defer { Preferences.shared.imageOptimizations = saved }
        return body()
    }

    private func context(
        variant: ClipVariant?, compression: ImageCompressionService.State? = nil
    ) -> CardContext {
        CardContext(
            shelf: ShelfSettings(),
            thumbnails: nil,
            variant: { _ in variant },
            colorFormat: { _ in .hex },
            colorText: { _ in "" },
            translation: { _ in nil },
            compression: { _ in compression },
            isPointingAtFormatLabel: false,
            onFormatLabelHover: { _ in }
        )
    }

    // MARK: What a picture offers

    @Test func variantsAreOriginalThenTheConfiguredRowsInOrder() {
        let picture = clip()
        let labels = withOptimizations([heic, jpeg]) {
            ImageClipType().variants(for: picture).map(\.label)
        }
        #expect(labels == ["Original", "HEIC", "JPEG"])

        let reversed = withOptimizations([jpeg, heic]) {
            ImageClipType().variants(for: picture).map(\.label)
        }
        #expect(reversed == ["Original", "JPEG", "HEIC"])
    }

    @Test func eachRowIsOfferedUnderItsOwnId() {
        let ids = withOptimizations([jpeg, heic]) {
            ImageClipType().variants(for: clip()).map(\.id)
        }
        #expect(ids == [ImageClipType.originalVariantID, jpeg.variantID, heic.variantID])
        #expect(ImageOptimization.optimizationID(for: ImageClipType.originalVariantID) == nil)
    }

    @Test func noConfiguredRowsMeansNoVariants() {
        #expect(withOptimizations([]) { ImageClipType().variants(for: clip()).isEmpty })
    }

    @Test func aClipWithNoBlobOffersNoVariants() {
        #expect(withOptimizations([jpeg]) {
            ImageClipType().variants(for: clip(blob: nil)).isEmpty
        })
    }

    /// Asserted against the locator: `cwebp` presence is a property of the machine, and
    /// `CwebpLocator.url` is a `static let` with no seam.
    @Test func webPRowsSurviveExactlyWhenCwebpDoes() {
        let labels = withOptimizations([jpeg, webp, heic]) {
            ImageClipType().variants(for: clip()).map(\.label)
        }
        if CwebpLocator.isAvailable {
            #expect(labels == ["Original", "JPEG", "WebP", "HEIC"])
        } else {
            #expect(labels == ["Original", "JPEG", "HEIC"])
        }
    }

    @Test func aWebPOnlyListWithoutCwebpOffersNothing() {
        let labels = withOptimizations([webp]) {
            ImageClipType().variants(for: clip()).map(\.label)
        }
        #expect(labels == (CwebpLocator.isAvailable ? ["Original", "WebP"] : []))
    }

    // MARK: Which row a variant names

    @Test func aVariantResolvesBackToItsConfiguredRow() {
        withOptimizations([jpeg, heic]) {
            let variants = ImageClipType().variants(for: clip())
            #expect(ImageClipType.optimization(for: variants[1]) == jpeg)
            #expect(ImageClipType.optimization(for: variants[2]) == heic)
        }
    }

    @Test func originalAndStaleAndForeignVariantsNameNoRow() {
        withOptimizations([jpeg]) {
            #expect(ImageClipType.optimization(for: nil) == nil)
            #expect(
                ImageClipType.optimization(
                    for: ClipVariant(id: ImageClipType.originalVariantID, label: "Original")
                ) == nil
            )
            #expect(
                ImageClipType.optimization(for: ClipVariant(id: "hex", label: "Hex")) == nil
            )
            #expect(
                ImageClipType.optimization(
                    for: ClipVariant(id: heic.variantID, label: "HEIC")
                ) == nil
            )
        }
    }

    // MARK: The footnote

    @Test func aSteppedFootnoteIsTheFormatAndTheResultingSize() {
        withOptimizations([jpeg]) {
            let variant = ClipVariant(id: jpeg.variantID, label: "JPEG")
            let done = ImageCompressionService.State.done(Data(count: 640_000))

            #expect(
                ImageClipType().footnote(clip(), context(variant: variant, compression: done))
                    == CardFootnote(
                        symbol: "arrow.down.right.and.arrow.up.left",
                        text: "JPEG · \(Int64(640_000).formattedBytes)"
                    )
            )
            for pending in [ImageCompressionService.State.running, .failed] {
                #expect(
                    ImageClipType()
                        .footnote(clip(), context(variant: variant, compression: pending))?.text
                        == "JPEG · …"
                )
            }
        }
    }

    @Test func theOcrSymbolOutranksTheCompressionOne() {
        withOptimizations([jpeg]) {
            let variant = ClipVariant(id: jpeg.variantID, label: "JPEG")
            let footnote = ImageClipType().footnote(
                clip(text: "hello"),
                context(variant: variant, compression: .done(Data(count: 10)))
            )
            #expect(footnote?.symbol == "text.viewfinder")
        }
    }

    @Test func anUnreadOriginalIsTheCardThatExistedBefore() {
        withOptimizations([jpeg]) {
            let original = ClipVariant(id: ImageClipType.originalVariantID, label: "Original")
            #expect(ImageClipType().footnote(clip(), context(variant: original)) == nil)
            #expect(
                ImageClipType().footnote(clip(text: "hello"), context(variant: original))
                    == CardFootnote(symbol: "text.viewfinder")
            )
        }
    }

    // MARK: The paste

    /// A named pasteboard, never `.general`: these run alongside a real clipboard.
    private struct Board: @unchecked Sendable {
        let pasteboard: NSPasteboard

        init(_ name: String) {
            pasteboard = NSPasteboard(name: .init("NotchClipboardTests.\(name)"))
            pasteboard.clearContents()
        }
    }

    @Test func aPendingCompressionDeclinesThePaste() async {
        let board = Board("compress-pending")
        let wrote = await ImageClipType().write(
            clip(), to: board.pasteboard,
            PasteOptions(
                plainOnly: false,
                variant: ClipVariant(id: jpeg.variantID, label: "JPEG"),
                optimization: jpeg,
                awaitCompressed: { _, _, _ in nil }
            )
        )

        #expect(wrote == false)
        #expect(board.pasteboard.types?.isEmpty != false)
    }

    @Test func aSteppedVariantWithNoResolverDoesNotReachTheCompressedPath() async {
        let board = Board("compress-no-resolver")
        let wrote = await ImageClipType().write(
            clip(), to: board.pasteboard,
            PasteOptions(plainOnly: false, optimization: jpeg)
        )

        #expect(wrote == false)
    }

    @Test func resolvedBytesArePastedUnderTheFormatsType() async throws {
        let board = Board("compress-done")
        let encoded = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let wrote = await ImageClipType().write(
            clip(), to: board.pasteboard,
            PasteOptions(
                plainOnly: false,
                variant: ClipVariant(id: jpeg.variantID, label: "JPEG"),
                optimization: jpeg,
                awaitCompressed: { _, _, _ in encoded }
            )
        )

        #expect(wrote)
        #expect(board.pasteboard.data(forType: .init("public.jpeg")) == encoded)
    }

    @Test func aBloblessClipDeclinesBeforeTheResolver() async {
        let board = Board("compress-blobless")
        let calls = Counter()
        let wrote = await ImageClipType().write(
            clip(blob: nil), to: board.pasteboard,
            PasteOptions(
                plainOnly: false,
                optimization: jpeg,
                awaitCompressed: { _, _, _ in
                    calls.bump()
                    return Data([1, 2, 3])
                }
            )
        )

        #expect(wrote == false)
        #expect(calls.count == 0)
    }

    // MARK: - The annotated variant

    /// Filed on the shared render service and removed with no suspension in between, so another
    /// suite never observes the layer.
    private func withLayer<T>(_ clip: Clip, items: Int, _ body: () -> T) -> T {
        let service = AnnotationRenderService.shared
        let doc = Doc(
            canvasSize: CGSize(width: 400, height: 300),
            items: (0..<items).map {
                Item(tool: .badge, style: .preset(for: .badge), points: [.zero], number: $0 + 1)
            }
        )
        service.setDoc(doc, clip: clip)
        defer { service.setDoc(nil, clip: clip) }
        return body()
    }

    @Test func aLayerAddsAVariantEvenWithNoOptimizationsConfigured() {
        let picture = clip()
        withOptimizations([]) {
            #expect(ImageClipType().variants(for: picture).isEmpty)
            withLayer(picture, items: 2) {
                let ids = ImageClipType().variants(for: picture).map(\.id)
                #expect(ids == [ImageClipType.annotatedVariantID, ImageClipType.originalVariantID])
            }
        }
    }

    @Test func theAnnotatedReadingIsTheDefault() {
        let picture = clip()
        withOptimizations([jpeg]) {
            #expect(ImageClipType().defaultVariant(for: picture)?.id
                == ImageClipType.originalVariantID)
            withLayer(picture, items: 1) {
                #expect(ImageClipType().defaultVariant(for: picture)?.id
                    == ImageClipType.annotatedVariantID)
            }
        }
    }

    @Test func theOriginalAndTheCompressionsStayReachable() {
        let picture = clip()
        withOptimizations([jpeg, heic]) {
            withLayer(picture, items: 1) {
                let ids = ImageClipType().variants(for: picture).map(\.id)
                #expect(ids == [
                    ImageClipType.annotatedVariantID,
                    ImageClipType.originalVariantID,
                    jpeg.variantID,
                    heic.variantID
                ])
            }
        }
    }

    @Test func anUnannotatedClipOffersNoAnnotatedVariant() {
        withOptimizations([jpeg]) {
            let ids = ImageClipType().variants(for: clip()).map(\.id)
            #expect(!ids.contains(ImageClipType.annotatedVariantID))
        }
    }

    @Test func aPendingRenderDeclinesRatherThanPastingTheOriginal() async {
        let board = Board("annotated-pending")
        let wrote = await ImageClipType().write(
            clip(), to: board.pasteboard,
            PasteOptions(
                plainOnly: false,
                variant: ClipVariant(id: ImageClipType.annotatedVariantID, label: "Annotated"),
                awaitAnnotated: { _, _ in nil }
            )
        )

        #expect(wrote == false)
    }

    @Test func aFlattenedRenderIsPastedAsPNG() async {
        let board = Board("annotated-done")
        let flattened = Data([0x89, 0x50, 0x4E, 0x47])
        let wrote = await ImageClipType().write(
            clip(), to: board.pasteboard,
            PasteOptions(
                plainOnly: false,
                variant: ClipVariant(id: ImageClipType.annotatedVariantID, label: "Annotated"),
                awaitAnnotated: { _, _ in flattened }
            )
        )

        #expect(wrote)
        #expect(board.pasteboard.data(forType: .png) == flattened)
    }

    @Test func theFootnoteCountsTheItemsOnTheLayer() {
        let picture = clip()
        let context = CardContext(
            shelf: ShelfSettings(),
            thumbnails: nil,
            variant: { _ in nil },
            colorFormat: { _ in .hex },
            colorText: { _ in "" },
            translation: { _ in nil },
            annotationCount: { _ in 4 },
            isPointingAtFormatLabel: false,
            onFormatLabelHover: { _ in },
            onSecretBandHover: { _ in }
        )

        let footnote = ImageClipType().footnote(picture, context)
        #expect(footnote?.text == "4")
    }

    private final class Counter: @unchecked Sendable {
        private(set) var count = 0
        func bump() { count += 1 }
    }
}
