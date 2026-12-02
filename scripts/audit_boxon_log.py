#!/usr/bin/env python3
"""Steady-state telemetry & full raw-log auditor for Boxon Custom Software Runtime / Proton runs.

Usage:
  audit_boxon_log.py <log_path> [--compare <baseline_log>] [--min-draws 4700] [--max-draws 5250]
"""
import argparse
import os
import re
import statistics
import sys
from collections import Counter
from pathlib import Path

ANSI_RE = re.compile(r"\x1b\[[0-9;]*m")
HOST_RE = re.compile(
    r"\[(\d+)\s+(\d+)\]\s+([\d.]+)\s+fps,\s+([\d.]+)\s+ms/frame\s+"
    r"(?:\[p50/p90/p99/max\s+[^\]]+\]\s+)?"
    r"\(([\d.]+)\s+preparing:\s+copies\s+([\d.]+)\s+ms\s+([\d.]+)\s+MB,\s+"
    r"textures\s+([\d.]+)\s+ms\s+([\d.]+)\s+MB,\s+bindless plans\s+([\d.]+)\s+ms;\s+"
    r"([\d.]+)\s+on the GPU;\s+([\d.]+)\s+copying back\s+([\d.]+)\s+MB;\s+"
    r"bindless records\s+([\d.]+)\s+ms\),\s+(\d+)\s+draws/frame,\s+"
    r"dropped\s+(\d+)\s+without a host pipeline\s+\((\d+)\s+being made\)\s+and\s+(\d+)\s+indirect;\s+"
    r"([\d.]+)\s+ms/frame of draws waiting for pipelines"
)


