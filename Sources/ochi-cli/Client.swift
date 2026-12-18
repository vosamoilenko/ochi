import Darwin
import Foundation
import OchiWire

final class Client {
    enum Failure: Error {
        case notRunning
        case closed
        case malformed(String)
    }

    private let descriptor: Int32
    /// One `read` can return more than one line, so the remainder is kept between calls.
    private var pending = Data()

    init(path: String) throws {
        guard var address = WirePaths.address(for: path) else {
            throw Failure.malformed("socket path is too long: \(path)")
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure.notRunning }
        // SO_NOSIGPIPE per socket, not `signal(SIGPIPE, SIG_IGN)`: stdout keeps the default so `nclip watch | head -1` exits quietly.
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, WirePaths.addressSize)
            }
        }
        guard connected == 0 else {
            close(descriptor)
            throw Failure.notRunning
        }
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    func send(_ request: WireRequest) throws {
        let line = try WireCoding.encode(WireRequest.Envelope(request: request))
        try line.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let wrote = write(descriptor, buffer.baseAddress! + sent, buffer.count - sent)
                // EINTR is a signal mid-write (e.g. SIGWINCH), not the peer closing.
                if wrote < 0, errno == EINTR { continue }
                guard wrote > 0 else { throw Failure.closed }
                sent += wrote
            }
        }
    }

    func receive() throws -> WireResponse {
        while true {
            if let newline = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[pending.startIndex..<newline])
                pending = Data(pending[pending.index(after: newline)...])
                guard !line.isEmpty else { continue }
                guard let envelope = try? WireCoding.decode(WireResponse.Envelope.self, from: line)
                else {
                    throw Failure.malformed(
                        "NotchClipboard sent a reply nclip could not read: \(String(decoding: line, as: UTF8.self))"
                    )
                }
                guard envelope.version == WireVersion.current else {
                    return .error(
                        WireError(
                            code: .versionMismatch,
                            message: "the app speaks wire \(envelope.version), this nclip speaks "
                                + "\(WireVersion.current) — they ship together, so this nclip is a stale symlink"
                        )
                    )
                }
                return envelope.response
            }
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            let count = read(descriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw Failure.closed }
            pending.append(contentsOf: chunk[0..<count])
        }
    }
}
