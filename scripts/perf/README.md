# Ochi Performance Toolkit (`scripts/perf/ochi-perf`)

End-to-end performance engineering toolkit for **Ochi** across every layer:
Swift release micro/macro benchmarks, scale-cliff & memory-soak torture tests,
isolated live-app launch/idle/IPC/footprint/sample/leaks profiling, Xcode
Instruments (`xctrace`) recording + XML parsing, Rust `ochi-core` benchmarks,
and A/B git-ref comparison with CI regression gating and self-contained HTML reports.

## Quick Start

```bash
# Check hardware, thermal state, power mode, and profiling tools
./scripts/perf/ochi-perf doctor

# Run all Swift release benchmarks (-c release, zero debug distortion)
./scripts/perf/ochi-perf bench

# Run a targeted subset (fast iteration while optimizing)
./scripts/perf/ochi-perf bench search store code --scale quick

# Run torture & scale-cliff suites (50k vectors, 10k SQLite rows, memory soak, socket churn)
./scripts/perf/ochi-perf stress --scale standard

# Profile an isolated release Ochi.app (launch, idle CPU, footprint, sample, leaks, PerfProbe)
./scripts/perf/ochi-perf live --fixture-copies 12 --duration 12

# Safely inspect an already-running Ochi PID (read-only)
./scripts/perf/ochi-perf live --attach "$(pgrep -x Ochi)" --duration 10

# Record & parse Xcode Instruments traces (time, alloc, hitches, power, concurrency, metal, all)
./scripts/perf/ochi-perf trace --template time,hitches --duration 10

# Benchmark Windows Rust core crate (windows/crates/ochi-core)
./scripts/perf/ochi-perf rust

# Compare two saved runs (fails with exit code 2 if regressions exceed threshold)
./scripts/perf/ochi-perf compare base.json cand.json --threshold 10 --html compare.html --fail-on-regression

# Automated git worktree A/B benchmark between any two commits/branches
./scripts/perf/ochi-perf ab origin/main feat/my-opt --suites search,store,code,ipc,model --scale quick

# Full end-to-end audit (bench + stress + live + xctrace + unified JSON/MD/HTML dashboard)
./scripts/perf/ochi-perf all --scale standard
```

## Suites (`OchiPerf`)

Normal `swift test` skips `OchiPerf` in ~1 ms unless `OCHI_PERF=1` is set.

| Suite | Coverage |
|---|---|
| `search` | Literal ASCII/Unicode search (1k–50k clips), `SearchIndex` query/sync/cold-load/delete-rewrite (384-dim), `SearchTokenizer` (250k real vocab or synthetic) |
| `store` | Disk SQLite `ClipStore` unique/dedup upserts, `records()` hydration, `pending()`, `liveBlobFilenames()`, `Retention.idsToPrune` |
| `clipboard` | `ClipClassifier`, `ColorParser`, `LinkParser`, `AddressParser`, `Redaction.mask`, `OpenGraphParser` (120 KB HTML) |
| `code` | `CodeHeuristic`, `HighlightEngine` cold JSC init, known-lang (2 KB & 60 KB), `highlightAuto` (35 languages), isolated HTML-to-spans parser |
| `images` | 4K `Thumbnailer.png`, `BlobStore` write/read, 4K JPEG/HEIC `ImageCompressionService`, `Shrink.image`, Vision `TextRecognizer` (`.fast` & `.accurate`) |
| `capture` | `ExposureShader` Metal compile + 120 GPU frames (`MTLTexture` + completion), `Shrink.video` (1080p60 synthetic MOV) |
| `eyes` | `OchiEyes` `EyeClock(.manual)` scenarios (awake, 20 Hz pointer storm, asleep) + SwiftUI `EyeBand` `ImageRenderer` |
| `ipc` | `WireCoding` 500-clip encode/decode, `NClipCommands` (5k clips), Unix socket `NClipServer` RTT & 16-client concurrent flood, `MCPServer` JSON-RPC + redaction |
| `model` | `AppModel` typing/filter switching (10k clips), 1k hover storm, pure `PanelState` reducer (10k actions) |
| `stress` | Scale cliffs (`store.records` 500→10k, `search.index` 1k→50k), `ThumbnailCache` memory soak, `NClipServer` thread churn |

## Live Instrumentation (`PerfProbe`)

`PerfProbe` stays zero-overhead unless `NOTCH_PERF_PROBE=1` is set:

- `NOTCH_PERF_PROBE=1` — enables span timings, percentiles (`p50`/`p95`/`p99`/`max`), named `OSSignposter` intervals (`com.ochi.app`), and Darwin `task_vm_info` / `getrusage` vitals.
- `NOTCH_PERF_FORMAT=json` — outputs NDJSON snapshots on `SIGUSR1` (also auto-enabled when `NOTCH_PERF_OUT` ends in `.json`/`.jsonl`).
- `NOTCH_PERF_OUT=/path/to/probe.json` — destination file for `SIGUSR1` dumps.
- `NOTCH_PRINT_CHANGES=1` — enables SwiftUI `Self._printChanges()` logging on `ClipTile`.