def parse_log(path: Path, min_draws: int, max_draws: int) -> dict:
    raw = path.read_text(errors="replace").replace("\r", "")
    lines = ANSI_RE.sub("", raw).splitlines()

    all_intervals = []
    steady = []
    nonzero_pwait = []
    pwait_500 = 0
    copystat = []
    copied_from = []
    ntdll_stats = []
    port_placed = []
    wc_no_back = []
    wine_map = []
    vk_placed = []
    errors = []
    warns = []
    seh_faults = []
    untranslated = Counter()
    dropped_detail = []

    for l in lines:
        m = HOST_RE.search(l)
        if m:
            rec = {
                "b0": int(m.group(1)),
                "b1": int(m.group(2)),
                "fps": float(m.group(3)),
                "ms": float(m.group(4)),
                "prep": float(m.group(5)),
                "copies_ms": float(m.group(6)),
                "copies_mb": float(m.group(7)),
                "tex_ms": float(m.group(8)),
                "tex_mb": float(m.group(9)),
                "bplan_ms": float(m.group(10)),
                "gpu": float(m.group(11)),
                "cb": float(m.group(12)),
                "cb_mb": float(m.group(13)),
                "brec_ms": float(m.group(14)),
                "draws": int(m.group(15)),
                "dropped": int(m.group(16)),
                "making": int(m.group(17)),
                "indir": int(m.group(18)),
                "pwait": float(m.group(19)),
            }
            rec["other"] = rec["ms"] - (rec["prep"] + rec["gpu"] + rec["cb"])
            all_intervals.append(rec)
            if rec["pwait"] > 0.0:
                nonzero_pwait.append(rec["pwait"])
                if rec["pwait"] >= 450.0:
                    pwait_500 += 1
            if (
                rec["b0"] == 0
                and rec["b1"] == 0
                and min_draws <= rec["draws"] <= max_draws
                and rec["pwait"] == 0.0
            ):
                steady.append(rec)

        if "copies per frame:" in l:
            copystat.append(l.strip())
        elif "copied from " in l:
            copied_from.append(l.strip())
        elif "[ntdll-victory-stats]" in l:  # matches ntdll-victory-r12.patch stderr tag emitted by compiled ntdll.so
            ntdll_stats.append(l.strip())
        elif "port_placed" in l:
            port_placed.append(l.strip())
        elif "wc_no_back" in l:
            wc_no_back.append(l.strip())
        elif "wine_map" in l:
            wine_map.append(l.strip())
        elif "VK_EXT_map_memory_placed" in l:
            vk_placed.append(l.strip())

        if "shader does not translate" in l:
            hm = re.search(r"hash=([0-9a-f]+)", l)
            if hm:
                untranslated[hm.group(1)] += 1
        if "dropped " in l and "without a host pipeline:" in l:
            dropped_detail.append(l.strip())

        low = l.lower()
        if any(
            k in low
            for k in (
                "0xc0000005",
                "0x887a0005",
                "gpuvm",
                "device removed",
                "vk_error_device_lost",
                "panicked at",
                "unhandled exception",
                "segmentation fault",
            )
        ):
            seh_faults.append(l.strip())
        elif " error " in low or "\terror" in low or "err:" in low:
            errors.append(l.strip())
        elif " warn " in low and "shader does not translate" not in low and "skipping fix execution" not in low:
            warns.append(l.strip())

    def summarize(rows: list[dict]) -> dict | None:
        if not rows:
            return None
        ms_vals = sorted(r["ms"] for r in rows)
        p90_idx = min(len(ms_vals) - 1, int(0.9 * len(ms_vals)))
        return {
            "n": len(rows),
            "med_fps": statistics.median(r["fps"] for r in rows),
            "med_ms": statistics.median(ms_vals),
            "mean_ms": statistics.mean(ms_vals),
            "p90_ms": ms_vals[p90_idx],
            "min_ms": ms_vals[0],
            "max_ms": ms_vals[-1],
            "med_prep": statistics.median(r["prep"] for r in rows),
            "med_copies": statistics.median(r["copies_ms"] for r in rows),
            "med_tex": statistics.median(r["tex_ms"] for r in rows),
            "med_bplan": statistics.median(r["bplan_ms"] for r in rows),
            "med_gpu": statistics.median(r["gpu"] for r in rows),
            "med_cb": statistics.median(r["cb"] for r in rows),
            "med_other": statistics.median(r["other"] for r in rows),
            "med_draws": int(statistics.median(r["draws"] for r in rows)),
            "med_dropped": int(statistics.median(r["dropped"] for r in rows)),
        }

    broad = [r for r in all_intervals if r["b0"] == 0 and r["b1"] == 0 and r["draws"] >= 4000]
    return {
        "path": str(path),
        "size": path.stat().st_size,
        "total_intervals": len(all_intervals),
        "steady": summarize(steady),
        "broad": summarize(broad),
        "nonzero_pwait": nonzero_pwait,
        "pwait_500": pwait_500,
        "copystat": copystat[-3:],
        "copied_from": copied_from[-5:],
        "ntdll_stats": ntdll_stats[-2:],
        "port_placed": port_placed[-1] if port_placed else None,
        "wc_no_back": wc_no_back[-1] if wc_no_back else None,
        "wine_map": wine_map[-2:],
        "vk_placed": vk_placed[-1] if vk_placed else None,
        "seh_faults": seh_faults,
        "errors": errors,
        "warns": warns,
        "untranslated_unique": len(untranslated),
        "dropped_detail": dropped_detail[-6:],
    }


