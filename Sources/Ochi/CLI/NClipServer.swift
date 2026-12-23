import Darwin
import Foundation
import OchiWire
import os

/// Threads, not tasks, for the reads: `accept` and `read` block for the app's idle life,
/// and a blocked cooperative-pool thread is lost to the whole process.
actor NClipServer {
    private let answer: @Sendable (WireRequest) async -> WireResponse

    private var listener: Int32 = -1
    private var wake: Int32 = -1
    private var path: String?
    private var watchers: Set<Int32> = []
    private nonisolated let open = OSAllocatedUnfairLock(initialState: 0)
    private nonisolated let ioQueue = DispatchQueue(
        label: "com.ochi.nclip.io",
        qos: .userInteractive,
        attributes: .concurrent
    )

    static let maxRequestBytes = 4 * 1024 * 1024
    static let maxConnections = 32
    static let maxWatchers = 32

    init(answer: @escaping @Sendable (WireRequest) async -> WireResponse) {
        self.answer = answer
    }

    // MARK: Lifecycle

    @discardableResult
    func start(at url: URL = WirePaths.socketURL()) -> Bool {
        guard listener < 0 else { return true }
        let path = url.path
        guard var address = WirePaths.address(for: path) else {
            NSLog("NClipServer: socket path is too long for sockaddr_un — \(path)")
            return false
        }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        // A socket file left by a killed run makes `bind` fail with `EADDRINUSE`.
        unlink(path)

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            NSLog("NClipServer: could not open a socket — errno \(errno)")
            return false
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, WirePaths.addressSize)
            }
        }
        guard bound == 0, listen(descriptor, 128) == 0 else {
            NSLog("NClipServer: could not bind \(path) — errno \(errno)")
            close(descriptor)
            return false
        }
        // chmod after `bind`, not `umask`: `umask` is process-global and stripped the execute bit from directories
        // other threads created at the same time (tests failed with `EACCES`).
        guard chmod(path, 0o600) == 0 else {
            NSLog("NClipServer: could not make \(path) owner-only — errno \(errno)")
            close(descriptor)
            unlink(path)
            return false
        }

        var pair: [Int32] = [-1, -1]
        guard pipe(&pair) == 0 else {
            NSLog("NClipServer: could not open the wake pipe — errno \(errno)")
            close(descriptor)
            return false
        }

        wake = pair[1]
        listener = descriptor
        self.path = path
        accept(on: descriptor, wake: pair[0])
        return true
    }

    /// Does not close the listener: a closed fd number is reused at once, so the parked `accept` could accept
    /// another socket's connection. It rings the wake pipe; `accept(on:wake:)` closes the listener on its way out.
    func stop() {
        for watcher in watchers { close(watcher) }
        watchers = []
        if wake >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(wake, &byte, 1)
            close(wake)
            wake = -1
        }
        listener = -1
        if let path { unlink(path) }
        path = nil
    }

    var isRunning: Bool { listener >= 0 }

    var boundPath: String? { path }

    // MARK: Accepting

    /// `poll` rather than a bare `accept`: a thread parked in `accept` can only be woken by closing the socket under it.
    private nonisolated func accept(on listener: Int32, wake: Int32) {
        let thread = Thread { [weak self] in
            defer {
                close(listener)
                close(wake)
            }
            while true {
                var fds = [
                    pollfd(fd: listener, events: Int16(POLLIN), revents: 0),
                    pollfd(fd: wake, events: Int16(POLLIN), revents: 0)
                ]
                guard poll(&fds, 2, -1) >= 0 || errno == EINTR else { return }
                guard fds[1].revents == 0 else { return }
                guard fds[0].revents & Int16(POLLIN) != 0 else { continue }

                let connection = Darwin.accept(listener, nil, nil)
                guard connection >= 0 else {
                    // A peer that hung up between `poll` and `accept` is not this listener dying.
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                guard let self else {
                    close(connection)
                    return
                }
                guard self.admit(connection) else {
                    close(connection)
                    continue
                }
                self.serve(connection)
            }
        }
        thread.name = "NClipServer.accept"
        thread.stackSize = 256 * 1024
        thread.start()
    }

    private nonisolated func admit(_ connection: Int32) -> Bool {
        var euid: uid_t = 0
        var egid: gid_t = 0
        guard getpeereid(connection, &euid, &egid) == 0, euid == geteuid() else { return false }
        // A client that hangs up mid-reply must cost an `EPIPE`, not the process.
        var on: Int32 = 1
        guard setsockopt(
            connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)
        ) == 0 else { return false }
        return open.withLock { count in
            guard count < Self.maxConnections else { return false }
            count += 1
            return true
        }
    }

    private nonisolated func release(_ connection: Int32) {
        close(connection)
        open.withLock { $0 -= 1 }
    }

    private nonisolated func releaseSlot() {
        open.withLock { $0 -= 1 }
    }

    private nonisolated func serve(_ connection: Int32) {
        ioQueue.async { [weak self] in
            self?.read(connection)
        }
    }

    private nonisolated func read(_ connection: Int32) {
        var pending = Data()
        pending.reserveCapacity(4096)
        var readOffset = 0
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var oversized = false
        reading: while true {
            let count = Self.readRetryingInterrupts(connection, &buffer)
            guard count > 0 else { break }
            let chunk = buffer[0..<count]
            pending.append(contentsOf: chunk)
            if chunk.contains(0x0A) {
                while let newline = pending[readOffset...].firstIndex(of: 0x0A) {
                    let lineLen = newline - readOffset
                    let line = Data(pending[readOffset..<newline])
                    readOffset = newline + 1
                    oversized = lineLen > Self.maxRequestBytes
                    if oversized { break reading }
                    guard !line.isEmpty else { continue }
                    if handle(line, on: connection) == .park {
                        releaseSlot()
                        return
                    }
                }
                if readOffset >= pending.count {
                    pending.removeAll(keepingCapacity: true)
                    readOffset = 0
                } else if readOffset > 8192 {
                    pending.removeSubrange(0..<readOffset)
                    readOffset = 0
                }
            }
            oversized = (pending.count - readOffset) > Self.maxRequestBytes
            if oversized { break }
        }
        if oversized {
            reply(
                .error(WireError(code: .badRequest, message: "that request is larger than 4 MB")),
                to: connection
            )
        }
        release(connection)
    }

    private enum Disposition {
        case answered
        case park
    }

    private nonisolated func handle(_ line: Data, on connection: Int32) -> Disposition {
        guard let envelope = try? WireCoding.decode(WireRequest.Envelope.self, from: line) else {
            reply(.error(WireError(code: .badRequest, message: "could not parse that request")), to: connection)
            return .answered
        }
        guard envelope.version == WireVersion.current else {
            reply(
                .error(
                    WireError(
                        code: .versionMismatch,
                        message: "this nclip speaks wire \(envelope.version), the app speaks "
                            + "\(WireVersion.current) — reinstall it from the running app"
                    )
                ),
                to: connection
            )
            return .answered
        }
        if case .watch = envelope.request {
            reply(.ok, to: connection)
            Task { await self.watch(connection) }
            return .park
        }
        reply(waitForAnswer(to: envelope.request), to: connection)
        return .answered
    }

    private nonisolated func waitForAnswer(to request: WireRequest) -> WireResponse {
        let box = ResponseBox()
        let ready = DispatchSemaphore(value: 0)
        Task { [answer = self.answer] in
            box.value = await answer(request)
            ready.signal()
        }
        ready.wait()
        return box.value ?? .error(WireError(code: .refused, message: "the app did not answer"))
    }

    private nonisolated func reply(_ response: WireResponse, to connection: Int32) {
        guard let line = try? WireCoding.encode(WireResponse.Envelope(response: response)) else { return }
        Self.write(line, to: connection)
    }

    // MARK: Watch

    private func watch(_ connection: Int32) {
        guard listener >= 0 else {
            close(connection)
            return
        }
        // Nothing reads a parked watcher, so a killed one is only noticed on a failed write; pruned here too
        // or killed watchers would fill the cap.
        pruneHungUpWatchers()
        // Non-blocking: `broadcast` writes from the actor, and a watcher that stopped reading must be dropped, not block it.
        let flags = fcntl(connection, F_GETFL)
        guard watchers.count < Self.maxWatchers, flags >= 0,
              fcntl(connection, F_SETFL, flags | O_NONBLOCK) == 0
        else {
            close(connection)
            return
        }
        watchers.insert(connection)
    }

    private func pruneHungUpWatchers() {
        for watcher in watchers {
            var entry = pollfd(fd: watcher, events: Int16(POLLIN), revents: 0)
            guard poll(&entry, 1, 0) > 0, entry.revents != 0 else { continue }
            close(watcher)
            watchers.remove(watcher)
        }
    }

    /// A write that would block fails with `EAGAIN` and drops that watcher: a partial line cannot be finished
    /// later without blocking.
    func broadcast(_ clip: WireClip) {
        guard !watchers.isEmpty,
              let line = try? WireCoding.encode(WireResponse.Envelope(response: .clip(clip)))
        else { return }
        for watcher in watchers where !Self.write(line, to: watcher) {
            close(watcher)
            watchers.remove(watcher)
        }
    }

    nonisolated var openConnections: Int { open.withLock { $0 } }
    var watcherCount: Int { watchers.count }

    @discardableResult
    private static func write(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let wrote = Darwin.write(descriptor, buffer.baseAddress! + sent, buffer.count - sent)
                // A signal delivered mid-write is not the peer going away; retry on `EINTR`.
                if wrote < 0, errno == EINTR { continue }
                guard wrote > 0 else { return false }
                sent += wrote
            }
            return true
        }
    }

    private static func readRetryingInterrupts(_ descriptor: Int32, _ buffer: inout [UInt8]) -> Int {
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            return count
        }
    }
}

/// `@unchecked` because the semaphore orders the write before `signal` and the read after `wait`.
private final class ResponseBox: @unchecked Sendable {
    var value: WireResponse?
}
