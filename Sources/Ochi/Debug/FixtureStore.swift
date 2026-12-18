import AppKit
import Foundation

enum FixtureStore {
    private static var refinerKeys: [String] {
        ClipTypes.refiners(blobs: nil, code: CodeSettings()).map(\.key)
    }

    static func seed(
        into store: ClipStore,
        blobs: BlobStore?,
        root: URL,
        now: Date = Date(),
        copies: Int = 1
    ) async throws {
        guard try await store.records().isEmpty else { return }

        for copy in 0..<max(copies, 1) {
            for row in rows(root: root, now: now, copy: copy) {
                let blobFilename = try await blobName(for: row.payload, blobs: blobs)
                try await store.upsert(
                    row.payload,
                    source: row.source,
                    blobFilename: blobFilename,
                    now: row.date
                )
            }
        }

        try await attachDetails(store: store, blobs: blobs, now: now, copies: max(copies, 1))
        if !DebugOptions.seedLeavesBacklog {
            try await stampEverything(store: store, now: now)
        }
        try await favorite(store: store)
    }

    // MARK: - The rows

    private static func rows(root: URL, now: Date, copy: Int = 0) -> [(payload: ClipPayload, source: String, date: Date)] {
        let files = fileCardPaths(root: root, copy: copy)
        let entries: [(ClipPayload, String, Int)] = [
            (.text(Strings.sentence(copy)), "com.apple.Notes", 4),
            (.link(url: Strings.link(copy)), "com.apple.Safari", 19),
            (.color(hex: Strings.color(copy)), "com.figma.Desktop", 47),
            (.color(hex: "#DF3000", source: Strings.gradient(copy)), "com.figma.Desktop", 63),
            (.image(data: swatchPNG(red: 0x3B, green: 0x82, blue: Strings.swatchBlue(copy)), type: "public.png"), "com.apple.Preview", 152),
            (.text(Strings.code(copy)), "com.microsoft.VSCode", 310),
            (
                .file(
                    names: files.map(\.lastPathComponent),
                    urls: files,
                    byteSize: byteSize(of: files)
                ),
                "com.apple.finder",
                425
            ),
            (.text(Strings.address(copy)), "com.apple.Safari", 1_655)
        ]
        let copyOffset = Double(copy) * 24 * 3_600
        return entries.map { ($0.0, $0.1, now.addingTimeInterval(-Double($0.2) * 60 - copyOffset)) }
    }

    private enum Strings {
        private static let sentenceBase = """
        Remember to ask whether the card is answering the question you actually had, \
        or only the one that was easy to answer.
        """
        static func sentence(_ copy: Int) -> String {
            copy == 0 ? sentenceBase : "\(sentenceBase) (\(copy))"
        }

        static func link(_ copy: Int) -> String {
            let base = "https://example.com/blog/the-shelf-is-the-product"
            return copy == 0 ? base : "\(base)-\(copy)"
        }

        static func color(_ copy: Int) -> String {
            copy == 0 ? "#4F46E5" : String(format: "#%02X46E5", (0x4F + copy * 7) % 256)
        }

        static func gradient(_ copy: Int) -> String {
            let tail = copy == 0 ? "#3A0005" : String(format: "#%02X0005", (0x3A + copy * 9) % 256)
            return "background: linear-gradient(90deg, #DF3000 0%, #FF9125 17%, #DAD99A 33%, "
                + "#72E0E8 50%, #14A3D6 67%, #004373 83%, \(tail) 100%);"
        }

        static func swatchBlue(_ copy: Int) -> UInt8 {
            copy == 0 ? 0xF6 : UInt8((0xF6 + copy * 5) % 256)
        }

        static func address(_ copy: Int) -> String {
            "\(1 + copy) Infinite Loop, Cupertino, CA 95014"
        }
        static let imageText = """
        Build Settings
        Deployment Target    15.0
        Swift Language Version    6
        """
        static func code(_ copy: Int) -> String {
            copy == 0 ? codeBase : "\(codeBase)\n// variant \(copy)"
        }

        private static let codeBase = """
        func card(for clip: Clip, in context: CardContext) -> some View {
            guard let color = clip.color else { return AnyView(TextTileBody(clip)) }
            return AnyView(ColorTileBody(color, context: context))
        }
        """
    }

    // MARK: - Details

