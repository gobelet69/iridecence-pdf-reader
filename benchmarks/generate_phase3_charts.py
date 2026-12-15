#!/usr/bin/env python3
"""Generates clean, publication-grade comparative SVG charts for Phase III reports."""

import csv
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CHARTS = ROOT / "benchmarks/results/phase3/charts"
CHARTS.mkdir(parents=True, exist_ok=True)


def svg_header(w: int, h: int, title: str) -> list[str]:
    return [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" style="background:#0f172a;font-family:-apple-system,BlinkMacSystemFont,sans-serif">',
        f'<text x="{w//2}" y="32" fill="#f8fafc" font-size="18" font-weight="700" text-anchor="middle">{title}</text>',
    ]


def write_bar_chart(path: Path, title: str, labels: list[str], series: list[tuple[str, str, list[float]]], unit: str) -> None:
    w, h = 860, 420
    pad_l, pad_r, pad_t, pad_b = 75, 40, 75, 80
    plot_w = w - pad_l - pad_r
    plot_h = h - pad_t - pad_b
    max_v = max(max(vals) for _, _, vals in series) * 1.15
    if max_v <= 0:
        max_v = 1.0

    lines = svg_header(w, h, title)
    # Legend
    lx = pad_l
    for name, color, _ in series:
        lines.append(f'<rect x="{lx}" y="48" width="14" height="14" rx="3" fill="{color}"/>')
        lines.append(f'<text x="{lx+20}" y="60" fill="#cbd5e1" font-size="12">{name}</text>')
        lx += 160

    # Grid lines
    for i in range(5):
        frac = i / 4.0
        y = pad_t + plot_h * (1.0 - frac)
        val = max_v * frac
        lines.append(f'<line x1="{pad_l}" y1="{y:.1f}" x2="{w-pad_r}" y2="{y:.1f}" stroke="#1e293b" stroke-width="1"/>')
        lines.append(f'<text x="{pad_l-8}" y="{y+4:.1f}" fill="#94a3b8" font-size="11" text-anchor="end">{val:.0f}{unit}</text>')

    n_groups = len(labels)
    n_series = len(series)
    group_w = plot_w / max(1, n_groups)
    bar_w = min(44.0, (group_w * 0.72) / max(1, n_series))

    for gi, lbl in enumerate(labels):
        gx = pad_l + gi * group_w + (group_w - bar_w * n_series) / 2.0
        for si, (_, color, vals) in enumerate(series):
            v = vals[gi]
            bh = (v / max_v) * plot_h
            bx = gx + si * bar_w
            by = pad_t + plot_h - bh
            lines.append(f'<rect x="{bx:.1f}" y="{by:.1f}" width="{bar_w-4:.1f}" height="{bh:.1f}" rx="4" fill="{color}"/>')
            lines.append(f'<text x="{bx+(bar_w-4)/2:.1f}" y="{by-5:.1f}" fill="#e2e8f0" font-size="10" text-anchor="middle">{v:.1f}</text>')
        lines.append(f'<text x="{pad_l + (gi + 0.5) * group_w:.1f}" y="{h-36}" fill="#cbd5e1" font-size="12" text-anchor="middle">{lbl}</text>')

    lines.append("</svg>")
    path.write_text("\n".join(lines) + "\n")


