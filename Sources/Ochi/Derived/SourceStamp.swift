import Foundation

/// FNV-1a, not `Hasher`: `Hasher` is seeded per process.
/// Only the length and the leading and trailing 512 bytes are folded; an edit preserving all three is not detected.
struct SourceStamp: Hashable, Sendable {
    let bytes: Int
    let digest: UInt64

    static let empty = SourceStamp(bytes: 0, digest: offsetBasis)

    private static let window = 512

    private static let offsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    private static let prime: UInt64 = 0x0000_0100_0000_01b3

    private init(bytes: Int, digest: UInt64) {
        self.bytes = bytes
        self.digest = digest
    }

    init(_ text: String?) {
        guard let text, !text.isEmpty else {
            self = .empty
            return
        }
        let utf8 = text.utf8
        let count = utf8.count
        var digest = Self.offsetBasis
        if count <= Self.window * 2 {
            for byte in utf8 { digest = Self.fold(digest, byte) }
        } else {
            for byte in utf8.prefix(Self.window) { digest = Self.fold(digest, byte) }
            for byte in utf8.suffix(Self.window) { digest = Self.fold(digest, byte) }
        }
        self.bytes = count
        self.digest = digest
    }

    private static func fold(_ hash: UInt64, _ byte: UInt8) -> UInt64 {
        (hash ^ UInt64(byte)) &* prime
    }
}
