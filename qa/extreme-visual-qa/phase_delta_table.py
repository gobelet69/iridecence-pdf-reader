#!/usr/bin/env python3
"""Side-by-side table: Baseline-vs-Extreme I (Phase I) and Baseline-vs-Extreme II (Phase II) Visual QA deltas."""
import json
import sys
from pathlib import Path

QA = Path(__file__).resolve().parent


def load(name: str) -> dict:
    data = json.loads((QA / name).read_text())
    return {x["file"]: x for x in data.get("comparisons", [])}


e1 = load("diff_report.json")
e2 = load(sys.argv[1] if len(sys.argv) > 1 else "diff_baseline_vs_extreme2.json")
print(f"{'file':40} {'B-vs-E1 mae':>12} {'B-vs-E2 mae':>12} {'B-vs-E2 >5%':>12}")
for f in sorted(e2):
    a, b = e1.get(f, {}), e2[f]
    if a.get("byteIdentical") and b["byteIdentical"]:
        continue
    print(f"{f:40} {a.get('mae_0_255', '?'):>12} {b['mae_0_255']:>12} {b['diffPixelsGt5Pct']:>12}")