def main() -> None:
    gs = json.loads((ROOT / "benchmarks/results/phase3/global_score_phase3.json").read_text())["stages"]
    stages = ["original", "swift_opt", "c_neon", "extreme1", "extreme2", "extreme3"]
    stage_labels = ["Original", "Swift Opt", "C/NEON", "Extreme I", "Extreme II", "Extreme III"]

    write_bar_chart(
        CHARTS / "global_scores_comparison.svg",
        "Iridescence PDF Reader — Global & Real-World Scores (Original = 100)",
        stage_labels,
        [
            ("Global Score (Capped 15x)", "#38bdf8", [gs[s]["primary_global_score_capped15x"] for s in stages]),
            ("Real-World (No Microbench)", "#34d399", [gs[s]["secondary_realworld_no_microbench"] for s in stages]),
        ],
        "",
    )

    fluid = json.loads((ROOT / "benchmarks/results/phase3/fluidity_energy/fluidity_p95_p99.json").read_text())
    e2f, s3f = fluid["extreme2"], fluid["stage3"]
    write_bar_chart(
        CHARTS / "ui_fluidity_p95.svg",
        "UI Fluidity p95 Latency (ms) — Extreme II vs Extreme III (Lower is Better)",
        ["Tab Switch", "Page Nav", "Window Resize", "Zoom", "Palette 10k"],
        [
            ("Extreme II p95", "#f59e0b", [e2f["tab_switch_60"]["p95_ms"], e2f["page_navigate_50"]["p95_ms"], e2f["window_resize_20"]["p95_ms"], e2f["zoom_30"]["p95_ms"], e2f["command_palette_10k_100"]["p95_ms"]]),
            ("Extreme III p95", "#34d399", [s3f["tab_switch_60"]["p95_ms"], s3f["page_navigate_50"]["p95_ms"], s3f["window_resize_20"]["p95_ms"], s3f["zoom_30"]["p95_ms"], s3f["command_palette_10k_100"]["p95_ms"]]),
        ],
        "ms",
    )

    write_bar_chart(
        CHARTS / "memory_and_endurance.svg",
        "Endurance Growth & Mach Port Delta (5-Epoch Stress, Lower is Better)",
        ["E1->E5 RAM Drift (MB)", "Peak RAM (MB)", "Mach Port Delta"],
        [
            ("Extreme I", "#ef4444", [3432.63, 4580.0, 1500.0]),
            ("Extreme II", "#f59e0b", [426.73, 714.83, 1076.0]),
            ("Extreme III", "#34d399", [327.75, 586.70, 286.0]),
        ],
        "",
    )

    sweep = json.loads((ROOT / "benchmarks/results/phase3/renderer_eval/helper_cost_sweep.json").read_text())["heavy300_helper_worker_sweep"]
    write_bar_chart(
        CHARTS / "ocr_and_indexing.svg",
        "Helper Cold Indexing Sweep on 300 Heavy PDFs (Wall Time ms vs Workers)",
        [f"{r['workers']}w" for r in sweep],
        [
            ("Cold Index Time (ms)", "#818cf8", [r["median_ms"] for r in sweep]),
        ],
        "ms",
    )

    # 5-minute endurance line chart for idle_soak_5m and student_realistic_5m
    w, h = 860, 400
    pad_l, pad_r, pad_t, pad_b = 75, 40, 75, 65
    plot_w, plot_h = w - pad_l - pad_r, h - pad_t - pad_b
    lines = svg_header(w, h, "5-Minute Timed Soaks — Physical Footprint (MB over 300s)")
    series_files = [
        ("Idle Soak 5m", "#38bdf8", ROOT / "benchmarks/results/phase3/endurance/idle_soak_5m.csv"),
        ("Student Realistic 5m", "#34d399", ROOT / "benchmarks/results/phase3/endurance/student_realistic_5m.csv"),
    ]
    loaded = []
    max_mb = 200.0
    for name, color, fp in series_files:
        if fp.exists():
            pts = [(float(r["elapsed_s"]), float(r["phys_mb"])) for r in csv.DictReader(fp.open())]
            if pts:
                max_mb = max(max_mb, max(y for _, y in pts) * 1.15)
                loaded.append((name, color, pts))

    lx = pad_l
    for name, color, _ in loaded:
        lines.append(f'<rect x="{lx}" y="48" width="14" height="14" rx="3" fill="{color}"/>')
        lines.append(f'<text x="{lx+20}" y="60" fill="#cbd5e1" font-size="12">{name}</text>')
        lx += 180
    for i in range(5):
        frac = i / 4.0
        y = pad_t + plot_h * (1.0 - frac)
        lines.append(f'<line x1="{pad_l}" y1="{y:.1f}" x2="{w-pad_r}" y2="{y:.1f}" stroke="#1e293b" stroke-width="1"/>')
        lines.append(f'<text x="{pad_l-8}" y="{y+4:.1f}" fill="#94a3b8" font-size="11" text-anchor="end">{max_mb*frac:.0f} MB</text>')
    for _, color, pts in loaded:
        coords = " ".join(f"{pad_l + (min(300.0, t)/300.0)*plot_w:.1f},{pad_t + plot_h*(1.0 - mb/max_mb):.1f}" for t, mb in pts)
        lines.append(f'<polyline fill="none" stroke="{color}" stroke-width="2.5" points="{coords}"/>')
    for t in [0, 60, 120, 180, 240, 300]:
        x = pad_l + (t / 300.0) * plot_w
        lines.append(f'<text x="{x:.1f}" y="{h-30}" fill="#94a3b8" font-size="11" text-anchor="middle">{t}s</text>')
    lines.append("</svg>")
    (CHARTS / "endurance_5m_timeline.svg").write_text("\n".join(lines) + "\n")
    print("Generated 5 charts in", CHARTS)


if __name__ == "__main__":
    main()
