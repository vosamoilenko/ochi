import Foundation
import os
import SwiftUI
import Testing
@testable import Ochi
@testable import OchiCLI
@testable import OchiEyes
@testable import OchiWire

@Suite("OchiPerf: Eyes, IPC & AppModel", .serialized)
struct EyesIPCModelPerfSuite {
    @MainActor
    @Test(.enabled(if: PerfConfig.suiteEnabled("eyes")))
    func eyesPhysicsAndDrawPerf() {
        final class SimClock { var now: Double = 0 }

        func runScenario(
            id: String,
            seconds: Double,
            warmup: Double = 0,
            followsPointer: Bool = false,
            idle: @escaping (Double) -> TimeInterval = { _ in 0 },
            events: @escaping (Double) -> [EyesEvent] = { _ in [] }
        ) {
            var settings = EyesSettings()
            settings.followsPointer = followsPointer
            let sim = SimClock()
            let clock = EyeClock(drive: .manual)
            let model = EyesModel(settings: settings, clock: clock, idleSeconds: { sim.now == 0 ? 0 : idle(sim.now) })
            clock.start()

            let dt = 1.0 / 60.0
            while sim.now < warmup {
                sim.now += dt
                for e in events(sim.now) { model.send(e) }
                clock.tick(dt: dt)
            }

            let framesBefore = clock.framesDrawn
            let iters = Int((seconds * 60.0).rounded())
            var drawnCount = 0
            let result = PerfMeasure.sync(
                id: id,
                suite: "eyes",
                warmup: 0,
                iterations: 1,
                meta: ["simSeconds": String(format: "%.0f", seconds)]
            ) {
                for _ in 0..<iters {
                    sim.now += dt
                    for e in events(sim.now) { model.send(e) }
                    clock.tick(dt: dt)
                }
                drawnCount = clock.framesDrawn - framesBefore
            }
            let fps = Double(drawnCount) / seconds
            let msPerFrame = drawnCount > 0 ? result.totalMs / Double(drawnCount) : 0
            let corePct = (fps * msPerFrame) / 10.0
            print(
                String(
                    format: "  ↳ %@: %.2f fps, %.4f ms/frame, %.4f%% core (%d drawn / %d ticks)",
                    id, fps, msPerFrame, corePct, drawnCount, iters
                )
            )
        }

        runScenario(id: "eyes.sim.awake_idle_60s", seconds: 60)
        runScenario(
            id: "eyes.sim.pointer_storm_20hz",
            seconds: 20,
            followsPointer: true,
            events: { t in
                let sample = EyesPointerChannel.minimumInterval
                guard Int(t / sample) != Int((t - 1.0 / 60.0) / sample) else { return [] }
                return [.pointer(GazePoint(x: sin(t * 1.1), y: cos(t * 0.7) * 0.5), speed: 1.5)]
            }
        )
        runScenario(
            id: "eyes.sim.asleep_120s",
            seconds: 120,
            warmup: 600,
            idle: { _ in 3600 }
        )

        // SwiftUI Canvas draw upper bound
        let settings = EyesSettings()
        var rng = SeededRandom(seed: 0x5EED_FACE)
        let (state, _) = EyeReducer.step(
            EyesState(),
            input: EyesInput(dt: 1.0 / 60.0, events: [.emote(.alert, intensity: 1, hold: nil)], headTurn: settings.headTurn),
            random: &rng
        )
        let render = EyeReducer.render(
            state,
            sleep: settings.sleepCurve,
            palette: settings.palette,
            headTurn: settings.headTurn,
            head: settings.headPose
        )
        let band = EyeBand(render: render, settings: settings, cutoutWidth: 200, metrics: NotchMetrics())
            .frame(width: 286, height: 38)
        _ = ImageRenderer(content: band).cgImage
        _ = PerfMeasure.sync(
            id: "eyes.canvas.image_renderer",
            suite: "eyes",
            warmup: 10,
            iterations: PerfConfig.scale.scaled(200, min: 60),
            meta: ["size": "286x38"]
        ) {
            PerfMeasure.blackHole(ImageRenderer(content: band).cgImage != nil)
        }
    }

