import Darwin
import Foundation
import os

struct PerfLabelMetrics: Codable, Equatable, Sendable {
    let label: String
    let count: Int
    let totalMs: Double
    let meanMs: Double
    let minMs: Double
    let p50Ms: Double
    let p95Ms: Double
    let p99Ms: Double
    let maxMs: Double
    let bytes: UInt64
}

struct PerfProcessSnapshot: Codable, Equatable, Sendable {
    let timestamp: Double
    let pid: Int32
    let physFootprintBytes: UInt64
    let physFootprintPeakBytes: UInt64
    let residentBytes: UInt64
    let compressedBytes: UInt64
    let cpuUserMs: Double
    let cpuSystemMs: Double
    let voluntaryContextSwitches: Int64
    let involuntaryContextSwitches: Int64
    let minorPageFaults: Int64
    let majorPageFaults: Int64
    let threadCount: Int

    static func capture() -> PerfProcessSnapshot {
        var vmInfo = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let vmResult = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
            }
        }

        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)

        var threads: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        let threadResult = task_threads(mach_task_self_, &threads, &threadCount)
        if threadResult == KERN_SUCCESS, let threads {
            for idx in 0..<Int(threadCount) {
                mach_port_deallocate(mach_task_self_, threads[idx])
            }
            let size = vm_size_t(Int(threadCount) * MemoryLayout<thread_act_t>.size)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads), size)
        }

        let userMs = Double(usage.ru_utime.tv_sec) * 1000.0 + Double(usage.ru_utime.tv_usec) / 1000.0
        let sysMs = Double(usage.ru_stime.tv_sec) * 1000.0 + Double(usage.ru_stime.tv_usec) / 1000.0

        return PerfProcessSnapshot(
            timestamp: Date().timeIntervalSince1970,
            pid: getpid(),
            physFootprintBytes: vmResult == KERN_SUCCESS ? vmInfo.phys_footprint : 0,
            physFootprintPeakBytes: vmResult == KERN_SUCCESS ? UInt64(max(0, vmInfo.ledger_phys_footprint_peak)) : 0,
            residentBytes: vmResult == KERN_SUCCESS ? vmInfo.resident_size : 0,
            compressedBytes: vmResult == KERN_SUCCESS ? vmInfo.compressed : 0,
            cpuUserMs: userMs,
            cpuSystemMs: sysMs,
            voluntaryContextSwitches: Int64(usage.ru_nvcsw),
            involuntaryContextSwitches: Int64(usage.ru_nivcsw),
            minorPageFaults: Int64(usage.ru_minflt),
            majorPageFaults: Int64(usage.ru_majflt),
            threadCount: threadResult == KERN_SUCCESS ? Int(threadCount) : 0
        )
    }
}

struct PerfProbeReport: Codable, Equatable, Sendable {
    let process: PerfProcessSnapshot
    let labels: [PerfLabelMetrics]
}

final class PerfProbe: @unchecked Sendable {
    static let shared = PerfProbe()

    let isEnabled: Bool

    let printsViewChanges: Bool

    private let outputPath: String?
    private let outputsJSON: Bool

    private let signposter = OSSignposter(
        subsystem: "com.ochi.app",
        category: "perf"
    )

    private static let maxStoredSamples = 4096

    private struct Tally {
        var count = 0
        var timedCount = 0
        var nanos: UInt64 = 0
        var minNanos: UInt64 = .max
        var maxNanos: UInt64 = 0
        var bytes: UInt64 = 0
        var samples: [UInt64] = []

        mutating func addTiming(_ elapsed: UInt64) {
            count += 1
            timedCount += 1
            nanos += elapsed
            if elapsed < minNanos { minNanos = elapsed }
            if elapsed > maxNanos { maxNanos = elapsed }
            if samples.count < PerfProbe.maxStoredSamples {
                samples.append(elapsed)
            } else {
                // Deterministic stride replacement keeps a bounded O(1)-memory sample window.
                let slot = (timedCount &- 1) % PerfProbe.maxStoredSamples
                samples[slot] = elapsed
            }
        }

