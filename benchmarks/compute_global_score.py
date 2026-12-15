#!/usr/bin/env python3
"""
Computes the validated Phase II Global Performance Score (Original Baseline = 100.0)
across all 5 builds: Original, Swift Opt, C/NEON, Extreme I, and Extreme II.

Key methodological safeguards:
1. Paired same-session comparison for macOS system frameworks (Vision OCR, AppKit
   thumbnails, LaunchServices window startup) and updated Cold Indexing via
   benchmarks/results/phase2/paired_ab_verified.json & launch_bench.csv so
   cross-session macOS/thermal variance never skews comparisons.
2. Weight renormalization for intermediate commits (Swift Opt, C/NEON) that do not
   have standalone packaged .app launch benchmarks, rather than injecting an
   artificial 1.0x penalty.
3. Soft 15.0x per-metric ratio saturation in the primary score plus a secondary
   Real-World Score that excludes microbenchmarks entirely.
"""

import csv
import json
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

STAGES = [
    ("original", "baseline", "original_baseline"),
    ("swift_opt", "swift-opt", "swift_opt"),
    ("c_neon", "native-c-simd", "native_c_simd"),
    ("extreme1", "extreme-final", "extreme1"),
    ("extreme2", "extreme-v2", "extreme2"),
]


def load_bench_csv(path: Path) -> dict[str, dict[str, float]]:
    out: dict[str, dict[str, float]] = {}
    with path.open() as f:
        for r in csv.DictReader(f):
            out[r["name"]] = {
                "median": float(r["median"]),
                "mean": float(r["mean"]),
                "p95": float(r["p95"]),
                "phys_mb": float(r["phys_footprint_mb"]),
                "res_mb": float(r["resident_mb"]),
                "cpu_s": float(r["cpu_delta_s"]),
            }
    return out


def load_json(path: Path) -> dict:
    with path.open() as f:
        return json.load(f)


def geom_mean(vals: list[float]) -> float:
    return math.exp(sum(math.log(max(v, 1e-6)) for v in vals) / len(vals))


def ratio_lower_better(base: float, cand: float, cap: float | None = None) -> float:
    if cand <= 0 or base <= 0:
        return 1.0
    r = base / cand
    return min(r, cap) if cap is not None else r


