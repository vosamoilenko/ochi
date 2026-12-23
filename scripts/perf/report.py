#!/usr/bin/env python3
"""Unified JSON normalizer, A/B comparator, regression gate, and HTML/Markdown report builder for Ochi Perf."""

from __future__ import annotations

import argparse
import datetime as dt
import html
import json
import math
import statistics
import subprocess
import sys
from pathlib import Path
from typing import Any


def git_info(repo_dir: Path) -> dict[str, str]:
    def run(args: list[str]) -> str:
        proc = subprocess.run(["git", "-C", str(repo_dir), *args], capture_output=True, text=True)
        return proc.stdout.strip() if proc.returncode == 0 else ""

    return {
        "sha": run(["rev-parse", "--short", "HEAD"]),
        "branch": run(["rev-parse", "--abbrev-ref", "HEAD"]),
        "dirty": "true" if bool(run(["status", "--porcelain"])) else "false",
    }


def load_jsonl_bench(path: Path) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    host: dict[str, Any] = {}
    results: list[dict[str, Any]] = []
    if not path.exists():
        return host, results
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        obj = json.loads(line)
        if obj.get("type") == "host":
            host = obj.get("host", {})
        elif obj.get("type") == "result":
            results.append(obj["result"])
    return host, results


def load_report(path: Path) -> dict[str, Any]:
    raw = path.read_text(encoding="utf-8").strip()
    if raw.startswith("{") and "\n{" not in raw:
        data = json.loads(raw)
        if "benchmarks" in data:
            return data
    host, results = load_jsonl_bench(path)
    return {
        "schemaVersion": 1,
        "generatedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
        "host": host,
        "benchmarks": results,
    }


def diagnose_findings(report: dict[str, Any]) -> list[dict[str, str]]:
    findings: list[dict[str, str]] = []
    benches = {b["id"]: b for b in report.get("benchmarks", [])}

    # Check frame-budget breaches (> 16.67ms) on MainActor UI/model paths
    for bid in ("model.search_typing.10k", "model.filter_switch.10k", "ipc.commands.list_500_of_5k", "ipc.commands.search_5k"):
        if bid in benches and benches[bid]["p95Ms"] > 16.67:
            findings.append({
                "severity": "high",
                "area": "MainActor / Frame Budget",
                "metric": bid,
                "detail": f"p95={benches[bid]['p95Ms']:.2f} ms exceeds 16.67ms (60Hz) frame budget",
            })

    # Check vector search latency
    if "search.index.query.10k" in benches and benches["search.index.query.10k"]["p50Ms"] > 1.0:
        findings.append({
            "severity": "high",
            "area": "Semantic Search",
            "metric": "search.index.query.10k",
            "detail": f"p50={benches['search.index.query.10k']['p50Ms']:.2f} ms for 10k vectors (contiguous vDSP_mmul target < 0.25 ms)",
        })

    # Check HTML-to-spans regex overhead
    if "code.highlight.html_to_spans_80kb" in benches and benches["code.highlight.html_to_spans_80kb"]["p50Ms"] > 5.0:
        findings.append({
            "severity": "medium",
            "area": "Code Highlighting",
            "metric": "code.highlight.html_to_spans_80kb",
            "detail": f"p50={benches['code.highlight.html_to_spans_80kb']['p50Ms']:.2f} ms parsing highlighted HTML spans (per-tag regex)",
        })

    # Check SQLite records() scaling
    for bid in ("store.records.2k", "stress.store.records.5000", "stress.store.records.10000"):
        if bid in benches and benches[bid]["p50Ms"] > 30.0:
            findings.append({
                "severity": "high",
                "area": "SQLite / SwiftData",
                "metric": bid,
                "detail": f"p50={benches[bid]['p50Ms']:.2f} ms hydrating full history (unpaginated records() fetch)",
            })

    # Check live app footprint, idle CPU, leaks
    live = report.get("live", {})
    if live:
        fp_mb = live.get("footprint", {}).get("physFootprintMB", 0)
        gfx_mb = live.get("footprint", {}).get("graphicsMB", 0)
        idle_cpu = live.get("idle", {}).get("avgCpuPct", 0)
        leak_count = live.get("leaks", {}).get("leakCount", 0)
        if fp_mb > 120:
            findings.append({
                "severity": "high",
                "area": "Live Memory Footprint",
                "metric": "live.physFootprintMB",
                "detail": f"Physical footprint is {fp_mb:.1f} MB (graphics unmapped: {gfx_mb:.1f} MB)",
            })
        if idle_cpu > 1.5:
            findings.append({
                "severity": "high",
                "area": "Idle Energy / CPU",
                "metric": "live.idle.avgCpuPct",
                "detail": f"Idle CPU averaged {idle_cpu:.2f}% while untouched",
            })
        if leak_count and leak_count > 0:
            findings.append({
                "severity": "high",
                "area": "Memory Leaks",
                "metric": "live.leaks.leakCount",
                "detail": f"leaks(1) reported {leak_count} leak(s) ({live.get('leaks', {}).get('leakedBytes', 0)} bytes)",
            })

    return findings