        func metrics(label: String) -> PerfLabelMetrics {
            let sorted = samples.sorted()
            let toMs: (UInt64) -> Double = { Double($0) / 1_000_000.0 }
            let mean = timedCount == 0 ? 0 : Double(nanos) / Double(timedCount) / 1_000_000.0
            let minVal = timedCount == 0 ? 0 : toMs(minNanos)
            let maxVal = timedCount == 0 ? 0 : toMs(maxNanos)
            return PerfLabelMetrics(
                label: label,
                count: count,
                totalMs: Double(nanos) / 1_000_000.0,
                meanMs: mean,
                minMs: minVal,
                p50Ms: Self.percentile(0.50, in: sorted),
                p95Ms: Self.percentile(0.95, in: sorted),
                p99Ms: Self.percentile(0.99, in: sorted),
                maxMs: maxVal,
                bytes: bytes
            )
        }

        private static func percentile(_ p: Double, in sorted: [UInt64]) -> Double {
            guard !sorted.isEmpty else { return 0 }
            if sorted.count == 1 { return Double(sorted[0]) / 1_000_000.0 }
            let rank = p * Double(sorted.count - 1)
            let lower = Int(rank.rounded(.down))
            let upper = min(lower + 1, sorted.count - 1)
            let frac = rank - Double(lower)
            let value = Double(sorted[lower]) + (Double(sorted[upper]) - Double(sorted[lower])) * frac
            return value / 1_000_000.0
        }
    }

    private let lock = NSLock()
    private var tallies: [String: Tally] = [:]

    init(
        isEnabled: Bool = ProcessInfo.processInfo.environment["NOTCH_PERF_PROBE"] == "1",
        printsViewChanges: Bool = ProcessInfo.processInfo.environment["NOTCH_PRINT_CHANGES"] == "1",
        outputPath: String? = ProcessInfo.processInfo.environment["NOTCH_PERF_OUT"],
        outputsJSON: Bool? = nil
    ) {
        self.isEnabled = isEnabled
        self.printsViewChanges = printsViewChanges
        self.outputPath = outputPath
        if let outputsJSON {
            self.outputsJSON = outputsJSON
        } else {
            let envFormat = ProcessInfo.processInfo.environment["NOTCH_PERF_FORMAT"]?.lowercased()
            self.outputsJSON = envFormat == "json" || (outputPath?.hasSuffix(".json") ?? false) || (outputPath?.hasSuffix(".jsonl") ?? false)
        }
        // stdout is block-buffered when it is a file and the app is killed at the end of a run, so unbuffer it or the log comes back empty.
        if printsViewChanges { setvbuf(stdout, nil, _IONBF, 0) }
    }

    // MARK: - Recording

    @inline(__always)
    func measure<T>(_ label: String, _ work: () throws -> T) rethrows -> T {
        guard isEnabled else { return try work() }
        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval("work", id: signpostID, "\(label, privacy: .public)")
        let start = DispatchTime.now().uptimeNanoseconds
        defer {
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            signposter.endInterval("work", state)
            lock.withLock {
                var tally = tallies[label] ?? Tally()
                tally.addTiming(elapsed)
                tallies[label] = tally
            }
        }
        return try work()
    }

    @inline(__always)
    func measureAsync<T>(
        _ label: String,
        isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> T
    ) async rethrows -> T {
        guard isEnabled else { return try await work() }
        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval("work", id: signpostID, "\(label, privacy: .public)")
        let start = DispatchTime.now().uptimeNanoseconds
        defer {
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            signposter.endInterval("work", state)
            lock.withLock {
                var tally = tallies[label] ?? Tally()
                tally.addTiming(elapsed)
                tallies[label] = tally
            }
        }
        return try await work()
    }