def main() -> None:
    benches = {
        key: load_bench_csv(ROOT / "benchmarks/results" / bench_dir / "extreme_bench.csv")
        for key, bench_dir, _ in STAGES
    }
    profiles = {
        key: load_json(ROOT / "benchmarks/results/phase2/profiles_ae" / f"{prof_name}.json")
        for key, _, prof_name in STAGES
    }
    paired_ab = load_json(ROOT / "benchmarks/results/phase2/paired_ab_verified.json")["metrics"]

    with (ROOT / "benchmarks/results/extreme-final/launch_bench.csv").open() as f:
        launch1 = {r["name"]: float(r["median_ms"]) for r in csv.DictReader(f)}
    with (ROOT / "benchmarks/results/phase2/launch_bench.csv").open() as f:
        launch2 = {r["name"]: float(r["median_ms"]) for r in csv.DictReader(f)}

    launch_ratios: dict[str, float | None] = {
        "original": 1.0,
        "swift_opt": None,
        "c_neon": None,
        "extreme1": geom_mean([
            launch1["baseline_first_window_fresh_home"] / launch1["extreme_first_window_fresh_home"],
            launch1["baseline_first_window_warm_home"] / launch1["extreme_first_window_warm_home"],
        ]),
        "extreme2": geom_mean([
            launch2["baseline_first_window_fresh_home"] / launch2["extreme_first_window_fresh_home"],
            launch2["baseline_first_window_warm_home"] / launch2["extreme_first_window_warm_home"],
        ]),
    }

    base_b = benches["original"]
    base_p = profiles["original"]

    weights = {
        "daily_responsiveness": 0.25,
        "memory": 0.25,
        "search": 0.15,
        "indexing": 0.10,
        "graphics_ui": 0.10,
        "startup": 0.10,
        "cpu_efficiency": 0.05,
    }

    CAP = 15.0
    results = {}

    # Map stage keys to paired_ab keys when present
    paired_key_map = {"original": "baseline", "extreme1": "extreme1", "extreme2": "extreme2"}

    for key, _, _ in STAGES:
        b = benches[key]
        p = profiles[key]
        pk = paired_key_map.get(key)

        # 1. Daily Responsiveness (25%): Profile A, B, D, app_open_8_tabs_and_switch, palette_10000, fs_scan_1000
        daily_raw = [
            ratio_lower_better(base_p["profile_A_simple_read_median_ms"], p["profile_A_simple_read_median_ms"]),
            ratio_lower_better(base_p["profile_B_student_workflow_ms"], p["profile_B_student_workflow_ms"]),
            ratio_lower_better(base_p["profile_D_sustained_reuse_ms"], p["profile_D_sustained_reuse_ms"]),
            ratio_lower_better(base_b["app_open_8_tabs_and_switch"]["median"], b["app_open_8_tabs_and_switch"]["median"]),
            ratio_lower_better(base_b["palette_updateSearch_10000paths"]["median"], b["palette_updateSearch_10000paths"]["median"]),
            ratio_lower_better(base_b["fs_scan_workspace_1000"]["median"], b["fs_scan_workspace_1000"]["median"]),
        ]
        daily_cap = [min(r, CAP) for r in daily_raw]

        # 2. Memory (25%): Profile C post-cold, Profile C peak, Profile D Home recovery
        mem_raw = [
            ratio_lower_better(base_p["profile_C_post_cold_phys_mb"], p["profile_C_post_cold_phys_mb"]),
            ratio_lower_better(base_p["profile_C_peak_phys_mb"], p["profile_C_peak_phys_mb"]),
            ratio_lower_better(base_p["profile_D_home_recovery_phys_mb"], p["profile_D_home_recovery_phys_mb"]),
        ]
        mem_cap = [min(r, CAP) for r in mem_raw]

        # 3. Search (15%): Profile C 3-search + 5000-doc ASCII/Unicode/NFD/Miss
        search_raw = [
            ratio_lower_better(base_p["profile_C_heavy_3_searches_ms"], p["profile_C_heavy_3_searches_ms"]),
            ratio_lower_better(base_b["search_ascii_hit_5000docs"]["median"], b["search_ascii_hit_5000docs"]["median"]),
            ratio_lower_better(base_b["search_unicode_diacritic_5000docs"]["median"], b["search_unicode_diacritic_5000docs"]["median"]),
            ratio_lower_better(base_b["search_ecole_nfd_5000docs"]["median"], b["search_ecole_nfd_5000docs"]["median"]),
            ratio_lower_better(base_b["search_miss_fullscan_5000docs"]["median"], b["search_miss_fullscan_5000docs"]["median"]),
        ]
        search_cap = [min(r, CAP) for r in search_raw]

        # 4. Indexing (10%): Use same-session paired_ab for cold builds on baseline/extreme1/extreme2 + warm reload + deserialize
        if pk:
            cold100_r = ratio_lower_better(paired_ab["cold100"]["stages"]["baseline"]["median_ms"], paired_ab["cold100"]["stages"][pk]["median_ms"])
            cold1000_r = ratio_lower_better(paired_ab["cold1000"]["stages"]["baseline"]["median_ms"], paired_ab["cold1000"]["stages"][pk]["median_ms"])
            cold300_r = ratio_lower_better(paired_ab["cold300heavy"]["stages"]["baseline"]["median_ms"], paired_ab["cold300heavy"]["stages"][pk]["median_ms"])
        else:
            cold100_r = ratio_lower_better(base_b["index_cold_build_100"]["median"], b["index_cold_build_100"]["median"])
            cold1000_r = ratio_lower_better(base_b["index_cold_build_1000"]["median"], b["index_cold_build_1000"]["median"])
            cold300_r = ratio_lower_better(base_p["profile_C_heavy_cold_index_ms"], p["profile_C_heavy_cold_index_ms"])

        idx_raw = [
            cold100_r,
            cold1000_r,
            cold300_r,
            ratio_lower_better(base_p["profile_C_heavy_warm_reload_ms"], p["profile_C_heavy_warm_reload_ms"]),
            ratio_lower_better(base_b["index_warm_reload_1000"]["median"], b["index_warm_reload_1000"]["median"]),
            ratio_lower_better(base_b["index_deserialize_1000docs"]["median"], b["index_deserialize_1000docs"]["median"]),
        ]
        idx_cap = [min(r, CAP) for r in idx_raw]

        # 5. Graphics & UI (10%): Use same-session paired_ab for OCR & Thumbnails on baseline/extreme1/extreme2
        if pk:
            thumb_r = ratio_lower_better(paired_ab["thumb"]["stages"]["baseline"]["median_ms"], paired_ab["thumb"]["stages"][pk]["median_ms"])
            ocr_r = ratio_lower_better(paired_ab["ocr"]["stages"]["baseline"]["median_ms"], paired_ab["ocr"]["stages"][pk]["median_ms"])
        else:
            thumb_r = ratio_lower_better(base_b["ui_thumbnail_120rows_main_thread"]["median"], b["ui_thumbnail_120rows_main_thread"]["median"])
            ocr_r = ratio_lower_better(base_b["ocr_accurate_page"]["median"], b["ocr_accurate_page"]["median"])

        gfx_raw = [
            thumb_r,
            ocr_r,
            ratio_lower_better(base_b["pdf_open_text_1000p.pdf"]["median"], b["pdf_open_text_1000p.pdf"]["median"]),
            ratio_lower_better(base_b["pdf_first_page_thumb_text_2500p.pdf"]["median"], b["pdf_first_page_thumb_text_2500p.pdf"]["median"]),
        ]
        gfx_cap = [min(r, CAP) for r in gfx_raw]

        # 6. Startup (10%): paired launch benchmark or omitted (renormalized) for intermediate builds
        start_ratio = launch_ratios[key]

        # 7. CPU & Efficiency (5%)
        cpu_raw = [
            ratio_lower_better(base_b["fs_scan_workspace_5000"]["cpu_s"], b["fs_scan_workspace_5000"]["cpu_s"]),
            ratio_lower_better(base_b["index_warm_reload_1000"]["cpu_s"], b["index_warm_reload_1000"]["cpu_s"]),
            ratio_lower_better(base_p["profile_E_pathological_ms"], p["profile_E_pathological_ms"]),
        ]
        cpu_cap = [min(r, CAP) for r in cpu_raw]

        subscores_cap = {
            "daily_responsiveness": 100.0 * geom_mean(daily_cap),
            "memory": 100.0 * geom_mean(mem_cap),
            "search": 100.0 * geom_mean(search_cap),
            "indexing": 100.0 * geom_mean(idx_cap),
            "graphics_ui": 100.0 * geom_mean(gfx_cap),
            "startup": (100.0 * start_ratio) if start_ratio is not None else None,
            "cpu_efficiency": 100.0 * geom_mean(cpu_cap),
        }
        subscores_raw = {
            "daily_responsiveness": 100.0 * geom_mean(daily_raw),
            "memory": 100.0 * geom_mean(mem_raw),
            "search": 100.0 * geom_mean(search_raw),
            "indexing": 100.0 * geom_mean(idx_raw),
            "graphics_ui": 100.0 * geom_mean(gfx_raw),
            "startup": (100.0 * start_ratio) if start_ratio is not None else None,
            "cpu_efficiency": 100.0 * geom_mean(cpu_raw),
        }

        active_weights = {k: w for k, w in weights.items() if subscores_cap[k] is not None}
        total_w = sum(active_weights.values())
        primary_capped = math.exp(sum((w / total_w) * math.log(subscores_cap[k]) for k, w in active_weights.items()))
        primary_uncapped = math.exp(sum((w / total_w) * math.log(subscores_raw[k]) for k, w in active_weights.items()))

        # Secondary Real-World Workload Score (STRICTLY EXCLUDING MICROBENCHMARKS):
        # Profiles A-E + Profile Memory + Paired Thumb/OCR + Paired Startup
        rw_items = [
            ("profile_A", 0.14, ratio_lower_better(base_p["profile_A_simple_read_median_ms"], p["profile_A_simple_read_median_ms"], CAP)),
            ("profile_B", 0.14, ratio_lower_better(base_p["profile_B_student_workflow_ms"], p["profile_B_student_workflow_ms"], CAP)),
            ("profile_C_cold", 0.10, ratio_lower_better(base_p["profile_C_heavy_cold_index_ms"], p["profile_C_heavy_cold_index_ms"], CAP)),
            ("profile_C_warm", 0.05, ratio_lower_better(base_p["profile_C_heavy_warm_reload_ms"], p["profile_C_heavy_warm_reload_ms"], CAP)),
            ("profile_C_search", 0.05, ratio_lower_better(base_p["profile_C_heavy_3_searches_ms"], p["profile_C_heavy_3_searches_ms"], CAP)),
            ("profile_D", 0.10, ratio_lower_better(base_p["profile_D_sustained_reuse_ms"], p["profile_D_sustained_reuse_ms"], CAP)),
            ("profile_E", 0.05, ratio_lower_better(base_p["profile_E_pathological_ms"], p["profile_E_pathological_ms"], CAP)),
            ("mem_C_post", 0.10, ratio_lower_better(base_p["profile_C_post_cold_phys_mb"], p["profile_C_post_cold_phys_mb"], CAP)),
            ("mem_C_peak", 0.08, ratio_lower_better(base_p["profile_C_peak_phys_mb"], p["profile_C_peak_phys_mb"], CAP)),
            ("mem_D_home", 0.07, ratio_lower_better(base_p["profile_D_home_recovery_phys_mb"], p["profile_D_home_recovery_phys_mb"], CAP)),
            ("thumb_paired", 0.04, min(thumb_r, CAP)),
            ("ocr_paired", 0.03, min(ocr_r, CAP)),
        ]
        if start_ratio is not None:
            rw_items.append(("startup_paired", 0.05, min(start_ratio, CAP)))
        rw_w = sum(w for _, w, _ in rw_items)
        realworld_score = 100.0 * math.exp(sum((w / rw_w) * math.log(r) for _, w, r in rw_items))

        results[key] = {
            "primary_global_score_capped15x": round(primary_capped, 2),
            "primary_global_score_uncapped": round(primary_uncapped, 2),
            "secondary_realworld_no_microbench": round(realworld_score, 2),
            "dimensions_capped15x": {k: (round(v, 2) if v is not None else None) for k, v in subscores_cap.items()},
            "dimensions_uncapped": {k: (round(v, 2) if v is not None else None) for k, v in subscores_raw.items()},
            "launch_speedup_x": round(start_ratio, 3) if start_ratio is not None else None,
            "weight_renorm_denominator": round(total_w, 2),
        }

    out_path = ROOT / "benchmarks/results/phase2/global_score.json"
    out_path.write_text(json.dumps({"weights": weights, "cap_ratio": CAP, "stages": results}, indent=2) + "\n")
    print(json.dumps(results, indent=2))


if __name__ == "__main__":
    main()