    @Test(.enabled(if: PerfConfig.suiteEnabled("ipc")))
    func wireIPCAndMCPPerf() async throws {
        let clips5k = PerfFixtures.makeClips(count: PerfConfig.scale.scaled(5_000, min: 2_000))
        let model = await MainActor.run { AppModel(clips: clips5k) }

        // 1) WireCoding encode/decode of 500 WireClips
        let wireClips = await MainActor.run { NClipCommands.wireClips(clips5k, limit: 500) }
        let responseEnv = WireResponse.Envelope(response: .clips(wireClips))
        var encodedBytes = Data()
        _ = try PerfMeasure.sync(
            id: "wire.encode.500_clips",
            suite: "ipc",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(80, min: 20),
            meta: ["clips": "\(wireClips.count)"]
        ) {
            encodedBytes = try WireCoding.encode(responseEnv)
            PerfMeasure.blackHole(encodedBytes.count)
        }

        _ = try PerfMeasure.sync(
            id: "wire.decode.500_clips",
            suite: "ipc",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(80, min: 20),
            bytesPerOp: encodedBytes.count,
            meta: ["payloadKB": "\(encodedBytes.count / 1024)"]
        ) {
            let dec = try WireCoding.decode(WireResponse.Envelope.self, from: encodedBytes)
            PerfMeasure.blackHole(dec.version)
        }

        // 2) NClipCommands over 5k clips
        await MainActor.run {
            _ = PerfMeasure.sync(
                id: "ipc.commands.list_500_of_5k",
                suite: "ipc",
                warmup: 3,
                iterations: PerfConfig.scale.scaled(40, min: 12),
                meta: ["totalClips": "\(clips5k.count)"]
            ) {
                PerfMeasure.blackHole(NClipCommands.answer(.list(limit: 500), model: model))
            }

            _ = PerfMeasure.sync(
                id: "ipc.commands.search_5k",
                suite: "ipc",
                warmup: 3,
                iterations: PerfConfig.scale.scaled(40, min: 12),
                meta: ["totalClips": "\(clips5k.count)"]
            ) {
                PerfMeasure.blackHole(NClipCommands.answer(.search(query: "Accelerate", limit: 50), model: model))
            }
        }

        // 3) Real Unix domain socket NClipServer RTT + concurrency (runs off MainActor so server can hop to MainActor!)
        let dir = try PerfFixtures.shortTempDirectory(prefix: "ipc")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockURL = dir.appending(path: "p.sock")
        let server = NClipServer { request in
            await MainActor.run {
                NClipCommands.answer(request, model: model)
            }
        }
        let started = await server.start(at: sockURL)
        #expect(started)

        let client = try Client(path: sockURL.path)
        _ = try PerfMeasure.sync(
            id: "ipc.socket.ping_rtt",
            suite: "ipc",
            warmup: 10,
            iterations: PerfConfig.scale.scaled(200, min: 50)
        ) {
            try client.send(.ping)
            PerfMeasure.blackHole(try client.receive())
        }

        _ = try PerfMeasure.sync(
            id: "ipc.socket.search_rtt",
            suite: "ipc",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(40, min: 12),
            meta: ["totalClips": "\(clips5k.count)"]
        ) {
            try client.send(.search(query: "latency", limit: 50))
            PerfMeasure.blackHole(try client.receive())
        }

        // Concurrent 16-client socket flood using real OS threads (not Swift cooperative pool, which blocking `read()` would starve).
        let sockPath = sockURL.path
        _ = PerfMeasure.sync(
            id: "ipc.socket.concurrent_16x10",
            suite: "ipc",
            warmup: 1,
            iterations: PerfConfig.scale.scaled(8, min: 3),
            meta: ["clients": "16", "reqsPerClient": "10"]
        ) {
            let group = DispatchGroup()
            let completed = OSAllocatedUnfairLock(initialState: 0)
            for _ in 0..<16 {
                group.enter()
                let thread = Thread {
                    defer { group.leave() }
                    guard let c = try? Client(path: sockPath) else { return }
                    var ok = 0
                    for _ in 0..<10 {
                        if (try? c.send(.list(limit: 20))) != nil, (try? c.receive()) != nil {
                            ok += 1
                        }
                    }
                    let done = ok
                    completed.withLock { $0 += done }
                }
                thread.start()
            }
            group.wait()
            PerfMeasure.blackHole(completed.withLock { $0 })
        }

        // 4) MCP JSON-RPC dispatch + redaction
        let (cachedList, cachedSearch) = await MainActor.run {
            (
                NClipCommands.answer(.list(limit: 500), model: model),
                NClipCommands.answer(.search(query: "latency", limit: 500), model: model)
            )
        }
        let firstID = clips5k.first!.id.uuidString
        let mcp = MCPServer { req in
            switch req {
            case .list: return cachedList
            case .search: return cachedSearch
            case .fetch: return .text("OPENAI_API_KEY=sk-test-1234567890abcdef and normal text body")
            default: return .ok
            }
        }
        let searchRPC = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search_clips","arguments":{"query":"latency","kind":"text","limit":20}}}"#
        let getRPC = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_clip","arguments":{"id":"\#(firstID)"}}}"#

        _ = PerfMeasure.sync(
            id: "mcp.tools_call.search_clips",
            suite: "ipc",
            warmup: 10,
            iterations: PerfConfig.scale.scaled(200, min: 50)
        ) {
            PerfMeasure.blackHole(mcp.respond(to: searchRPC))
        }

        _ = PerfMeasure.sync(
            id: "mcp.tools_call.get_clip_redact",
            suite: "ipc",
            warmup: 10,
            iterations: PerfConfig.scale.scaled(400, min: 100)
        ) {
            PerfMeasure.blackHole(mcp.respond(to: getRPC))
        }

        await server.stop()
    }