def compare_reports(base: dict[str, Any], cand: dict[str, Any], threshold_pct: float) -> dict[str, Any]:
    base_map = {b["id"]: b for b in base.get("benchmarks", [])}
    cand_map = {b["id"]: b for b in cand.get("benchmarks", [])}
    all_ids = sorted(set(base_map) | set(cand_map))

    rows: list[dict[str, Any]] = []
    regressions: list[dict[str, Any]] = []
    improvements: list[dict[str, Any]] = []

    for bid in all_ids:
        b = base_map.get(bid)
        c = cand_map.get(bid)
        if not b or not c:
            rows.append({
                "id": bid,
                "suite": (c or b)["suite"],
                "baseP50": b["p50Ms"] if b else None,
                "candP50": c["p50Ms"] if c else None,
                "deltaPct": None,
                "speedup": None,
                "status": "added" if c else "removed",
            })
            continue
        bp = b["p50Ms"]
        cp = c["p50Ms"]
        delta_pct = ((cp - bp) / bp * 100.0) if bp > 0 else 0.0
        speedup = (bp / cp) if cp > 0 else 1.0
        if delta_pct > threshold_pct:
            status = "regressed"
            regressions.append({"id": bid, "baseP50": bp, "candP50": cp, "deltaPct": delta_pct})
        elif delta_pct < -threshold_pct:
            status = "improved"
            improvements.append({"id": bid, "baseP50": bp, "candP50": cp, "deltaPct": delta_pct, "speedup": speedup})
        else:
            status = "same"
        rows.append({
            "id": bid,
            "suite": c["suite"],
            "baseP50": bp,
            "candP50": cp,
            "baseP95": b["p95Ms"],
            "candP95": c["p95Ms"],
            "deltaPct": round(delta_pct, 2),
            "speedup": round(speedup, 2),
            "status": status,
        })

    return {
        "schemaVersion": 1,
        "thresholdPct": threshold_pct,
        "baseline": {"git": base.get("git", {}), "host": base.get("host", {})},
        "candidate": {"git": cand.get("git", {}), "host": cand.get("host", {})},
        "rows": rows,
        "regressions": regressions,
        "improvements": improvements,
    }


