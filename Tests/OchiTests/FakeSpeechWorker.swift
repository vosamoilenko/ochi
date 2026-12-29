import Foundation

@testable import Ochi

/// A scripted stand-in for `OchiSpeechWorker` that speaks the real wire format, so crashes, hangs and
/// restarts can be staged without CoreML models. Only the first spawn misbehaves; later ones are healthy.
struct FakeSpeechWorker {
    enum Fault: String {
        case none
        case dieOnAudio
        case dieOnFinish
        /// Replies `ready`, then never reads its input again.
        case hangAfterReady
        /// Stays alive with its input closed, so the next write fails while the process still "runs".
        case closeInputAfterReady
        /// Exits, but a child keeps stdout open, so the parent sees the exit before it sees end of file.
        case dieHoldingOutput
    }

    let directory: URL
    let client: SpeechWorkerClient
    private let log: URL

    init(_ fault: Fault) throws {
        // The app ignores SIGPIPE in main.swift; the test host does not.
        signal(SIGPIPE, SIG_IGN)
        directory = FileManager.default.temporaryDirectory
            .appending(path: "ochi-fake-worker-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appending(path: "worker.py")
        log = directory.appending(path: "log.txt")
        try Self.source.write(to: script, atomically: true, encoding: .utf8)
        client = SpeechWorkerClient(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [script.path, fault.rawValue, log.path]
        )
    }

    /// One line per spawn and per request, in the order the workers saw them.
    var events: [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func waitForEvent(_ event: String) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !events.contains(event) {
            guard ContinuousClock.now < deadline else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Kills by pid rather than through the client, so a test that broke the client leaves nothing behind either.
    func remove() {
        for event in events where event.hasPrefix("pid ") {
            if let pid = pid_t(event.dropFirst(4)) { kill(pid, SIGKILL) }
        }
        try? FileManager.default.removeItem(at: directory)
    }

    private static let source = #"""
    import json, os, struct, subprocess, sys, time

    fault, log = sys.argv[1], sys.argv[2]
    source, sink = sys.stdin.buffer, sys.stdout.buffer

    def note(line):
        with open(log, "a") as f:
            f.write(line + "\n")

    note("pid %d" % os.getpid())
    note("spawn")
    if open(log).read().split("\n").count("spawn") > 1:
        fault = "none"

    def send(event):
        payload = json.dumps(event).encode()
        sink.write(struct.pack(">IB", len(payload), 1) + payload)
        sink.flush()

    def frame():
        header = source.read(5)
        if len(header) < 5:
            os._exit(0)
        length, kind = struct.unpack(">IB", header)
        if length > 64 * 1024 * 1024:
            os._exit(0)
        payload = source.read(length)
        if len(payload) < length:
            os._exit(0)
        return kind, payload

    session, heard, batch = None, 0, None

    def finish_batch():
        global batch
        if batch and batch["heard"] >= batch["expected"]:
            send({"result": {"id": batch["id"], "text": "batch %d" % batch["heard"]}})
            batch = None

    while True:
        kind, payload = frame()
        if kind == 2:
            if fault == "dieOnAudio":
                os._exit(1)
            if batch:
                batch["heard"] += len(payload) // 4
                finish_batch()
            else:
                heard += len(payload) // 4
            continue
        (name, body), = json.loads(payload).items()
        note(name)
        if name == "ping":
            send({"pong": {"id": body["id"]}})
        elif name == "begin":
            session, heard = body["sessionID"], 0
            send({"ready": {"sessionID": session}})
            if fault == "hangAfterReady":
                time.sleep(60)
            if fault == "closeInputAfterReady":
                os.close(0)
                note("closed")
                time.sleep(60)
        elif name == "finish":
            if fault == "dieOnFinish":
                os._exit(1)
            if session == body["sessionID"]:
                send({"result": {"id": session, "text": "stream %d" % heard}})
            else:
                send({"error": {"id": body["sessionID"], "message": "No active speech session."}})
            session = None
        elif name == "cancel":
            session = None
        elif name == "transcribeSamples":
            batch = {"id": body["id"], "heard": 0, "expected": body.get("sampleCount", 1)}
            finish_batch()
        elif name == "transcribeFile":
            if fault == "dieHoldingOutput":
                subprocess.Popen(["/bin/sleep", "8"], stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                os._exit(1)
            send({"result": {"id": body["id"], "text": "file"}})
        elif name == "shutdown":
            os._exit(0)
    """#
}
