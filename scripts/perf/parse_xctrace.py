#!/usr/bin/env python3
"""Parse Xcode Instruments (.trace) bundles exported via `xcrun xctrace export`."""

from __future__ import annotations

import argparse
import collections
import json
import os
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any


def run_xctrace_export(trace_path: str, args: list[str]) -> str:
    cmd = ["xcrun", "xctrace", "export", "--input", trace_path, *args]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        return ""
    return proc.stdout


def parse_toc(trace_path: str) -> list[dict[str, str]]:
    xml_text = run_xctrace_export(trace_path, ["--toc"])
    if not xml_text.strip():
        return []
    root = ET.fromstring(xml_text)
    tables: list[dict[str, str]] = []
    for table in root.findall(".//table"):
        schema = table.attrib.get("schema", "")
        if schema:
            tables.append({"schema": schema, **table.attrib})
    return tables


def build_ref_index(root: ET.Element) -> dict[str, ET.Element]:
    index: dict[str, ET.Element] = {}
    for elem in root.iter():
        eid = elem.attrib.get("id")
        if eid is not None:
            index[eid] = elem
    return index


def resolve(elem: ET.Element, index: dict[str, ET.Element]) -> ET.Element:
    ref = elem.attrib.get("ref")
    if ref is not None and ref in index:
        return index[ref]
    return elem


def parse_time_profile(trace_path: str) -> dict[str, Any]:
    xpath = '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'
    xml_text = run_xctrace_export(trace_path, ["--xpath", xpath])
    if not xml_text.strip():
        return {}
    root = ET.fromstring(xml_text)
    index = build_ref_index(root)

    inclusive_counts: collections.Counter[str] = collections.Counter()
    self_counts: collections.Counter[str] = collections.Counter()
    ochi_counts: collections.Counter[str] = collections.Counter()
    total_samples = 0

    for row in root.findall(".//row"):
        weight_ms = 1.0
        w_el = row.find("weight")
        if w_el is not None:
            w_resolved = resolve(w_el, index)
            try:
                # xctrace weight is in nanoseconds
                weight_ms = float(w_resolved.text or "1000000") / 1_000_000.0
            except ValueError:
                weight_ms = 1.0

        bt_el = row.find("tagged-backtrace")
        if bt_el is None:
            bt_el = row.find("backtrace")
        if bt_el is None:
            continue
        bt = resolve(bt_el, index)
        frames = [resolve(f, index) for f in bt.findall("frame")]
        if not frames:
            continue

        total_samples += 1
        seen_in_stack: set[str] = set()
        for idx_frame, frame in enumerate(frames):
            name = frame.attrib.get("name", "<unknown>")
            binary_el = frame.find("binary")
            binary = ""
            if binary_el is not None:
                binary = resolve(binary_el, index).attrib.get("name", "")
            label = f"{name} [{binary}]" if binary else name
            if idx_frame == 0:
                self_counts[label] += weight_ms
            if label not in seen_in_stack:
                seen_in_stack.add(label)
                inclusive_counts[label] += weight_ms
                if "Ochi" in binary or "Ochi" in name or "Capture" in name:
                    ochi_counts[label] += weight_ms

    return {
        "sampleCount": total_samples,
        "topSelfMs": [{"symbol": k, "ms": round(v, 2)} for k, v in self_counts.most_common(20)],
        "topInclusiveMs": [{"symbol": k, "ms": round(v, 2)} for k, v in inclusive_counts.most_common(20)],
        "topOchiSymbolsMs": [{"symbol": k, "ms": round(v, 2)} for k, v in ochi_counts.most_common(20)],
    }