def render_markdown_single(report: dict[str, Any]) -> str:
    host = report.get("host", {})
    git = report.get("git", {})
    lines = [
        "# Ochi Performance Report",
        "",
        f"- **Git:** `{git.get('branch', '?')}` @ `{git.get('sha', '?')}`",
        f"- **Host:** {host.get('cpuBrand', 'Apple Silicon')} ({host.get('cpuCores', '?')} cores) | `{host.get('buildConfig', 'release')}` | scale=`{host.get('scale', 'standard')}`",
        f"- **Generated:** {report.get('generatedAt', '')}",
        "",
    ]

    findings = report.get("findings") or diagnose_findings(report)
    if findings:
        lines += ["## Key Bottlenecks Detected", ""]
        for f in findings:
            lines.append(f"- **[{f['severity'].upper()}] {f['area']}** (`{f['metric']}`): {f['detail']}")
        lines.append("")

    benches = report.get("benchmarks", [])
    if benches:
        lines += [
            "## Release Benchmarks (`OchiPerf`)",
            "",
            "| Benchmark | Suite | p50 (ms) | p95 (ms) | max (ms) | ops/s | CPU (ms) | Footprint (MB) |",
            "|---|---|---:|---:|---:|---:|---:|---:|",
        ]
        for b in benches:
            cpu = b.get("cpuUserMs", 0) + b.get("cpuSysMs", 0)
            mem = b.get("footprintAfterBytes", 0) / 1_048_576.0
            lines.append(
                f"| `{b['id']}` | {b['suite']} | {b['p50Ms']:.3f} | {b['p95Ms']:.3f} | {b['maxMs']:.3f} | {b['opsPerSec']:.1f} | {cpu:.1f} | {mem:.1f} |"
            )
        lines.append("")

    live = report.get("live")
    if live:
        lines += ["## Live App Profile", ""]
        if "launch" in live and live["launch"]:
            lines.append("### Launch Timings")
            for k, v in live["launch"].items():
                lines.append(f"- `{k}`: **{v}**")
            lines.append("")
        if "footprint" in live and live["footprint"]:
            fp = live["footprint"]
            lines.append(
                f"- **Footprint:** `{fp.get('physFootprintMB', 0):.1f} MB` (peak `{fp.get('peakMB', 0):.1f} MB`, graphics `{fp.get('graphicsMB', 0):.1f} MB`, malloc `{fp.get('mallocMB', 0):.1f} MB`, neural peak `{fp.get('neuralPeakMB', 0):.1f} MB`)"
            )
        if "idle" in live and live["idle"]:
            idle = live["idle"]
            lines.append(
                f"- **Idle Soak:** avg CPU `{idle.get('avgCpuPct', 0):.2f}%`, max CPU `{idle.get('maxCpuPct', 0):.2f}%`, avg RSS `{idle.get('avgRssMB', 0):.1f} MB`, threads `{idle.get('threads', 0)}`"
            )
        if "leaks" in live and live["leaks"]:
            lk = live["leaks"]
            lines.append(f"- **Leaks:** `{lk.get('leakCount', '?')}` leaks (`{lk.get('leakedBytes', 0)}` bytes)")
        lines.append("")

    traces = report.get("traces", [])
    if traces:
        lines += ["## Instruments (`xctrace`) Summaries", ""]
        for tr in traces:
            lines.append(f"### `{tr.get('traceName', 'trace')}`")
            tp = tr.get("timeProfile", {})
            if tp:
                lines.append(f"- Samples: `{tp.get('sampleCount', 0)}`")
                top_ochi = tp.get("topOchiSymbolsMs", [])[:8]
                if top_ochi:
                    lines.append("- Top Ochi frames (inclusive ms):")
                    for sym in top_ochi:
                        lines.append(f"  - `{sym['symbol']}` — `{sym['ms']} ms`")
            ht = tr.get("hitches", {})
            if ht:
                lines.append(f"- Hitches: `{ht.get('hitchCount', 0)}` (total `{ht.get('hitchTotalMs', 0)} ms`, max `{ht.get('hitchMaxMs', 0)} ms`)")
            lines.append("")

    return "\n".join(lines) + "\n"


def render_markdown_compare(comp: dict[str, Any]) -> str:
    b_git = comp["baseline"].get("git", {})
    c_git = comp["candidate"].get("git", {})
    lines = [
        "# Ochi A/B Performance Comparison",
        "",
        f"- **Baseline:** `{b_git.get('branch', '?')}` @ `{b_git.get('sha', '?')}`",
        f"- **Candidate:** `{c_git.get('branch', '?')}` @ `{c_git.get('sha', '?')}`",
        f"- **Regression Threshold:** `>{comp['thresholdPct']}%`",
        f"- **Summary:** `{len(comp['improvements'])}` improved, `{len(comp['regressions'])}` regressed, `{len(comp['rows'])}` total",
        "",
        "| Benchmark | Suite | Baseline p50 (ms) | Candidate p50 (ms) | Delta | Speedup | Status |",
        "|---|---|---:|---:|---:|---:|---|",
    ]
    for r in comp["rows"]:
        bp = f"{r['baseP50']:.3f}" if r["baseP50"] is not None else "—"
        cp = f"{r['candP50']:.3f}" if r["candP50"] is not None else "—"
        dp = f"{r['deltaPct']:+.1f}%" if r["deltaPct"] is not None else "—"
        sp = f"{r['speedup']:.2f}x" if r["speedup"] is not None else "—"
        lines.append(f"| `{r['id']}` | {r['suite']} | {bp} | {cp} | {dp} | {sp} | **{r['status']}** |")
    return "\n".join(lines) + "\n"


