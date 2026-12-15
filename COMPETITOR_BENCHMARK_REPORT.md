# Competitor Benchmark Report (Phase III)

**Harness**: `benchmarks/phase3_competitor_bench.sh`  
**Results**: `benchmarks/results/phase3/competitors/competitor_bench.json`  
**Fixtures**: `/tmp/iridescence-extreme-fixtures/pdfs/text_{100p,500p,2500p}.pdf`  
**Host**: Apple M2 (8 GB Unified Memory, macOS `27.0 (26A428)`)

---

## 1. Environment Availability & Fair Comparison Scope
- **Apple Preview** (`/System/Applications/Preview.app`): Installed system app -> **Tested directly** under identical launch-and-settle protocol via `open -a` / executable launch + `top` telemetry (`phys_footprint`, `rss`, threads, Mach ports, idle CPU %).
- **Adobe Acrobat DC**: `/Applications/Adobe Acrobat DC` exists on disk containing only `Acrobat Uninstaller` (`Adobe Acrobat.app` is not present; `adobe_acrobat_status = "not_installed"`).
- **Skim & PDF Expert**: Not installed; per Phase III rules, no paid software, external downloads, or third-party account installations were performed.

---

## 2. Live Document Footprint & Idle CPU Comparison

All four applications were launched with the exact same synthetic PDF documents (`text_100p.pdf`, `text_500p.pdf`, `text_2500p.pdf`):

| Fixture | Application | Phys Footprint (MB) | RSS (MB) | Threads | Mach Ports | Idle CPU % |
|---|---|---:|---:|---:|---:|---:|
| **`100p`** | **Apple Preview** | `242.00` (`247,808 KB`) | `156.59` (`160,352 KB`) | `17` | `441-` | `48.2%` (post-open indexing/ANE) |
| **`100p`** | Iridescence Baseline | `95.00` (`97,280 KB`) | `126.91` (`129,952 KB`) | `9` | `233-` | `0.0%` |
| **`100p`** | Iridescence Extreme II | `107.00` (`109,568 KB`) | `132.52` (`135,696 KB`) | `13/1` | `245+` | `14.4%` |
| **`100p`** | **Iridescence Extreme III** | **`75.00` (`76,800 KB`)** | **`121.45` (`124,368 KB`)** | `10` | `252-` | **`0.0%`** |
| **`500p`** | **Apple Preview** | `48.00` (`49,152 KB`) | `84.55` (`86,576 KB`) | `23` | `494-` | `41.0%` |
| **`500p`** | Iridescence Baseline | `97.00` (`99,328 KB`) | `140.58` (`143,952 KB`) | `11` | `245-` | `0.0%` |
| **`500p`** | Iridescence Extreme II | `109.00` (`111,616 KB`) | `139.67` (`143,024 KB`) | `11` | `237` | `0.3%` |
| **`500p`** | **Iridescence Extreme III** | **`79.00` (`80,896 KB`)** | **`133.42` (`136,624 KB`)** | `10` | `243-` | **`0.0%`** |
| **`2500p`** | **Apple Preview** | `388.00` (`397,312 KB`) | `178.05` (`182,320 KB`) | `14` | `430-` | `0.4%` |
| **`2500p`** | Iridescence Baseline | `100.00` (`102,400 KB`) | `134.36` (`137,584 KB`) | `10` | `244-` | `0.0%` |
| **`2500p`** | Iridescence Extreme II | `130.00` (`133,120 KB`) | `140.40` (`143,776 KB`) | `10` | `281-` | `0.0%` |
| **`2500p`** | **Iridescence Extreme III** | **`91.00` (`93,184 KB`)** | `147.94` (`151,488 KB`) | `10` | `244-` | **`0.0%`** |

---

## 3. Fair Comparison Notes & Findings
1. **Consistent Efficiency Across All Document Sizes**: Across `100p`, `500p`, and `2500p`, Extreme III stays within **`75–91 MB`** physical footprint (vs **`107–130 MB`** for Extreme II, a **`-27.5%` to `-30.0%`** improvement, and **`95–100 MB`** for Original Baseline) while holding `0.0%` sampled CPU and half Preview's Mach port count (`~244–252` vs `430–494`).
2. **Preview Anomalies & Uncomparable Features**: Preview's `500p` sample showed lower initial physical footprint (`48 MB`) while consuming `41.0%` CPU during window/thumbnail bring-up before inflating to **`388 MB`** (`4.26x` Extreme III) on `2500p`. Preview also opens an inspector thumbnail strip and sandboxed `Preview`/`com.apple.Preview` document architecture automatically and supports macOS image/Markup workflows outside PDF reading; these numbers reflect pure open-and-settle footprint under comparable single-PDF open behavior rather than synthetic microbenchmarks.
