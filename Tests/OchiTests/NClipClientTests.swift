import Darwin
import Foundation
import Testing

@testable import Ochi
@testable import OchiWire
@testable import OchiCLI

@Suite("The nclip client against the socket") struct NClipClientTests {
    @Test func anOversizedPushReadsTheRefusalAfterTheSendFails() async throws {
        let url = URL(fileURLWithPath: "/tmp")
            .appending(path: "nclip-client-\(UInt32.random(in: 0..<UInt32.max)).sock")
        let server = NClipServer { _ in .ok }
        #expect(await server.start(at: url))
        defer { Task { await server.stop() } }

        let client = try OchiCLI.Client(path: url.path)
        let text = String(repeating: "a", count: 2 * NClipServer.maxRequestBytes)
        #expect(throws: OchiCLI.Client.Failure.self) { try client.send(.push(text: text)) }
        guard case .error(let error) = try client.receive() else {
            return #expect(Bool(false), "expected a refusal")
        }
        #expect(error.code == .badRequest)
        await server.stop()
    }
}