def parse_hitches(trace_path: str, schemas: set[str]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for schema in ("hitches", "core-animation-fps", "frame-lifetimes"):
        if schema not in schemas:
            continue
        xpath = f'/trace-toc/run[@number="1"]/data/table[@schema="{schema}"]'
        xml_text = run_xctrace_export(trace_path, ["--xpath", xpath])
        if not xml_text.strip():
            continue
        root = ET.fromstring(xml_text)
        index = build_ref_index(root)
        rows = root.findall(".//row")
        if schema == "hitches":
            durations_ms: list[float] = []
            for row in rows:
                for dur in row.findall("duration"):
                    d = resolve(dur, index)
                    try:
                        durations_ms.append(float(d.text or "0") / 1_000_000.0)
                    except ValueError:
                        pass
            result["hitchCount"] = len(rows)
            result["hitchTotalMs"] = round(sum(durations_ms), 2)
            result["hitchMaxMs"] = round(max(durations_ms), 2) if durations_ms else 0.0
        elif schema == "core-animation-fps":
            fps_vals: list[float] = []
            for row in rows:
                for child in row:
                    r = resolve(child, index)
                    if child.tag in ("fps", "frames-per-second") or "fps" in (r.attrib.get("fmt", "").lower()):
                        try:
                            fps_vals.append(float(r.text or "0"))
                        except ValueError:
                            pass
            if fps_vals:
                result["fpsSamples"] = len(fps_vals)
                result["fpsAvg"] = round(sum(fps_vals) / len(fps_vals), 2)
                result["fpsMin"] = round(min(fps_vals), 2)
                result["fpsMax"] = round(max(fps_vals), 2)
    return result


def parse_signposts(trace_path: str, schemas: set[str]) -> list[dict[str, Any]]:
    schema = "os-signpost-interval" if "os-signpost-interval" in schemas else (
        "os-signpost" if "os-signpost" in schemas else None
    )
    if not schema:
        return []
    xpath = f'/trace-toc/run[@number="1"]/data/table[@schema="{schema}"]'
    xml_text = run_xctrace_export(trace_path, ["--xpath", xpath])
    if not xml_text.strip():
        return []
    root = ET.fromstring(xml_text)
    index = build_ref_index(root)
    by_name: dict[str, list[float]] = collections.defaultdict(list)
    for row in root.findall(".//row"):
        sub_el = row.find("subsystem")
        subsystem = resolve(sub_el, index).text if sub_el is not None else ""
        if subsystem and "ochi" not in subsystem.lower():
            continue
        name_el = row.find("name") or row.find("string")
        name = (resolve(name_el, index).text or "signpost") if name_el is not None else "signpost"
        dur_el = row.find("duration")
        if dur_el is not None:
            try:
                by_name[name].append(float(resolve(dur_el, index).text or "0") / 1_000_000.0)
            except ValueError:
                pass
    summary: list[dict[str, Any]] = []
    for name, vals in sorted(by_name.items(), key=lambda kv: -sum(kv[1])):
        vals.sort()
        summary.append({
            "name": name,
            "count": len(vals),
            "totalMs": round(sum(vals), 3),
            "p50Ms": round(vals[len(vals) // 2], 3),
            "maxMs": round(vals[-1], 3),
        })
    return summary[:30]


def parse_allocations(trace_path: str, schemas: set[str]) -> dict[str, Any]:
    for schema in ("allocations-statistics", "alloc-statistics", "vm-tracker"):
        if schema in schemas:
            xpath = f'/trace-toc/run[@number="1"]/data/table[@schema="{schema}"]'
            xml_text = run_xctrace_export(trace_path, ["--xpath", xpath])
            if not xml_text.strip():
                continue
            root = ET.fromstring(xml_text)
            rows = root.findall(".//row")
            return {"schema": schema, "rowCount": len(rows)}
    return {}


def parse_process_cpu(trace_path: str, schemas: set[str]) -> dict[str, Any]:
    if "ProcessCPUUsage" not in schemas:
        return {}
    xpath = '/trace-toc/run[@number="1"]/data/table[@schema="ProcessCPUUsage"]'
    xml_text = run_xctrace_export(trace_path, ["--xpath", xpath])
    if not xml_text.strip():
        return {}
    root = ET.fromstring(xml_text)
    index = build_ref_index(root)
    vals: list[float] = []
    for row in root.findall(".//row"):
        el = row.find("system-cpu-percent") or row.find("cpu-percent")
        if el is None:
            continue
        r = resolve(el, index)
        try:
            vals.append(float(r.text or "0"))
        except ValueError:
            pass
    if not vals:
        return {}
    return {
        "samples": len(vals),
        "avgCpuPct": round(sum(vals) / len(vals), 2),
        "maxCpuPct": round(max(vals), 2),
    }


def parse_hangs(trace_path: str, schemas: set[str]) -> list[dict[str, Any]]:
    hangs: list[dict[str, Any]] = []
    for schema in ("potential-hangs", "hang-risks"):
        if schema not in schemas:
            continue
        xpath = f'/trace-toc/run[@number="1"]/data/table[@schema="{schema}"]'
        xml_text = run_xctrace_export(trace_path, ["--xpath", xpath])
        if not xml_text.strip():
            continue
        root = ET.fromstring(xml_text)
        index = build_ref_index(root)
        for row in root.findall(".//row"):
            msg_el = row.find("message") or row.find("narrative")
            sev_el = row.find("severity")
            dur_el = row.find("duration")
            entry: dict[str, Any] = {"schema": schema}
            if sev_el is not None:
                entry["severity"] = resolve(sev_el, index).text or ""
            if msg_el is not None:
                entry["message"] = (resolve(msg_el, index).text or "").strip()
            if dur_el is not None:
                try:
                    entry["durationMs"] = round(float(resolve(dur_el, index).text or "0") / 1_000_000.0, 2)
                except ValueError:
                    pass
            hangs.append(entry)
    return hangs[:30]


def inspect_trace(trace_path: str) -> dict[str, Any]:
    tables = parse_toc(trace_path)
    schemas = {t["schema"] for t in tables}
    summary: dict[str, Any] = {
        "tracePath": os.path.abspath(trace_path),
        "traceName": Path(trace_path).name,
        "schemas": sorted(schemas),
    }
    if "time-profile" in schemas:
        summary["timeProfile"] = parse_time_profile(trace_path)
    cpu = parse_process_cpu(trace_path, schemas)
    if cpu:
        summary["processCPU"] = cpu
    hangs = parse_hangs(trace_path, schemas)
    if hangs:
        summary["hangs"] = hangs
    hitches = parse_hitches(trace_path, schemas)
    if hitches:
        summary["hitches"] = hitches
    signposts = parse_signposts(trace_path, schemas)
    if signposts:
        summary["signposts"] = signposts
    allocs = parse_allocations(trace_path, schemas)
    if allocs:
        summary["allocations"] = allocs
    return summary


def main() -> int:
    parser = argparse.ArgumentParser(description="Export and summarize an xctrace .trace bundle.")
    parser.add_argument("trace", help="Path to .trace bundle")
    parser.add_argument("--out", help="Optional JSON output path")
    args = parser.parse_args()

    result = inspect_trace(args.trace)
    encoded = json.dumps(result, indent=2)
    if args.out:
        Path(args.out).parent.mkdir(parents=True, exist_ok=True)
        Path(args.out).write_text(encoded + "\n", encoding="utf-8")
    else:
        print(encoded)
    return 0


if __name__ == "__main__":
    sys.exit(main())
