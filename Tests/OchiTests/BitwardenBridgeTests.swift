import Foundation
import Testing

@testable import Ochi

/// Every case drives the bridge through its injected `Runner`, so no test needs `bw` installed or
/// touches a real vault.
@Suite struct BitwardenBridgeTests {
    // MARK: The recorder

    struct Invocation: Sendable {
        let executable: URL
        let arguments: [String]
        let stdin: Data?
    }

    /// An actor because the runner is `@Sendable` and is called from a non-isolated async context.
    actor Recorder {
        private(set) var invocations: [Invocation] = []
        private let statusJSON: String
        private let createStatus: Int32

        init(statusJSON: String, createStatus: Int32 = 0) {
            self.statusJSON = statusJSON
            self.createStatus = createStatus
        }

        func record(_ invocation: Invocation) -> (status: Int32, stdout: Data) {
            invocations.append(invocation)
            guard invocation.arguments.first == "status" else {
                return (createStatus, Data())
            }
            return (0, Data(statusJSON.utf8))
        }

        nonisolated var runner: BitwardenBridge.Runner {
            { executable, arguments, stdin in
                await self.record(
                    Invocation(executable: executable, arguments: arguments, stdin: stdin)
                )
            }
        }
    }

    /// A fixed path, so `locate()` is never consulted and no test depends on the machine.
    private static let executable = URL(fileURLWithPath: "/nonexistent/bw")

    private static func bridge(_ recorder: Recorder) -> BitwardenBridge {
        BitwardenBridge(executable: executable, run: recorder.runner)
    }

    private static let secret = ("ghp_" + "ThisIsTheSecretThatMustNeverLeak4f2a")

    // MARK: Locked

    @Test func aLockedVaultWritesNothingAndReportsFailure() async throws {
        let recorder = Recorder(statusJSON: #"{"status":"locked"}"#)
        let bridge = Self.bridge(recorder)

        await #expect(throws: BitwardenError.locked) {
            try await bridge.createLogin(name: "GitHub token", notes: nil, password: Self.secret)
        }

        let invocations = await recorder.invocations
        #expect(invocations.count == 1)
        #expect(invocations.first?.arguments == ["status"])
        #expect(!invocations.contains { $0.arguments.contains("create") })
    }

    @Test func anUnauthenticatedVaultIsTreatedAsLocked() async throws {
        let recorder = Recorder(statusJSON: #"{"status":"unauthenticated"}"#)
        let bridge = Self.bridge(recorder)

        #expect(await bridge.isUnlocked() == false)
        await #expect(throws: BitwardenError.locked) {
            try await bridge.createLogin(name: "Key", notes: nil, password: Self.secret)
        }
    }

    @Test func unreadableStatusOutputIsTreatedAsLocked() async throws {
        for reply in ["", "not json at all", #"{"status":42}"#, #"{"unlocked":true}"#] {
            let recorder = Recorder(statusJSON: reply)
            #expect(await Self.bridge(recorder).isUnlocked() == false)
        }
    }

    @Test func aMissingBinaryReportsNotInstalledAndRunsNothing() async throws {
        let recorder = Recorder(statusJSON: #"{"status":"unlocked"}"#)
        let bridge = BitwardenBridge(executable: nil, run: recorder.runner)

        #expect(await bridge.isUnlocked() == false)
        await #expect(throws: BitwardenError.notInstalled) {
            try await bridge.createLogin(name: "Key", notes: nil, password: Self.secret)
        }
        #expect(await recorder.invocations.isEmpty)
    }

    // MARK: Unlocked

    @Test func anUnlockedVaultProducesTheExpectedItemPayload() async throws {
        let recorder = Recorder(statusJSON: #"{"status":"unlocked"}"#)
        let bridge = Self.bridge(recorder)

        try await bridge.createLogin(
            name: "GitHub token •••• 4f2a",
            notes: "Copied from com.apple.Terminal.",
            password: Self.secret
        )

        let invocations = await recorder.invocations
        #expect(invocations.map(\.arguments) == [["status"], ["create", "item"]])

        let piped = try #require(invocations.last?.stdin)
        let base64 = try #require(String(data: piped, encoding: .utf8))
        let json = try #require(Data(base64Encoded: base64))
        let item = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])

        #expect(item["type"] as? Int == 1)
        #expect(item["name"] as? String == "GitHub token •••• 4f2a")
        #expect(item["notes"] as? String == "Copied from com.apple.Terminal.")
        #expect(item["favorite"] as? Bool == false)
        #expect(item["reprompt"] as? Int == 0)
        #expect(item["organizationId"] is NSNull)
        #expect(item["folderId"] is NSNull)

        let login = try #require(item["login"] as? [String: Any])
        #expect(login["password"] as? String == Self.secret)
        #expect(login["username"] is NSNull)
    }

    @Test func aNonZeroExitIsReportedAsAFailure() async throws {
        let recorder = Recorder(statusJSON: #"{"status":"unlocked"}"#, createStatus: 1)
        let bridge = Self.bridge(recorder)

        await #expect(throws: BitwardenError.commandFailed(1)) {
            try await bridge.createLogin(name: "Key", notes: nil, password: Self.secret)
        }
    }

    @Test func absentNotesAreNullRatherThanEmpty() throws {
        let payload = BitwardenBridge.loginItem(name: "Key", notes: nil, password: "x")
        let item = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(item["notes"] is NSNull)
    }

    // MARK: The one that matters

    @Test func thePlaintextNeverAppearsInTheArgumentVector() async throws {
        let recorder = Recorder(statusJSON: #"{"status":"unlocked"}"#)
        let bridge = Self.bridge(recorder)

        try await bridge.createLogin(
            name: "GitHub token",
            notes: "Copied from com.apple.Terminal.",
            password: Self.secret
        )

        let invocations = await recorder.invocations
        #expect(!invocations.isEmpty)
        for invocation in invocations {
            for argument in invocation.arguments {
                #expect(!argument.contains(Self.secret))
            }
            #expect(!invocation.executable.path.contains(Self.secret))
        }

        let piped = try #require(invocations.last?.stdin)
        let base64 = try #require(String(data: piped, encoding: .utf8))
        let decoded = try #require(Data(base64Encoded: base64))
        #expect(String(data: decoded, encoding: .utf8)?.contains(Self.secret) == true)
    }
}

@Suite struct BitwardenSpawnTests {
    @Test func stdinReachesTheProcessAndStdoutComesBack() async throws {
        let result = try await BitwardenBridge.spawn(
            executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], stdin: Data("payload".utf8)
        )
        #expect(result.status == 0)
        #expect(result.stdout == Data("payload".utf8))
    }

    @Test func stderrIsDiscardedAndTheStatusIsKept() async throws {
        let result = try await BitwardenBridge.spawn(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo out; echo secret >&2; exit 3"],
            stdin: nil
        )
        #expect(result.status == 3)
        #expect(result.stdout == Data("out\n".utf8))
    }

    @Test func aHungProcessIsTerminated() async throws {
        let started = ContinuousClock.now
        await #expect(throws: BitwardenError.self) {
            try await BitwardenBridge.spawn(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 30; echo x"], stdin: nil,
                timeout: .milliseconds(300)
            )
        }
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func largeOutputDoesNotDeadlock() async throws {
        let result = try await BitwardenBridge.spawn(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "head -c 1000000 /dev/zero"],
            stdin: nil
        )
        #expect(result.stdout.count == 1_000_000)
    }
}