def svg_bar_chart(items: list[tuple[str, float, str]], title: str, unit: str = "ms") -> str:
    if not items:
        return ""
    max_val = max((v for _, v, _ in items), default=1.0) or 1.0
    row_h = 26
    pad_top = 28
    height = pad_top + len(items) * row_h + 12
    label_w = 240
    bar_max = 360
    width = label_w + bar_max + 90
    parts = [
        f'<svg viewBox="0 0 {width} {height}" width="100%" height="{height}" role="img" aria-label="{html.escape(title)}">',
        f'<text x="0" y="16" fill="var(--foreground)" font-size="13" font-weight="600">{html.escape(title)}</text>',
    ]
    for i, (label, val, color) in enumerate(items):
        y = pad_top + i * row_h
        w = max(2.0, (val / max_val) * bar_max)
        parts.append(
            f'<text x="{label_w - 8}" y="{y + 15}" text-anchor="end" fill="var(--muted-foreground, var(--foreground))" font-family="var(--font-mono, monospace)" font-size="11">{html.escape(label[:34])}</text>'
        )
        parts.append(
            f'<rect x="{label_w}" y="{y + 4}" width="{w:.1f}" height="15" rx="3" fill="{color}" />'
        )
        parts.append(
            f'<text x="{label_w + w + 6:.1f}" y="{y + 15}" fill="var(--foreground)" font-family="var(--font-mono, monospace)" font-size="11">{val:.2f} {unit}</text>'
        )
    parts.append("</svg>")
    return "\n".join(parts)


def render_html_single(report: dict[str, Any]) -> str:
    benches = report.get("benchmarks", [])
    findings = report.get("findings") or diagnose_findings(report)
    host = report.get("host", {})
    git = report.get("git", {})
    live = report.get("live", {})

    slowest = sorted(benches, key=lambda b: b["p50Ms"], reverse=True)[:12]
    slowest_svg = svg_bar_chart(
        [(b["id"], b["p50Ms"], "var(--destructive, #ef4444)" if b["p50Ms"] > 16.67 else "var(--chart-1, #cf6e53)") for b in slowest],
        "Top 12 Slowest Benchmarks (p50 ms)",
    )

    # Footprint stacked bar if live data exists
    fp_html = ""
    fp = live.get("footprint", {}) if live else {}
    if fp:
        cats = [
            ("Graphics (unmapped)", fp.get("graphicsMB", 0), "var(--destructive, #ef4444)"),
            ("Malloc", fp.get("mallocMB", 0), "var(--warning, #f59e0b)"),
            ("Image IO", fp.get("imageIOMB", 0), "var(--chart-3, #8271c7)"),
            ("IOAccelerator", fp.get("ioAcceleratorMB", 0), "var(--info, #3b82f6)"),
            ("Other", max(0.0, fp.get("physFootprintMB", 0) - fp.get("graphicsMB", 0) - fp.get("mallocMB", 0) - fp.get("imageIOMB", 0) - fp.get("ioAcceleratorMB", 0)), "var(--muted, #64748b)"),
        ]
        fp_svg = svg_bar_chart([(k, v, c) for k, v, c in cats if v > 0.1], "Live Physical Memory Footprint Breakdown (MB)", unit="MB")
        fp_html = f'<div class="card">{fp_svg}</div>'

    finding_items = "".join(
        f'<li><span class="badge badge-{html.escape(f["severity"])}">{html.escape(f["severity"].upper())}</span> '
        f'<strong>{html.escape(f["area"])}</strong> <code>{html.escape(f["metric"])}</code> — {html.escape(f["detail"])}</li>'
        for f in findings
    ) or "<li>No budget breaches detected.</li>"

    rows_html = []
    for b in benches:
        cpu = b.get("cpuUserMs", 0) + b.get("cpuSysMs", 0)
        mem = b.get("footprintAfterBytes", 0) / 1_048_576.0
        rows_html.append(
            f'<tr data-suite="{html.escape(b["suite"])}">'
            f'<td><code>{html.escape(b["id"])}</code></td>'
            f'<td>{html.escape(b["suite"])}</td>'
            f'<td class="num">{b["p50Ms"]:.3f}</td>'
            f'<td class="num">{b["p95Ms"]:.3f}</td>'
            f'<td class="num">{b["maxMs"]:.3f}</td>'
            f'<td class="num">{b["opsPerSec"]:.1f}</td>'
            f'<td class="num">{cpu:.1f}</td>'
            f'<td class="num">{mem:.1f}</td>'
            f"</tr>"
        )

    suites = sorted({b["suite"] for b in benches})
    suite_buttons = '<button class="pill active" onclick="filterSuite(\'all\', this)">All</button>' + "".join(
        f'<button class="pill" onclick="filterSuite(\'{html.escape(s)}\', this)">{html.escape(s)}</button>'
        for s in suites
    )

    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Ochi Performance Report</title>