    @inline(__always)
    func record(_ label: String, nanos: UInt64) {
        guard isEnabled else { return }
        lock.withLock {
            var tally = tallies[label] ?? Tally()
            tally.addTiming(nanos)
            tallies[label] = tally
        }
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

    private var starts: [String: (UInt64, OSSignpostIntervalState)] = [:]
    private var ended: Set<String> = []

    func begin(_ label: String) {
        guard isEnabled else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let state = signposter.beginInterval("span", id: signposter.makeSignpostID(), "\(label, privacy: .public)")
        lock.withLock {
            guard starts[label] == nil, !ended.contains(label) else { return }
            starts[label] = (now, state)
        }
    }

    func beginEach(_ label: String) {
        guard isEnabled else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let state = signposter.beginInterval("span", id: signposter.makeSignpostID(), "\(label, privacy: .public)")
        lock.withLock {
            guard starts[label] == nil else { return }
            ended.remove(label)
            starts[label] = (now, state)
        }
    }

    func end(_ label: String) {
        guard isEnabled else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        var endedState: OSSignpostIntervalState?
        lock.withLock {
            guard !ended.contains(label), let (start, state) = starts.removeValue(forKey: label) else { return }
            ended.insert(label)
            endedState = state
            var tally = tallies[label] ?? Tally()
            tally.addTiming(now &- start)
            tallies[label] = tally
        }
        if let endedState {
            signposter.endInterval("span", endedState)
        }
    }

    // MARK: - Reporting

    func drainReport() -> PerfProbeReport {
        let taken: [String: Tally] = lock.withLock {
            let copy = tallies
            tallies = [:]
            return copy
        }
        let metrics = taken
            .map { $0.value.metrics(label: $0.key) }
            .sorted { ($0.totalMs, $0.bytes, $0.count) > ($1.totalMs, $1.bytes, $1.count) }
        return PerfProbeReport(process: .capture(), labels: metrics)
    }

    func drainJSON() -> String {
        let report = drainReport()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(report),
              let string = String(data: data, encoding: .utf8)
        else { return "{}\n" }
        return string + "\n"
    }

    func drain() -> String {
        let report = drainReport()
        let proc = report.process
        let vitals = String(
            format: "perf: pid=%d footprint=%.1fMB peak=%.1fMB rss=%.1fMB cpu=%.1fms(u)+%.1fms(s) threads=%d ctx=%lld/%lld",
            proc.pid,
            Double(proc.physFootprintBytes) / 1_048_576.0,
            Double(proc.physFootprintPeakBytes) / 1_048_576.0,
            Double(proc.residentBytes) / 1_048_576.0,
            proc.cpuUserMs,
            proc.cpuSystemMs,
            proc.threadCount,
            proc.voluntaryContextSwitches,
            proc.involuntaryContextSwitches
        )
        guard !report.labels.isEmpty else { return vitals + "\nperf: nothing recorded\n" }

        let rows = report.labels.map { item in
            String(
                format: "%-28@ %8d %10.2f %8.3f %8.3f %8.3f %8.3f %10@",
                item.label as NSString,
                item.count,
                item.totalMs,
                item.meanMs,
                item.p50Ms,
                item.p95Ms,
                item.maxMs,
                (item.bytes == 0
                    ? "-"
                    : String(format: "%.2f", Double(item.bytes) / 1_048_576.0)) as NSString
            )
        }
        let header = String(
            format: "%-28@ %8@ %10@ %8@ %8@ %8@ %8@ %10@",
            "label" as NSString,
            "count" as NSString,
            "total ms" as NSString,
            "ms/ea" as NSString,
            "p50 ms" as NSString,
            "p95 ms" as NSString,
            "max ms" as NSString,
            "MB" as NSString
        )
        return ([vitals, header] + rows).joined(separator: "\n") + "\n"
    }

    func dump() {
        let report = outputsJSON ? drainJSON() : drain()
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
