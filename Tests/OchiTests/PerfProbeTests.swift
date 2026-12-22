import Foundation
import Testing
@testable import Ochi

struct PerfProbeTests {
    @Test func disabledProbeSkipsRecording() {
        let probe = PerfProbe(isEnabled: false)
        let value = probe.measure("work") { 42 }
        probe.count("counter")
        probe.add("bytes", bytes: 2048)

        #expect(value == 42)
        let report = probe.drainReport()
        #expect(report.labels.isEmpty)
        #expect(report.process.pid > 0)
    }

    @Test func enabledProbeComputesPercentilesAndJSON() throws {
        let probe = PerfProbe(isEnabled: true, outputsJSON: true)
        for ms in 1...100 {
            probe.record("query", nanos: UInt64(ms) * 1_000_000)
        }
        probe.add("payload", bytes: 4096)

        let json = probe.drainJSON()
        let decoded = try JSONDecoder().decode(PerfProbeReport.self, from: Data(json.utf8))
        #expect(decoded.process.physFootprintBytes > 0)
        #expect(decoded.process.threadCount > 0)

        let query = try #require(decoded.labels.first { $0.label == "query" })
        #expect(query.count == 100)
        #expect(abs(query.minMs - 1.0) < 0.01)
        #expect(abs(query.maxMs - 100.0) < 0.01)
        #expect(abs(query.p50Ms - 50.5) < 0.5)
        #expect(abs(query.p95Ms - 95.05) < 0.5)
        #expect(abs(query.p99Ms - 99.01) < 0.5)

        let payload = try #require(decoded.labels.first { $0.label == "payload" })
        #expect(payload.bytes == 4096)
    }

    @Test func oneShotAndAsyncIntervalsRecord() async {
        let probe = PerfProbe(isEnabled: true)
        probe.begin("launch.phase")
        probe.end("launch.phase")
        probe.end("launch.phase")

        let result = await probe.measureAsync("async.op") {
            return "ok"
        }
        #expect(result == "ok")

        let report = probe.drainReport()
        let launch = report.labels.first { $0.label == "launch.phase" }
        let asyncOp = report.labels.first { $0.label == "async.op" }
        #expect(launch?.count == 1)
        #expect(asyncOp?.count == 1)
    }
}
