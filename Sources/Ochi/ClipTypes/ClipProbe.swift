import Foundation

protocol ClipProbe: Sendable {
    func payload(from snapshot: PasteboardSnapshot) -> ClipPayload?
}

extension ClipTypes {
    /// First match wins and the order is load-bearing: a Finder copy is files and text (`.file` leads),
    /// a Figma copy is PNG and hex (`.image` before `.color`), an RTF copy is RTF and text (`.text` last).
    static let probes: [any ClipProbe] = [
        FileProbe(),
        ImageProbe(),
        LinkProbe(),
        ColorProbe(),
        TextProbe()
    ]
}

// MARK: - The five

struct FileProbe: ClipProbe {
    func payload(from snapshot: PasteboardSnapshot) -> ClipPayload? {
        guard !snapshot.fileURLs.isEmpty else { return nil }
        return .file(
            names: snapshot.fileURLs.map(\.lastPathComponent),
            urls: snapshot.fileURLs,
            byteSize: snapshot.fileURLs.reduce(0) { $0 + Self.fileSize(of: $1) }
        )
    }

    /// Logical size: allocated size rounds up to the filesystem block, so a one-byte file showed 4 KB.
    private static func fileSize(of url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        return Int64(values?.fileSize ?? values?.totalFileAllocatedSize ?? 0)
    }
}

struct ImageProbe: ClipProbe {
    func payload(from snapshot: PasteboardSnapshot) -> ClipPayload? {
        guard let data = snapshot.imageData, let type = snapshot.imageType else { return nil }
        return .image(data: data, type: type)
    }
}

struct LinkProbe: ClipProbe {
    func payload(from snapshot: PasteboardSnapshot) -> ClipPayload? {
        guard let text = snapshot.trimmedText, let url = LinkParser.url(from: text) else {
            return nil
        }
        return .link(url: url)
    }
}

struct ColorProbe: ClipProbe {
    func payload(from snapshot: PasteboardSnapshot) -> ClipPayload? {
        guard let text = snapshot.trimmedText else { return nil }
        if let hex = ColorParser.hex(from: text) { return .color(hex: hex) }
        // Gated hard inside `palette(from:)` because this probe runs ahead of `TextProbe`.
        guard let palette = ColorParser.palette(from: text) else { return nil }
        return .color(hex: palette[0].hex, source: text)
    }
}

struct TextProbe: ClipProbe {
    func payload(from snapshot: PasteboardSnapshot) -> ClipPayload? {
        guard let text = snapshot.trimmedText, !text.isEmpty else { return nil }
        return .text(text)
    }
}