    private static func attachDetails(store: ClipStore, blobs: BlobStore?, now: Date, copies: Int) async throws {
        let records = try await store.records()
        func id(matching text: String) -> UUID? {
            records.first { $0.previewText == text }?.id
        }

        for copy in 0..<copies {
            if let id = id(matching: Strings.code(copy)) {
                try await store.apply(
                    ClipPatch(id: id, kind: .code, detail: .code(language: "swift")),
                    key: CodeDetectRefiner.stampKey,
                    claimed: [.text],
                    now: now
                )
            }

            if let id = id(matching: Strings.address(copy)) {
                let resolved = ResolvedAddress(
                    title: "Apple Park",
                    subtitle: "Cupertino, California",
                    latitude: 37.334_9,
                    longitude: -122.008_9
                )
                try await store.apply(
                    ClipPatch(id: id, kind: .address, detail: .address(resolved)),
                    key: AddressGeocodeRefiner.stampKey,
                    claimed: [.text],
                    now: now
                )
            }
        }

        for record in records where record.kind == .link {
            let preview = LinkPreview(
                title: "The shelf is the product",
                siteName: "example.com",
                summary: "A clipboard history is only worth opening if the card answers the "
                    + "question before you have to read the text.",
                imageFilename: try await blobs?.store(imageData: swatchPNG(red: 0xF9, green: 0x73, blue: 0x16), type: "public.png"),
                iconFilename: try await blobs?.store(imageData: swatchPNG(red: 0x8B, green: 0x5C, blue: 0xF6), type: "public.png")
            )
            try await store.apply(
                ClipPatch(id: record.id, kind: nil, detail: .link(preview)),
                key: LinkUnfurlRefiner.stampKey,
                claimed: [.link],
                now: now
            )
        }

        for record in records where record.kind == .image {
            try await store.apply(
                ClipPatch(id: record.id, kind: nil, detail: .imageText(Strings.imageText)),
                key: ImageTextRefiner.stampKey,
                claimed: [.image],
                now: now
            )
        }
    }

    private static func stampEverything(store: ClipStore, now: Date) async throws {
        for record in try await store.records() {
            for key in refinerKeys where !record.isRefined(by: key) {
                try await store.apply(
                    ClipPatch(id: record.id, kind: nil, detail: nil),
                    key: key,
                    claimed: [],
                    now: now
                )
            }
        }
    }

    private static func favorite(store: ClipStore) async throws {
        let newestFirst = try await store.records().sorted { $0.createdAt > $1.createdAt }
        for kind in [ClipKind.color, .image] {
            guard let record = newestFirst.first(where: { $0.kind == kind }) else { continue }
            try await store.setFavorite(record.id, true)
        }
    }

    // MARK: - Bytes on disk

    private static func blobName(for payload: ClipPayload, blobs: BlobStore?) async throws -> String? {
        guard case let .image(data, type) = payload, let blobs else { return nil }
        return try await blobs.store(imageData: data, type: type)
    }

    private static func fileCardPaths(root: URL, copy: Int = 0) -> [URL] {
        let directory = root.appending(path: "files", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func name(_ stem: String, _ extension: String) -> String {
            copy == 0 ? "\(stem).\(`extension`)" : "\(stem)-\(copy).\(`extension`)"
        }
        let contents = [
            (name("quarterly-report", "pdf"), Data(repeating: 0x25, count: 184_320)),
            (name("shelf-mock@2x", "png"), swatchPNG(red: 0x22, green: 0xC5, blue: 0x5E))
        ]
        return contents.compactMap { name, data in
            let url = directory.appending(path: name)
            do {
                try data.write(to: url, options: .atomic)
                return url
            } catch {
                NSLog("FixtureStore: could not write \(name) — \(error)")
                return nil
            }
        }
    }

    private static func byteSize(of urls: [URL]) -> Int64 {
        urls.reduce(into: Int64(0)) { total, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
    }

    /// Pixels are written to a buffer: `NSImage.lockFocus` needs a main-thread graphics context and segfaults inside the launch `Task`.
    private static func swatchPNG(
        red: UInt8,
        green: UInt8,
        blue: UInt8,
        width: Int = 640,
        height: Int = 400
    ) -> Data {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
        ), let pixels = bitmap.bitmapData else { return Data() }

        let band = Int(Double(height) * 0.38)...Int(Double(height) * 0.62)
        func lighten(_ value: UInt8) -> UInt8 { UInt8(min(255, Int(value) + 70)) }
        for y in 0..<height {
            let inBand = band.contains(y)
            for x in 0..<width {
                let offset = (y * width + x) * 4
                pixels[offset] = inBand ? lighten(red) : red
                pixels[offset + 1] = inBand ? lighten(green) : green
                pixels[offset + 2] = inBand ? lighten(blue) : blue
                pixels[offset + 3] = 255
            }
        }

        guard let png = bitmap.representation(using: .png, properties: [:]) else { return Data() }
        return png
    }
}
