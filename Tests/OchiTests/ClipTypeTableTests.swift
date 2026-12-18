import AppKit
import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite struct ClipTypeTableTests {
    // MARK: Fixtures

    private static func clip(_ kind: ClipKind, blobFilename: String? = nil, paths: [String]? = nil) -> Clip {
        var clip = Clip(
            id: UUID(),
            kind: kind,
            createdAt: Date(timeIntervalSince1970: 0),
            isFavorite: false,
            sourceBundleID: "com.apple.finder"
        )
        switch kind {
        case .text: clip.text = "just some prose"
        case .code:
            clip.text = "let x = 1"
            clip.codeLanguage = "swift"
        case .address:
            clip.text = "1 Infinite Loop, Cupertino"
            clip.addressTitle = "Apple Park"
            clip.addressSubtitle = "Cupertino, CA"
            clip.latitude = 37.3349
            clip.longitude = -122.0090
        case .link:
            clip.text = "https://example.com/blog/a-post"
            clip.linkTitle = "A Post"
            clip.linkSiteName = "Example Blog"
        case .image:
            clip.blobFilename = blobFilename
        case .color:
            clip.colorHex = "#4F46E5"
            clip.color = .init(hexString: "#4F46E5")
        case .file:
            let paths = paths ?? ["/tmp/note.txt"]
            clip.filePaths = paths
            clip.fileName = paths.first.map { URL(fileURLWithPath: $0).lastPathComponent }
        }
        return clip
    }

    private static var context: CardContext { context(variant: nil) }

    private static func context(
        variant: ClipVariant? = nil,
        translation: TranslationService.State? = nil
    ) -> CardContext {
        CardContext(
            shelf: ShelfSettings(),
            thumbnails: nil,
            variant: { _ in variant },
            colorFormat: { _ in .hex },
            colorText: { $0.colorHex ?? "" },
            translation: { _ in translation },
            isPointingAtFormatLabel: false,
            onFormatLabelHover: { _ in }
        )
    }

    /// Never `.general`: these run alongside a real clipboard.
    private func scratchPasteboard() -> NSPasteboard {
        NSPasteboard(name: .init(rawValue: "NotchClipboardTests-\(UUID().uuidString)"))
    }

    // MARK: The table

    @Test func everyKindHasATooltipAndALabel() {
        for kind in ClipKind.allCases {
            let type = kind.type
            let clip = Self.clip(kind)
            #expect(!type.helpText(clip, Self.context).isEmpty, "\(kind) has no help text")
            #expect(
                !type.accessibilityLabel(clip, Self.context).isEmpty,
                "\(kind) has no accessibility label"
            )
            #expect(type.accessibilityLabel(clip, Self.context).hasPrefix(type.name))
        }
    }

    @Test func everyKindHasAPositiveWidth() {
        let shelf = ShelfSettings()
        for kind in ClipKind.allCases {
            #expect(kind.type.width(in: shelf, imageAspect: nil) > 0, "\(kind) has no width")
        }
        #expect(ClipKind.text.type.width(in: shelf, imageAspect: nil) == shelf.textCardWidth)
        for kind in ClipKind.allCases where kind != .text {
            #expect(kind.type.width(in: shelf, imageAspect: nil) == shelf.cardWidth)
        }
    }

    // MARK: Filters

    @Test func everyKindFilesUnderARealChip() {
        for kind in ClipKind.allCases {
            let family = kind.type.filterFamily
            #expect(family != .recent && family != .favorites, "\(kind) claims a non-family chip")
            #expect(ClipFilter.allCases.contains(family))
        }
    }

    @Test func textCodeAndAddressShareOneChip() {
        for kind in [ClipKind.text, .code, .address] {
            #expect(kind.type.filterFamily == .text)
        }
    }

    @Test func aClipMatchesItsFamilyAndRecentOnly() {
        for kind in ClipKind.allCases {
            let clip = Self.clip(kind)
            let expected: Set<ClipFilter> = [.recent, kind.type.filterFamily]
            let actual = Set(ClipFilter.allCases.filter { $0.matches(clip) })
            #expect(actual == expected, "\(kind) matches \(actual)")
        }
    }

    // MARK: Pasteboard

    @Test func everyKindWritesSomething() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-cliptypes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let blobs = try BlobStore(root: root)
        let png = try #require(TestImage.png())
        let blobName = try await blobs.store(imageData: png, type: "public.png")

        let file = root.appending(path: "note.txt")
        try Data("hi".utf8).write(to: file)

        let options = PasteOptions(plainOnly: false, colorFormat: .hex, blobs: blobs)

        for kind in ClipKind.allCases {
            let clip = Self.clip(kind, blobFilename: blobName, paths: [file.path])
            let pasteboard = scratchPasteboard()
            let wrote = await kind.type.write(clip, to: pasteboard, options)
            #expect(wrote, "\(kind) wrote nothing")

            switch kind {
            case .text, .code, .address, .link, .color:
                let string = pasteboard.string(forType: .string)
                #expect(string?.isEmpty == false, "\(kind) wrote no string")
            case .file:
                let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
                #expect(urls?.isEmpty == false, "file wrote no URLs")
            case .image:
                #expect(pasteboard.data(forType: .png) == png)
            }
        }
    }

    @Test func anEmptyClipWritesNothing() async {
        let options = PasteOptions(plainOnly: false, colorFormat: .hex, blobs: nil)
        for kind in ClipKind.allCases {
            var clip = Self.clip(kind)
            clip.text = nil
            clip.colorHex = nil
            clip.filePaths = nil
            clip.blobFilename = nil
            #expect(
                await kind.type.write(clip, to: scratchPasteboard(), options) == false,
                "\(kind) claimed to write an empty clip"
            )
        }
    }

    @Test func plainOnlyOnAnImageWritesItsText() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-imagetext-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let blobs = try BlobStore(root: root)
        let png = try #require(TestImage.png())
        let blobName = try await blobs.store(imageData: png, type: "public.png")

        var clip = Self.clip(.image, blobFilename: blobName)
        clip.imageText = "TOTAL  $42.00"

        let plain = scratchPasteboard()
        #expect(await ClipKind.image.type.write(
            clip, to: plain, PasteOptions(plainOnly: true, colorFormat: .hex, blobs: blobs)
        ))
        #expect(plain.string(forType: .string) == "TOTAL  $42.00")
        #expect(plain.data(forType: .png) == nil)

        let rich = scratchPasteboard()
        #expect(await ClipKind.image.type.write(
            clip, to: rich, PasteOptions(plainOnly: false, colorFormat: .hex, blobs: blobs)
        ))
        #expect(rich.data(forType: .png) == png)
    }

    @Test func anImageWithNoTextRefusesToWriteAnEmptyString() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-notext-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let blobs = try BlobStore(root: root)
        let png = try #require(TestImage.png())
        let blobName = try await blobs.store(imageData: png, type: "public.png")
        let options = PasteOptions(plainOnly: true, colorFormat: .hex, blobs: blobs)

        for text in [nil, ""] as [String?] {
            var clip = Self.clip(.image, blobFilename: blobName)
            clip.imageText = text
            let pasteboard = scratchPasteboard()
            #expect(
                await ClipKind.image.type.write(clip, to: pasteboard, options) == false,
                "imageText \(String(describing: text)) claimed to write something"
            )
            #expect(pasteboard.string(forType: .string) == nil)
        }
    }

    @Test func plainOnlyDropsALinksURLType() async {
        let clip = Self.clip(.link)
        let rich = scratchPasteboard()
        _ = await ClipKind.link.type.write(
            clip, to: rich, PasteOptions(plainOnly: false, colorFormat: .hex, blobs: nil)
        )
        #expect(rich.string(forType: .URL) != nil)

        let plain = scratchPasteboard()
        _ = await ClipKind.link.type.write(
            clip, to: plain, PasteOptions(plainOnly: true, colorFormat: .hex, blobs: nil)
        )
        #expect(plain.string(forType: .URL) == nil)
        #expect(plain.string(forType: .string) == clip.linkURL)
    }
}
