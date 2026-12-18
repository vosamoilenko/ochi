import Darwin
import Foundation
import Testing

@testable import Ochi
@testable import OchiWire

@Suite("The nclip socket") struct NClipServerTests {
    /// Short on purpose: `sun_path` is 104 bytes, and the default temporary directory plus a UUID
    /// is most of that.
    private func scratchSocket() -> URL {
        URL(fileURLWithPath: "/tmp")
            .appending(path: "nclip-test-\(UInt32.random(in: 0..<UInt32.max)).sock")
    }

    private func server() -> NClipServer {
        NClipServer { request in
            switch request {
            case .ping: .ok
            case .list: .clips([])
            default: .error(WireError(code: .badRequest, message: "stub"))
            }
        }
    }

    private func exchange(_ line: Data, at url: URL) throws -> Data {
        var address = try #require(WirePaths.address(for: url.path))
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(descriptor) }
        // The oversized-request test is closed while still writing; that write must fail with
        // `EPIPE` rather than signal the test process.
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, WirePaths.addressSize)
            }
        }
        try #require(connected == 0)
        _ = line.withUnsafeBytes { write(descriptor, $0.baseAddress!, $0.count) }
        var buffer = [UInt8](repeating: 0, count: 8 * 1024)
        // Retried on `EINTR`: other suites run alongside, and a signal mid-read is not the server
        // closing the connection.
        var count = 0
        while true {
            count = read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            break
        }
        try #require(count > 0)
        return Data(buffer[0..<count])
    }

    @Test func aRequestIsAnsweredOnTheSocket() async throws {
        let url = scratchSocket()
        let server = server()
        #expect(await server.start(at: url))
        defer { Task { await server.stop() } }

        let line = try WireCoding.encode(WireRequest.Envelope(request: .ping))
        let reply = try exchange(line, at: url)
        let envelope = try WireCoding.decode(
            WireResponse.Envelope.self,
            from: Data(reply.prefix(while: { $0 != 0x0A }))
        )
        #expect(envelope.version == WireVersion.current)
        #expect(envelope.response == .ok)
        await server.stop()
    }

    @Test func staleSocketsAreUnlinkedOnStart() async throws {
        let url = scratchSocket()
        FileManager.default.createFile(atPath: url.path, contents: Data("not a socket".utf8))
        let server = server()
        #expect(await server.start(at: url))
        #expect(await server.isRunning)
        await server.stop()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func theSocketIsOwnerOnly() async throws {
        let url = scratchSocket()
        let server = server()
        #expect(await server.start(at: url))
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
        #expect(permissions.int16Value == 0o600)
        await server.stop()
    }

    @Test func stoppingRemovesTheSocketFile() async throws {
        let url = scratchSocket()
        let server = server()
        #expect(await server.start(at: url))
        #expect(FileManager.default.fileExists(atPath: url.path))
        await server.stop()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!(await server.isRunning))
    }

    @Test func startingTwiceKeepsTheOneListener() async throws {
        let url = scratchSocket()
        let server = server()
        #expect(await server.start(at: url))
        #expect(await server.start(at: url))
        #expect(await server.boundPath == url.path)
        await server.stop()
    }

    @Test func aVersionMismatchIsRefusedRatherThanParsed() async throws {
        let url = scratchSocket()
        let server = server()
        #expect(await server.start(at: url))
        defer { Task { await server.stop() } }

        var line = Data(#"{"version":99,"request":{"ping":{}}}"#.utf8)
        line.append(0x0A)
        let reply = try exchange(line, at: url)
        let envelope = try WireCoding.decode(
            WireResponse.Envelope.self,
            from: Data(reply.prefix(while: { $0 != 0x0A }))
        )
        guard case .error(let error) = envelope.response else {
            return #expect(Bool(false), "expected a refusal")
        }
        #expect(error.code == .versionMismatch)
        await server.stop()
    }

    @Test func anUnparseableLineIsAnErrorNotACrash() async throws {
        let url = scratchSocket()
        let server = server()
        #expect(await server.start(at: url))
        defer { Task { await server.stop() } }

        let reply = try exchange(Data("{ not json\n".utf8), at: url)
        let envelope = try WireCoding.decode(
            WireResponse.Envelope.self,
            from: Data(reply.prefix(while: { $0 != 0x0A }))
        )
        guard case .error(let error) = envelope.response else {
            return #expect(Bool(false), "expected a refusal")
        }
        #expect(error.code == .badRequest)
        await server.stop()
    }

    @Test func anOversizedRequestIsRefusedAndClosed() async throws {
        let url = scratchSocket()
        let server = server()
        #expect(await server.start(at: url))
        defer { Task { await server.stop() } }

        let flood = Data(repeating: 0x61, count: NClipServer.maxRequestBytes + 64 * 1024)
        let reply = try exchange(flood, at: url)
        let envelope = try WireCoding.decode(
            WireResponse.Envelope.self,
            from: Data(reply.prefix(while: { $0 != 0x0A }))
        )
        guard case .error(let error) = envelope.response else {
            return #expect(Bool(false), "expected a refusal")
        }
        #expect(error.code == .badRequest)
        await server.stop()
    }

    @Test func aClientThatHangsUpEarlyDoesNotTakeTheServerDown() async throws {
        let url = scratchSocket()
        let server = server()
        #expect(await server.start(at: url))
        defer { Task { await server.stop() } }

        let line = try WireCoding.encode(WireRequest.Envelope(request: .list(limit: 1)))
        // Fewer than the listen backlog, so every connect lands without waiting on `accept`.
        for _ in 0..<6 {
            var address = try #require(WirePaths.address(for: url.path))
            let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, WirePaths.addressSize)
                }
            }
            try #require(connected == 0)
            _ = line.withUnsafeBytes { write(descriptor, $0.baseAddress!, $0.count) }
            close(descriptor)
        }
        try await Task.sleep(for: .milliseconds(200))
        let reply = try exchange(try WireCoding.encode(WireRequest.Envelope(request: .ping)), at: url)
        #expect(!reply.isEmpty)
        #expect(server.openConnections <= 1)
        await server.stop()
    }

    @Test func hungUpWatchersArePrunedWhenANewOneParks() async throws {
        let url = scratchSocket()
        let server = server()
        #expect(await server.start(at: url))
        defer { Task { await server.stop() } }

        let watch = try WireCoding.encode(WireRequest.Envelope(request: .watch))
        for _ in 0..<3 { _ = try exchange(watch, at: url) }
        try await Task.sleep(for: .milliseconds(200))

        var address = try #require(WirePaths.address(for: url.path))
        let live = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(live) }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(live, $0, WirePaths.addressSize)
            }
        }
        try #require(connected == 0)
        _ = watch.withUnsafeBytes { write(live, $0.baseAddress!, $0.count) }
        try await Task.sleep(for: .milliseconds(200))

        #expect(await server.watcherCount == 1)
        #expect(server.openConnections == 0)
        await server.stop()
    }
}