    @MainActor
    @Test(.enabled(if: PerfConfig.suiteEnabled("model")))
    func appModelAndReducerPerf() {
        let clips10k = PerfFixtures.makeClips(count: PerfConfig.scale.scaled(10_000, min: 4_000))
        let model = AppModel(clips: clips10k)
        model.send(.hotkey)
        let ids = clips10k.map(\.id)

        // 1) Typing search query across 10k clips on MainActor
        model.send(.beginSearch(""))
        #expect(model.state.isSearching)
        let queries = ["a", "ac", "acc", "acce", "accel", "accelerate", "vDSP", "nonexistent_xyz"]
        var qIdx = 0
        _ = PerfMeasure.sync(
            id: "model.search_typing.10k",
            suite: "model",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(70, min: 21),
            meta: ["clips": "\(clips10k.count)"]
        ) {
            let q = queries[qIdx % queries.count]
            qIdx += 1
            model.send(.searchChanged(q))
        }
        model.send(.endSearch)

        // 2) Switching filter tabs across 10k clips
        let filters: [ClipFilter] = [.recent, .images, .links, .colors, .text, .files, .favorites]
        var fIdx = 0
        _ = PerfMeasure.sync(
            id: "model.filter_switch.10k",
            suite: "model",
            warmup: 7,
            iterations: PerfConfig.scale.scaled(70, min: 21),
            meta: ["clips": "\(clips10k.count)"]
        ) {
            let f = filters[fIdx % filters.count]
            fIdx += 1
            model.send(.select(f))
        }
        model.send(.select(.recent))

        // 3) Hover storm (simulating fast pointer sweep across shelf cards)
        var hIdx = 0
        _ = PerfMeasure.sync(
            id: "model.hover_storm.1k",
            suite: "model",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(20, min: 8),
            meta: ["hovers_per_iter": "1000"]
        ) {
            for _ in 0..<1_000 {
                let id = ids[hIdx % min(ids.count, 500)]
                hIdx += 1
                model.send(.hover(id))
            }
        }

        // 4) Pure PanelState reducer throughput
        var state = PanelState()
        state.presentation = .expanded
        state.cursorClipID = ids.first
        _ = PerfMeasure.sync(
            id: "model.panel_reducer.10k_actions",
            suite: "model",
            warmup: 3,
            iterations: PerfConfig.scale.scaled(20, min: 6),
            meta: ["actions_per_iter": "10000"]
        ) {
            var s = state
            for i in 0..<10_000 {
                s = reduce(s, i.isMultiple(of: 2) ? .moveSelection(.next) : .moveSelection(.previous), visible: ids)
            }
            PerfMeasure.blackHole(s.cursorClipID)
        }
    }
}
