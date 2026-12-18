import Foundation

public enum ShrinkCommand {
    public static let usage = "--shrink <src> [dst] [small|medium|large|0|1|2]"

    public struct Result: Equatable, Sendable {
        public let status: Int32
        public let output: String
        public let error: String
    }

    public static func run(_ args: [String]) -> Result {
        guard (1...3).contains(args.count) else { return Result(status: 2, output: "", error: "Usage: " + usage) }
        let src = URL(fileURLWithPath: args[0])
        let dst: URL
        let preset: Preset
        if args.count == 1 {
            dst = Shrink.shrunkSiblingURL(for: src)
            preset = .current
        } else if args.count == 2, let parsed = Preset.parse(args[1]), !args[1].contains("."), !args[1].contains("/") {
            dst = Shrink.shrunkSiblingURL(for: src)
            preset = parsed
        } else {
            dst = URL(fileURLWithPath: args[1])
            if args.count == 3 {
                guard let parsed = Preset.parse(args[2]) else {
                    return Result(
                        status: 2, output: "",
                        error: "Unknown preset '\(args[2])'. Expected small, medium, large, or 0..2.")
                }
                preset = parsed
            } else {
                preset = .current
            }
        }
        do {
            let before = Shrink.fileSize(src)
            try Shrink.file(src, to: dst, preset: preset)
            Shrink.markProcessed(dst, tag: preset.id)
            return Result(
                status: 0, output: "\(dst.path): \(Shrink.savingsSummary(before: before, after: Shrink.fileSize(dst)))",
                error: "")
        } catch {
            return Result(status: 1, output: "", error: "\(error)")
        }
    }
}