def print_report(data: dict, base: dict | None = None) -> None:
    print(f"=== AUDIT: {data['path']} ({data['size']:,} B, {data['total_intervals']} intervals) ===")
    st = data["steady"]
    if st:
        warn_n = "  [WARN: n<8 LOW SAMPLE — extend --wait!]" if st["n"] < 8 else "  [OK n>=8]"
        print(
            f"STEADY [0 0] (4700..5250 draws, 0.0ms pwait): n={st['n']}{warn_n}\n"
            f"  median: {st['med_fps']:.2f} fps | {st['med_ms']:.1f} ms/f "
            f"(mean {st['mean_ms']:.1f}, p90 {st['p90_ms']:.1f}, range {st['min_ms']:.1f}..{st['max_ms']:.1f})\n"
            f"  budget: prep={st['med_prep']:.1f} (copies={st['med_copies']:.1f}, tex={st['med_tex']:.1f}, bplan={st['med_bplan']:.1f}) "
            f"| gpu={st['med_gpu']:.1f} | cb={st['med_cb']:.1f} | OTHER={st['med_other']:.1f} ms/f\n"
            f"  scene : draws={st['med_draws']} | dropped={st['med_dropped']}"
        )
    else:
        print("STEADY [0 0]: NONE (0 clean intervals matched 4700..5250 draws & 0.0ms pwait)")
        br = data["broad"]
        if br:
            print(
                f"BROAD  [0 0] (>=4000 draws): n={br['n']} | median {br['med_fps']:.2f} fps ({br['med_ms']:.1f} ms/f) "
                f"| prep={br['med_prep']:.1f} gpu={br['med_gpu']:.1f} cb={br['med_cb']:.1f} OTHER={br['med_other']:.1f}"
            )

    if base and st and base["steady"]:
        bst = base["steady"]
        d_ms = st["med_ms"] - bst["med_ms"]
        pct = (-d_ms / bst["med_ms"]) * 100.0
        d_prep = st["med_prep"] - bst["med_prep"]
        d_copies = st["med_copies"] - bst["med_copies"]
        d_other = st["med_other"] - bst["med_other"]
        verdict = (
            "PASS (>=2% faster)"
            if pct >= 2.0 and not data["seh_faults"]
            else ("REGRESSION" if pct <= -2.0 or data["seh_faults"] else "NEUTRAL (<2% delta)")
        )
        print(
            f"COMPARE vs {os.path.basename(base['path'])} (base med {bst['med_ms']:.1f} ms, n={bst['n']}):\n"
            f"  delta: {d_ms:+.1f} ms/f ({pct:+.2f}%) | prep {d_prep:+.1f} | copies {d_copies:+.1f} | OTHER {d_other:+.1f} -> {verdict}"
        )

    pw = data["nonzero_pwait"]
    print(
        f"PIPELINE_WAITS: nonzero={len(pw)} max={max(pw) if pw else 0.0:.1f}ms stalls_>=450ms={data['pwait_500']}"
    )
    print(
        f"FEATURES: vk_placed={'YES' if data['vk_placed'] else 'no'} | "
        f"port_placed={'YES' if data['port_placed'] else 'no'} | "
        f"wc_no_back={'YES' if data['wc_no_back'] else 'no'} | "
        f"wine_map={'YES' if data['wine_map'] else 'no'}"
    )
    def strip_ts(s: str) -> str:
        return re.sub(r"^\d{4}-\d{2}-\d{2}T[\d:.]+Z\s+\w+\s+[\w:]+:\s*", "", s)

    if data["port_placed"]:
        print("  ", strip_ts(data["port_placed"]))
    if data["wine_map"]:
        for l in data["wine_map"]:
            print("  ", strip_ts(l))

    if data["copystat"]:
        print("COPYSTAT (last 2):")
        for l in data["copystat"][-2:]:
            print("  ", strip_ts(l))
    if data["copied_from"]:
        print("TOP COPIED FROM (last 3):")
        for l in data["copied_from"][-3:]:
            print("  ", strip_ts(l))
    if data["ntdll_stats"]:
        print("NTDLL_VM_STATS (last 2):")
        for l in data["ntdll_stats"]:
            print("  ", strip_ts(l))

    print(
        f"HEALTH: seh/gpuvm/panic={len(data['seh_faults'])} | errors={len(data['errors'])} | "
        f"warns={len(data['warns'])} | untranslated_shaders={data['untranslated_unique']}"
    )
    for l in data["seh_faults"][:5]:
        print("  [CRITICAL]", l[:200])
    for l in data["errors"][:3]:
        print("  [ERROR]", l[:200])
    if data["dropped_detail"]:
        print("DROPPED TAIL (last 4):")
        for l in data["dropped_detail"][-4:]:
            print("  ", l[-180:])


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("log", type=Path)
    ap.add_argument("--compare", type=Path, default=None)
    ap.add_argument("--min-draws", type=int, default=4700)
    ap.add_argument("--max-draws", type=int, default=5250)
    args = ap.parse_args()
    data = parse_log(args.log, args.min_draws, args.max_draws)
    base = parse_log(args.compare, args.min_draws, args.max_draws) if args.compare else None
    print_report(data, base)
    return 1 if data["seh_faults"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