<style>
  :root {{ color-scheme: dark light; }}
  body {{ font-family: var(--font-sans, -apple-system, BlinkMacSystemFont, sans-serif); color: var(--foreground, #e5e7eb); margin: 0; line-height: 1.45; }}
  .wrap {{ display: flex; flex-direction: column; gap: 16px; }}
  .grid {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 12px; }}
  .card {{ background: var(--card, rgba(255,255,255,0.04)); border: 1px solid var(--border, rgba(255,255,255,0.12)); border-radius: var(--radius, 10px); padding: 16px; }}
  .kpi-label {{ font-size: 11px; text-transform: uppercase; letter-spacing: 0.05em; opacity: 0.7; }}
  .kpi-val {{ font-size: 22px; font-weight: 700; margin-top: 4px; font-variant-numeric: tabular-nums; }}
  .badge {{ display: inline-block; padding: 2px 7px; border-radius: 999px; font-size: 11px; font-weight: 700; }}
  .badge-high {{ background: var(--destructive-surface, rgba(239,68,68,0.18)); color: var(--destructive, #f87171); }}
  .badge-medium {{ background: var(--warning-surface, rgba(245,158,11,0.18)); color: var(--warning, #fbbf24); }}
  .controls {{ display: flex; flex-wrap: wrap; gap: 6px; margin-bottom: 10px; }}
  .pill {{ border: 1px solid var(--border, rgba(255,255,255,0.15)); background: transparent; color: inherit; padding: 4px 10px; border-radius: 999px; cursor: pointer; font-size: 12px; }}
  .pill.active {{ background: var(--primary, #3b82f6); color: var(--primary-foreground, #fff); border-color: transparent; }}
  .table-wrap {{ overflow-x: auto; }}
  table {{ width: 100%; border-collapse: collapse; font-size: 12px; }}
  th, td {{ padding: 7px 8px; border-bottom: 1px solid var(--border, rgba(255,255,255,0.08)); text-align: left; }}
  th {{ font-weight: 600; opacity: 0.75; }}
  td.num, th.num {{ text-align: right; font-family: var(--font-mono, monospace); font-variant-numeric: tabular-nums; }}
  code {{ font-family: var(--font-mono, monospace); font-size: 11.5px; }}
  ul {{ margin: 8px 0 0 18px; padding: 0; }}
  li {{ margin-bottom: 6px; }}
</style>
</head>
<body>
<div class="wrap">
  <div class="grid">
    <div class="card"><div class="kpi-label">Benchmarks</div><div class="kpi-val">{len(benches)}</div></div>
    <div class="card"><div class="kpi-label">Hardware</div><div class="kpi-val" style="font-size:15px">{html.escape(str(host.get("cpuBrand", "Apple Silicon")))}</div></div>
    <div class="card"><div class="kpi-label">Git Ref</div><div class="kpi-val" style="font-size:15px">{html.escape(str(git.get("branch", "?")))}@{html.escape(str(git.get("sha", "?")))}</div></div>
    <div class="card"><div class="kpi-label">Findings</div><div class="kpi-val">{len(findings)}</div></div>
  </div>
  <div class="card"><strong>Bottlenecks &amp; Budget Findings</strong><ul>{finding_items}</ul></div>
  <div class="card">{slowest_svg}</div>
  {fp_html}
  <div class="card">
    <div class="controls">{suite_buttons}</div>
    <div class="table-wrap">
      <table>
        <thead><tr><th>Benchmark</th><th>Suite</th><th class="num">p50 ms</th><th class="num">p95 ms</th><th class="num">max ms</th><th class="num">ops/s</th><th class="num">CPU ms</th><th class="num">Mem MB</th></tr></thead>
        <tbody id="bench-body">{"".join(rows_html)}</tbody>
      </table>
    </div>
  </div>
</div>
<script>
function filterSuite(suite, btn) {{
  document.querySelectorAll('.pill').forEach(b => b.classList.remove('active'));
  btn.classList.add('active');
  document.querySelectorAll('#bench-body tr').forEach(tr => {{
    tr.style.display = (suite === 'all' || tr.dataset.suite === suite) ? '' : 'none';
  }});
}}
</script>
</body>
</html>
"""


def render_html_compare(comp: dict[str, Any]) -> str:
    rows = comp["rows"]
    changed = [r for r in rows if r["deltaPct"] is not None and abs(r["deltaPct"]) >= 3.0]
    changed.sort(key=lambda r: r["deltaPct"])
    bars = [
        (
            r["id"],
            abs(r["deltaPct"]),
            "var(--success, #22c55e)" if r["deltaPct"] < 0 else "var(--destructive, #ef4444)",
        )
        for r in changed[:16]
    ]
    chart = svg_bar_chart(bars, "Largest p50 Latency Shifts (green = faster, red = slower)", unit="%")

    tr_html = []
    for r in rows:
        bp = f"{r['baseP50']:.3f}" if r["baseP50"] is not None else "—"
        cp = f"{r['candP50']:.3f}" if r["candP50"] is not None else "—"
        dp = f"{r['deltaPct']:+.1f}%" if r["deltaPct"] is not None else "—"
        sp = f"{r['speedup']:.2f}x" if r["speedup"] is not None else "—"
        cls = r["status"]
        tr_html.append(
            f'<tr><td><code>{html.escape(r["id"])}</code></td><td>{html.escape(r["suite"])}</td>'
            f'<td class="num">{bp}</td><td class="num">{cp}</td>'
            f'<td class="num st-{cls}">{dp}</td><td class="num st-{cls}">{sp}</td>'
            f'<td class="st-{cls}">{cls}</td></tr>'
        )

    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Ochi A/B Perf Comparison</title>
<style>
  :root {{ color-scheme: dark light; }}
  body {{ font-family: var(--font-sans, -apple-system, BlinkMacSystemFont, sans-serif); color: var(--foreground, #e5e7eb); margin: 0; line-height: 1.45; }}
  .wrap {{ display: flex; flex-direction: column; gap: 16px; }}
  .grid {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 12px; }}
  .card {{ background: var(--card, rgba(255,255,255,0.04)); border: 1px solid var(--border, rgba(255,255,255,0.12)); border-radius: var(--radius, 10px); padding: 16px; }}
  .kpi-label {{ font-size: 11px; text-transform: uppercase; letter-spacing: 0.05em; opacity: 0.7; }}
  .kpi-val {{ font-size: 22px; font-weight: 700; margin-top: 4px; }}
  .st-improved {{ color: var(--success, #22c55e); font-weight: 600; }}
  .st-regressed {{ color: var(--destructive, #ef4444); font-weight: 600; }}
  .table-wrap {{ overflow-x: auto; }}
  table {{ width: 100%; border-collapse: collapse; font-size: 12px; }}
  th, td {{ padding: 7px 8px; border-bottom: 1px solid var(--border, rgba(255,255,255,0.08)); text-align: left; }}
  td.num, th.num {{ text-align: right; font-family: var(--font-mono, monospace); font-variant-numeric: tabular-nums; }}
  code {{ font-family: var(--font-mono, monospace); font-size: 11.5px; }}
</style>
</head>
<body>
<div class="wrap">
  <div class="grid">
    <div class="card"><div class="kpi-label">Improved (&gt;{comp["thresholdPct"]}%)</div><div class="kpi-val st-improved">{len(comp["improvements"])}</div></div>
    <div class="card"><div class="kpi-label">Regressed (&gt;{comp["thresholdPct"]}%)</div><div class="kpi-val st-regressed">{len(comp["regressions"])}</div></div>
    <div class="card"><div class="kpi-label">Total Metrics</div><div class="kpi-val">{len(rows)}</div></div>
  </div>
  <div class="card">{chart}</div>
  <div class="card">
    <div class="table-wrap">
      <table>
        <thead><tr><th>Benchmark</th><th>Suite</th><th class="num">Base p50</th><th class="num">Cand p50</th><th class="num">Delta</th><th class="num">Speedup</th><th>Status</th></tr></thead>
        <tbody>{"".join(tr_html)}</tbody>
      </table>
    </div>
  </div>
</div>
</body>
</html>
"""


def cmd_merge(args: argparse.Namespace) -> int:
    repo = Path(args.repo).resolve()
    host: dict[str, Any] = {}
    benchmarks: list[dict[str, Any]] = []
    for p_str in args.jsonl or []:
        h, res = load_jsonl_bench(Path(p_str))
        if h:
            host = h
        benchmarks.extend(res)

    live = json.loads(Path(args.live).read_text(encoding="utf-8")) if args.live and Path(args.live).exists() else None
    traces = [json.loads(Path(t).read_text(encoding="utf-8")) for t in (args.trace or []) if Path(t).exists()]
    rust = json.loads(Path(args.rust).read_text(encoding="utf-8")) if args.rust and Path(args.rust).exists() else None
    if rust and "benchmarks" in rust:
        benchmarks.extend(rust["benchmarks"])

    report: dict[str, Any] = {
        "schemaVersion": 1,
        "generatedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
        "git": git_info(repo),
        "host": host,
        "benchmarks": benchmarks,
    }
    if live:
        report["live"] = live
    if traces:
        report["traces"] = traces
    report["findings"] = diagnose_findings(report)

    out_json = Path(args.out)
    out_json.parent.mkdir(parents=True, exist_ok=True)
    out_json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    if args.md:
        Path(args.md).write_text(render_markdown_single(report), encoding="utf-8")
    if args.html:
        Path(args.html).write_text(render_html_single(report), encoding="utf-8")

    print(f"Wrote {out_json} ({len(benchmarks)} benchmarks, {len(report['findings'])} findings)")
    return 0


def cmd_compare(args: argparse.Namespace) -> int:
    base = load_report(Path(args.baseline))
    cand = load_report(Path(args.candidate))
    comp = compare_reports(base, cand, args.threshold)

    md = render_markdown_compare(comp)
    print(md)

    if args.out:
        Path(args.out).parent.mkdir(parents=True, exist_ok=True)
        Path(args.out).write_text(json.dumps(comp, indent=2) + "\n", encoding="utf-8")
    if args.md:
        Path(args.md).parent.mkdir(parents=True, exist_ok=True)
        Path(args.md).write_text(md, encoding="utf-8")
    if args.html:
        Path(args.html).parent.mkdir(parents=True, exist_ok=True)
        Path(args.html).write_text(render_html_compare(comp), encoding="utf-8")

    if args.fail_on_regression and comp["regressions"]:
        print(f"FAIL: {len(comp['regressions'])} benchmark(s) regressed past {args.threshold}%", file=sys.stderr)
        return 2
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Ochi performance report builder and A/B comparator.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    m = sub.add_parser("merge", help="Merge JSONL/live/trace/rust artifacts into a unified report.")
    m.add_argument("--repo", default=".")
    m.add_argument("--jsonl", action="append")
    m.add_argument("--live")
    m.add_argument("--trace", action="append")
    m.add_argument("--rust")
    m.add_argument("--out", required=True)
    m.add_argument("--md")
    m.add_argument("--html")
    m.set_defaults(func=cmd_merge)

    c = sub.add_parser("compare", help="Compare baseline vs candidate perf JSON reports.")
    c.add_argument("baseline")
    c.add_argument("candidate")
    c.add_argument("--threshold", type=float, default=10.0)
    c.add_argument("--out")
    c.add_argument("--md")
    c.add_argument("--html")
    c.add_argument("--fail-on-regression", action="store_true")
    c.set_defaults(func=cmd_compare)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
