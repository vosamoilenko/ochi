import Foundation
import OchiWire

enum Output {
    static func write(_ text: String, to handle: FileHandle = .standardOutput) {
        handle.write(Data(text.utf8))
    }

    static func line(_ text: String) {
        write(text + "\n")
    }

    static func error(_ text: String) {
        write("nclip: \(text)\n", to: .standardError)
    }

    static func table(_ clips: [WireClip]) -> String {
        guard !clips.isEmpty else { return "" }
        let indices = clips.map { "\($0.index)\($0.isFavorite ? "*" : "")" }
        let indexWidth = indices.map(\.count).max() ?? 1
        let kindWidth = clips.map(\.kind.count).max() ?? 4
        return zip(indices, clips)
            .map { index, clip in
                pad(index, to: indexWidth) + "  "
                    + pad(clip.kind, to: kindWidth) + "  "
                    + clip.preview
            }
            .joined(separator: "\n")
    }

    private static func pad(_ text: String, to width: Int) -> String {
        text + String(repeating: " ", count: max(0, width - text.count))
    }

    static func json(_ response: WireResponse) -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(response) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func jsonLine(_ clip: WireClip) -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(clip) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
