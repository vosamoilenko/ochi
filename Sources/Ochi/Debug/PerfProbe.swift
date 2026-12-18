import Foundation
import os

final class PerfProbe: @unchecked Sendable {
    static let shared = PerfProbe()

    let isEnabled = ProcessInfo.processInfo.environment["NOTCH_PERF_PROBE"] == "1"

    let printsViewChanges = ProcessInfo.processInfo.environment["NOTCH_PRINT_CHANGES"] == "1"

    private let outputPath = ProcessInfo.processInfo.environment["NOTCH_PERF_OUT"]

    private let signposter = OSSignposter(
        subsystem: "com.ochi.app",
        category: "shelf"
    )

    private struct Tally {
        var count = 0
        var nanos: UInt64 = 0
        var bytes: UInt64 = 0
    }

    private let lock = NSLock()
    private var tallies: [String: Tally] = [:]

    private init() {
        // stdout is block-buffered when it is a file and the app is killed at the end of a run, so unbuffer it or the log comes back empty.
        if printsViewChanges { setvbuf(stdout, nil, _IONBF, 0) }
    }

    // MARK: - Recording

    @inline(__always)
    func measure<T>(_ label: String, _ work: () throws -> T) rethrows -> T {
        guard isEnabled else { return try work() }
        let state = signposter.beginInterval("work", id: signposter.makeSignpostID())
        let start = DispatchTime.now().uptimeNanoseconds
        defer {
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            signposter.endInterval("work", state)
            lock.withLock {
                var tally = tallies[label] ?? Tally()
                tally.count += 1
                tally.nanos += elapsed
                tallies[label] = tally
            }
        }
        return try work()
    }

    @inline(__always)
    func count(_ label: String) {
        guard isEnabled else { return }
        lock.withLock { tallies[label, default: Tally()].count += 1 }
    }

    @inline(__always)
    func add(_ label: String, bytes: Int) {
        guard isEnabled else { return }
        lock.withLock {
            var tally = tallies[label] ?? Tally()
            tally.count += 1
            tally.bytes += UInt64(max(0, bytes))
            tallies[label] = tally
        }
    }

    // MARK: - One-shot intervals

    private var starts: [String: UInt64] = [:]
    private var ended: Set<String> = []

    func begin(_ label: String) {
        guard isEnabled else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            guard starts[label] == nil, !ended.contains(label) else { return }
            starts[label] = now
        }
    }

    func beginEach(_ label: String) {
        guard isEnabled else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            guard starts[label] == nil else { return }
            ended.remove(label)
            starts[label] = now
        }
    }

    func end(_ label: String) {
        guard isEnabled else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            guard !ended.contains(label), let start = starts.removeValue(forKey: label) else { return }
            ended.insert(label)
            var tally = tallies[label] ?? Tally()
            tally.count += 1
            tally.nanos += now - start
            tallies[label] = tally
        }
    }

    // MARK: - Reporting

    func drain() -> String {
        let taken: [String: Tally] = lock.withLock {
            let copy = tallies
            tallies = [:]
            return copy
        }
        guard !taken.isEmpty else { return "perf: nothing recorded\n" }

        let rows = taken
            .sorted { ($0.value.nanos, $0.value.bytes) > ($1.value.nanos, $1.value.bytes) }
            .map { label, tally in
                String(
                    format: "%-28@ %8d %10.2f %8.3f %10@",
                    label as NSString,
                    tally.count,
                    Double(tally.nanos) / 1_000_000,
                    tally.count == 0 ? 0 : Double(tally.nanos) / Double(tally.count) / 1_000_000,
                    (tally.bytes == 0
                        ? "-"
                        : String(format: "%.2f", Double(tally.bytes) / 1_048_576)) as NSString
                )
            }
        let header = String(
            format: "%-28@ %8@ %10@ %8@ %10@",
            "label" as NSString,
            "count" as NSString,
            "total ms" as NSString,
            "ms/ea" as NSString,
            "MB" as NSString
        )
        return (["perf: flags=none", header] + rows).joined(separator: "\n") + "\n"
    }

    func dump() {
        let report = drain()
        guard let outputPath else {
            FileHandle.standardOutput.write(Data(report.utf8))
            return
        }
        let url = URL(fileURLWithPath: outputPath)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(report.utf8))
            try? handle.close()
        } else {
            try? Data(report.utf8).write(to: url)
        }
    }

    // MARK: - The trigger

    private var signalSource: DispatchSourceSignal?

    /// `DispatchSourceSignal`, not `signal(2)`: a C signal handler cannot take the lock.
    func installSignalHandler() {
        guard isEnabled, signalSource == nil else { return }
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .global())
        source.setEventHandler { [weak self] in self?.dump() }
        source.resume()
        signalSource = source
    }
}
