import Foundation

enum BitwardenError: Error, Equatable, CustomStringConvertible {
    case notInstalled
    case locked
    case commandFailed(Int32)
    case unreadableOutput

    var description: String {
        switch self {
        case .notInstalled:
            return "The Bitwarden CLI (bw) was not found."
        case .locked:
            return "The Bitwarden vault is locked. Unlock it with bw and try again."
        case let .commandFailed(status):
            return "bw exited with status \(status)."
        case .unreadableOutput:
            return "bw produced output this app could not read."
        }
    }
}

struct BitwardenBridge: Sendable {
    typealias Runner = @Sendable (
        _ executable: URL,
        _ arguments: [String],
        _ stdin: Data?
    ) async throws -> (status: Int32, stdout: Data)

    /// A Finder-launched app gets launchd's default PATH, which has no Homebrew prefix, so `bw` is located by looking.
    private let executable: URL?
    private let run: Runner

    init(executable: URL? = BitwardenBridge.locate(), run: @escaping Runner = BitwardenBridge.spawn) {
        self.executable = executable
        self.run = run
    }

    // MARK: The two operations

    /// Asked before every write, never cached: a locked `bw` prompts for the master password on stdin and would read the item blob as one.
    func isUnlocked() async -> Bool {
        guard let executable else { return false }
        guard let result = try? await run(executable, ["status"], nil), result.status == 0 else {
            return false
        }
        return Self.reportsUnlocked(result.stdout)
    }

    func createLogin(name: String, notes: String?, password: String) async throws {
        guard let executable else { throw BitwardenError.notInstalled }
        guard await isUnlocked() else { throw BitwardenError.locked }

        let payload = Self.loginItem(name: name, notes: notes, password: password)
        // Base64 of the JSON on stdin: `bw` wants the encoding, and stdin keeps `password` out of `ps`.
        let encoded = Data(payload.base64EncodedString().utf8)
        let result = try await run(executable, ["create", "item"], encoded)
        guard result.status == 0 else { throw BitwardenError.commandFailed(result.status) }
    }

    // MARK: The payload

    static func loginItem(name: String, notes: String?, password: String) -> Data {
        let item: [String: Any] = [
            "organizationId": NSNull(),
            "folderId": NSNull(),
            "type": 1,
            "name": name,
            "notes": notes ?? NSNull(),
            "favorite": false,
            "reprompt": 0,
            "login": [
                "username": NSNull(),
                "password": password,
                "totp": NSNull()
            ] as [String: Any]
        ]
        // swiftlint:disable:next force_try
        return try! JSONSerialization.data(withJSONObject: item, options: [.sortedKeys])
    }

    static func reportsUnlocked(_ stdout: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any],
              let status = object["status"] as? String
        else { return false }
        return status == "unlocked"
    }

    // MARK: Finding and running it

    static func locate(fileManager: FileManager = .default) -> URL? {
        var candidates = [
            "/opt/homebrew/bin/bw",
            "/usr/local/bin/bw",
            "/opt/homebrew/opt/node/bin/bw",
            "/usr/bin/bw"
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map { "\($0)/bw" }
        }
        return candidates.lazy
            .map(URL.init(fileURLWithPath:))
            .first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    static let timeout: Duration = .seconds(30)

    /// stdin is closed on every path: `bw create item` reads until EOF and would hang otherwise.
    /// stdout is drained on a queue: a full pipe deadlocks against a child that cannot exit.
    @Sendable
    static func spawn(
        executable: URL,
        arguments: [String],
        stdin: Data?
    ) async throws -> (status: Int32, stdout: Data) {
        try await spawn(executable: executable, arguments: arguments, stdin: stdin, timeout: timeout)
    }

    static func spawn(
        executable: URL,
        arguments: [String],
        stdin: Data?,
        timeout: Duration
    ) async throws -> (status: Int32, stdout: Data) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments

        let output = Pipe()
        process.standardOutput = output
        let input = Pipe()
        process.standardInput = input
        process.standardError = FileHandle.nullDevice

        let exited = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingNewest(1))
        process.terminationHandler = { finished in
            exited.continuation.yield(finished.terminationStatus)
            exited.continuation.finish()
        }

        try process.run()
        defer { if process.isRunning { process.terminate() } }

        // Started before the stdin write, so a `bw` that never reads its input is still bounded.
        let watchdog = Task { () -> Bool in
            do { try await Task.sleep(for: timeout) } catch { return false }
            process.terminate()
            return true
        }
        defer { watchdog.cancel() }

        let reader = output.fileHandleForReading
        async let drained = withCheckedContinuation { (done: CheckedContinuation<Data, Never>) in
            DispatchQueue.global(qos: .utility).async { done.resume(returning: reader.readDataToEndOfFile()) }
        }

        do {
            defer { try? input.fileHandleForWriting.close() }
            if let stdin { try input.fileHandleForWriting.write(contentsOf: stdin) }
        } catch {
            // Terminated before the throw so the stdout drain reaches EOF and `drained` resolves.
            process.terminate()
            throw error
        }

        var status: Int32 = -1
        for await code in exited.stream { status = code }
        let data = await drained
        watchdog.cancel()
        guard await !watchdog.value else { throw BitwardenError.commandFailed(status) }
        return (status, data)
    }
}
